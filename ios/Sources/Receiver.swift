import Foundation
import Network
import AVFoundation
import MediaPlayer
import UIKit

enum LatencyMode: String {
    case normal
    case fast
}

final class Receiver: ObservableObject {
    @Published var status = "Starting"

    private static let gapTimeFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private let queue = DispatchQueue(label: "sidespeaker.rx", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var listener: NWListener?
    private var conn: NWConnection?
    private var buf = Data()
    private var fmt: AVAudioFormat?
    private var channels = 2
    private var queuedFrames = 0
    private var playing = false
    private var rateHz = 48000
    private var underruns = 0
    private var overflows = 0
    private var lastPCMAt: UInt64?
    private var queueChecks = 0
    private var lastPCMQueueChecks = 0
    private var maxInputGap: (durationMs: Int, queueChecks: Int, endedAt: Date)?
    private var rebufferStartedAt: UInt64?
    private var underrunInputGapMs: Int?
    private var rebufferMs: Int?
    private var latencyMode: LatencyMode = .fast
    private var isBackground = false
    private var prebufferFrames = 0
    private var maxFrames = 0
    private var generation = 0
    private var started = false
    private var lastDataAt = DispatchTime.now().uptimeNanoseconds
    private var lastStatusAt: UInt64 = 0
    private var timer: DispatchSourceTimer?
    private let timeoutMs: Int
    private let port: UInt16
    private let prebufferMs: Int
    private let maxBufferMs: Int
    private let bgPrebufferMs: Int
    private let bgMaxBufferMs: Int

    init() {
        let info = Bundle.main.infoDictionary
        port = UInt16((info?["SidePort"] as? Int) ?? 5000)
        let prebuffer = (info?["SidePrebufferMs"] as? Int) ?? 30
        let maxBuffer = (info?["SideMaxBufferMs"] as? Int) ?? 60
        prebufferMs = prebuffer
        maxBufferMs = maxBuffer
        bgPrebufferMs = (info?["SideBgPrebufferMs"] as? Int) ?? prebuffer
        bgMaxBufferMs = (info?["SideBgMaxBufferMs"] as? Int) ?? maxBuffer
        timeoutMs = (info?["SideTimeoutMs"] as? Int) ?? 3000
        engine.attach(player)
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.setBackground(true) }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.setBackground(false) }
        }
    }

    func setLatencyMode(_ mode: LatencyMode) {
        queue.async {
            guard self.latencyMode != mode else { return }
            self.latencyMode = mode
            self.applyBuffers()
            if self.fmt != nil {
                self.resetPlaybackQueue()
            }
        }
    }

    private func setStatus(_ s: String) {
        DispatchQueue.main.async { self.status = s }
    }

    func start() {
        if started { return }
        started = true
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try? session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            setupNowPlaying()
            let l = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: queue)
            listener = l
            let t = DispatchSource.makeTimerSource(queue: queue)
            // Count these checks on the same queue that receives and schedules PCM.
            t.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(10))
            t.setEventHandler { [weak self] in
                guard let self = self, self.conn != nil else { return }
                self.queueChecks += 1
                let now = DispatchTime.now().uptimeNanoseconds
                guard self.milliseconds(from: self.lastStatusAt, to: now) >= 500 else { return }
                self.lastStatusAt = now
                if self.milliseconds(from: self.lastDataAt, to: now) > self.timeoutMs { self.teardown(); return }
                if self.fmt != nil {
                    let ms = self.queuedFrames * 1000 / max(1, self.rateHz)
                    let route = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
                    let ioMs = Int((session.ioBufferDuration * 1000).rounded())
                    let outputMs = Int((session.outputLatency * 1000).rounded())
                    let queueStatus = "buffer \(ms) ms · underruns \(self.underruns) · overflows \(self.overflows)"
                    let routeStatus = "\(route) · I/O \(ioMs) ms · output \(outputMs) ms"
                    var detail = ""
                    if let gap = self.maxInputGap {
                        let time = Self.gapTimeFormat.string(from: gap.endedAt)
                        detail = "\nMax input gap \(gap.durationMs) ms · \(time)\nQueue checks during max gap \(gap.queueChecks)"
                    }
                    if let gap = self.underrunInputGapMs {
                        detail += "\nLast underrun input gap \(gap) ms"
                        if let rebuffer = self.rebufferMs {
                            detail += " · restart \(rebuffer) ms"
                        }
                    }
                    self.setStatus("Streaming \(self.rateHz) Hz\n\(queueStatus)\n\(routeStatus)\(detail)")
                }
            }
            t.resume()
            timer = t
            setStatus("Waiting for PC on port \(port)")
        } catch {
            setStatus("Error: \(error.localizedDescription)")
        }
    }

    private func setupNowPlaying() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { _ in .success }
        commands.pauseCommand.addTarget { _ in .success }
        commands.togglePlayPauseCommand.addTarget { _ in .success }
        DispatchQueue.main.async {
            let center = MPNowPlayingInfoCenter.default()
            center.nowPlayingInfo = [
                MPMediaItemPropertyTitle: "Sidespeaker",
                MPMediaItemPropertyArtist: "Playing PC audio over USB",
                MPNowPlayingInfoPropertyIsLiveStream: true,
                MPNowPlayingInfoPropertyPlaybackRate: 1.0
            ]
            center.playbackState = .playing
        }
    }

    private func accept(_ c: NWConnection) {
        teardown()
        conn = c
        lastDataAt = DispatchTime.now().uptimeNanoseconds
        lastStatusAt = lastDataAt
        underruns = 0
        overflows = 0
        lastPCMAt = nil
        queueChecks = 0
        lastPCMQueueChecks = 0
        maxInputGap = nil
        underrunInputGapMs = nil
        rebufferMs = nil
        c.start(queue: queue)
        read(c)
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self = self, c === self.conn else { return }
            if let data = data, !data.isEmpty {
                let receivedAt = DispatchTime.now().uptimeNanoseconds
                self.lastDataAt = receivedAt
                self.buf.append(data)
                self.process(receivedAt: receivedAt)
            }
            if done || err != nil {
                self.teardown()
                return
            }
            self.read(c)
        }
    }

    private func milliseconds(from start: UInt64, to end: UInt64) -> Int {
        Int((end - start) / 1_000_000)
    }

    private func recordPCMArrival(_ receivedAt: UInt64) {
        if let previous = lastPCMAt {
            let gap = milliseconds(from: previous, to: receivedAt)
            if gap > (maxInputGap?.durationMs ?? 0) {
                maxInputGap = (gap, queueChecks - lastPCMQueueChecks, Date())
            }
            if let underrunAt = rebufferStartedAt, previous <= underrunAt {
                underrunInputGapMs = gap
            }
        }
        lastPCMAt = receivedAt
        lastPCMQueueChecks = queueChecks
    }

    private func process(receivedAt: UInt64) {
        if fmt == nil {
            guard buf.count >= 8 else { return }
            let rate = buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
            let ch = buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
            buf.removeSubrange(0..<8)
            guard rate > 0, ch >= 1, ch <= 2,
                  let f = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(ch)) else {
                teardown()
                return
            }
            channels = Int(ch)
            rateHz = Int(rate)
            fmt = f
            applyBuffers()
            queuedFrames = 0
            playing = false
            engine.connect(player, to: engine.mainMixerNode, format: f)
            do {
                try engine.start()
                setStatus("Streaming \(rate) Hz")
            } catch {
                setStatus("Engine error: \(error.localizedDescription)")
                teardown()
                return
            }
        }
        guard let f = fmt else { return }
        let ch = channels
        let bytesPerFrame = 2 * ch
        let receivedFrames = buf.count / bytesPerFrame
        if receivedFrames == 0 { return }
        recordPCMArrival(receivedAt)

        let frames = min(receivedFrames, max(0, maxFrames - queuedFrames))
        let firstFrame = receivedFrames - frames
        if firstFrame > 0 {
            // Keep scheduled playback running and discard only excess incoming audio.
            overflows += 1
        }
        if frames == 0 {
            buf.removeSubrange(0..<(receivedFrames * bytesPerFrame))
            return
        }

        guard let pcm = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(frames)),
              let chData = pcm.floatChannelData else { return }
        pcm.frameLength = AVAudioFrameCount(frames)
        buf.withUnsafeBytes { raw in
            for i in 0..<frames {
                for c in 0..<ch {
                    let offset = (i + firstFrame) * bytesPerFrame + c * 2
                    let v = raw.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                    chData[c][i] = Float(Int16(littleEndian: v)) / 32768.0
                }
            }
        }
        buf.removeSubrange(0..<(receivedFrames * bytesPerFrame))

        queuedFrames += frames
        let g = generation
        player.scheduleBuffer(pcm, completionCallbackType: .dataRendered) { [weak self] _ in
            self?.queue.async {
                guard let self = self, g == self.generation else { return }
                self.queuedFrames = max(0, self.queuedFrames - frames)
                if self.queuedFrames == 0 && self.playing {
                    let now = DispatchTime.now().uptimeNanoseconds
                    self.rebufferStartedAt = now
                    self.underrunInputGapMs = self.lastPCMAt.map { self.milliseconds(from: $0, to: now) }
                    self.rebufferMs = nil
                    self.player.pause()
                    self.playing = false
                    self.underruns += 1
                }
            }
        }
        if !playing && queuedFrames >= prebufferFrames {
            player.play()
            playing = true
            if let underrunAt = rebufferStartedAt {
                rebufferMs = milliseconds(from: underrunAt, to: DispatchTime.now().uptimeNanoseconds)
                rebufferStartedAt = nil
            }
        }
    }

    private func applyBuffers() {
        let buffer: (startMs: Int, limitMs: Int)
        switch (latencyMode, isBackground) {
        case (.normal, false): buffer = (60, 200)
        case (.normal, true): buffer = (300, 450)
        case (.fast, false): buffer = (prebufferMs, maxBufferMs)
        case (.fast, true): buffer = (bgPrebufferMs, bgMaxBufferMs)
        }
        prebufferFrames = max(1, rateHz * buffer.startMs / 1000)
        maxFrames = max(prebufferFrames, rateHz * buffer.limitMs / 1000)
    }

    private func setBackground(_ background: Bool) {
        guard isBackground != background else { return }
        isBackground = background
        applyBuffers()
        if latencyMode == .normal && fmt != nil {
            resetPlaybackQueue()
        }
    }

    private func resetPlaybackQueue() {
        generation += 1
        player.stop()
        queuedFrames = 0
        playing = false
        rebufferStartedAt = nil
    }

    private func teardown() {
        generation += 1
        conn?.cancel()
        conn = nil
        buf = Data()
        queuedFrames = 0
        playing = false
        rebufferStartedAt = nil
        if fmt != nil {
            player.stop()
            engine.stop()
            engine.disconnectNodeOutput(player)
            fmt = nil
        }
        setStatus("Waiting for PC on port \(port)")
    }
}
