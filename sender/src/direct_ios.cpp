#include "transport.h"

#include <utility>

namespace {

bool finishConnect(sock_t socket) {
    fd_set writable;
    FD_ZERO(&writable);
    FD_SET(socket, &writable);
    fd_set failed = writable;
    timeval timeout{0, 400000};
    if (select(0, nullptr, &writable, &failed, &timeout) <= 0 || !FD_ISSET(socket, &writable)) {
        return false;
    }
    int error = 0;
    int size = sizeof(error);
    return getsockopt(socket, SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&error), &size) == 0 && error == 0;
}

class DirectIos : public Transport {
public:
    explicit DirectIos(const Config& config)
        : host_(config.getString("ios_host", "")),
          source_(config.getString("ios_bind", "")),
          port_(config.getInt("port", 5000)) {}

    const char* kind() const override { return "iPhone"; }

    void scan(std::vector<Found>& out, std::string& note) override {
        if (port_ < 1 || port_ > 65535 || inet_pton(AF_INET, host_.c_str(), &destination_.sin_addr) != 1) {
            note = "Set ios_host to the iPhone IPv4 address and port to 1-65535";
            return;
        }
        destination_.sin_family = AF_INET;
        destination_.sin_port = htons(static_cast<uint16_t>(port_));
        if (!source_.empty() && inet_pton(AF_INET, source_.c_str(), &local_.sin_addr) != 1) {
            note = "Set ios_bind to the Windows IPv4 address or leave it empty";
            return;
        }
        local_.sin_family = AF_INET;

        Found device;
        device.kind = kind();
        device.id = "ios-direct:" + host_;
        device.name = "iPhone " + host_ + " (direct)";
        out.push_back(std::move(device));
    }

    sock_t connect(const Found&, std::string& why) override {
        sock_t sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (sock == kBadSock) {
            why = "Could not open an IPv4 socket";
            return kBadSock;
        }
        if (!source_.empty() && bind(sock, reinterpret_cast<const sockaddr*>(&local_), sizeof(local_)) != 0) {
            why = "The IPv4 address in ios_bind is unavailable";
            closeSock(sock);
            return kBadSock;
        }
        u_long nonBlocking = 1;
        if (ioctlsocket(sock, FIONBIO, &nonBlocking) != 0) {
            why = "Could not configure the iPhone connection";
            closeSock(sock);
            return kBadSock;
        }
        const int result = ::connect(sock, reinterpret_cast<const sockaddr*>(&destination_), sizeof(destination_));
        if (result != 0 && (WSAGetLastError() != WSAEWOULDBLOCK || !finishConnect(sock))) {
            why = "Open Sidespeaker on the iPhone and check ios_host";
            closeSock(sock);
            return kBadSock;
        }
        nonBlocking = 0;
        if (ioctlsocket(sock, FIONBIO, &nonBlocking) != 0) {
            why = "Could not configure the iPhone stream";
            closeSock(sock);
            return kBadSock;
        }
        why.clear();
        return sock;
    }

private:
    std::string host_;
    std::string source_;
    int port_;
    sockaddr_in destination_{};
    sockaddr_in local_{};
};

}

std::unique_ptr<Transport> makeDirectIos(const Config& config) {
    return std::make_unique<DirectIos>(config);
}
