package com.sidespeaker.app

internal class PcmQueue(capacity: Int, private var limit: Int, private var keepNewest: Boolean) {
    private val data = ShortArray(capacity)
    private var readAt = 0
    private var writeAt = 0
    private var samples = 0
    private var overflows = 0

    @Synchronized
    fun count(): Int = samples

    @Synchronized
    fun overflowCount(): Int = overflows

    @Synchronized
    fun reset(limit: Int, keepNewest: Boolean) {
        this.limit = limit
        this.keepNewest = keepNewest
        readAt = 0
        writeAt = 0
        samples = 0
    }

    @Synchronized
    fun put(source: ShortArray, length: Int) {
        val excess = (samples + length - limit).coerceAtLeast(0)
        if (excess > 0) {
            overflows++
            if (!keepNewest) return
        }
        val discard = minOf(samples, excess)
        readAt = (readAt + discard) % data.size
        samples -= discard

        val start = excess - discard
        val count = length - start
        val first = minOf(count, data.size - writeAt)
        source.copyInto(data, writeAt, start, start + first)
        source.copyInto(data, 0, start + first, length)
        writeAt = (writeAt + count) % data.size
        samples += count
    }

    @Synchronized
    fun take(destination: ShortArray): Boolean {
        val count = destination.size
        if (samples < count) return false
        val first = minOf(count, data.size - readAt)
        data.copyInto(destination, 0, readAt, readAt + first)
        data.copyInto(destination, first, 0, count - first)
        readAt = (readAt + count) % data.size
        samples -= count
        return true
    }
}
