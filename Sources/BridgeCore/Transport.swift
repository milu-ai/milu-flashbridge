import Foundation
import Darwin

/// All descriptors are owned by one object. shutdown interrupts in-flight I/O,
/// close only happens after every user of the descriptor has released it.
final class SocketHandle {
    let fd: Int32
    init(_ fd: Int32) throws {
        guard fd >= 0 else { throw BridgeError.system("不能创建连接") }
        self.fd = fd
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        try set(SOL_SOCKET, SO_NOSIGPIPE, 1)
    }
    deinit { Darwin.close(fd) }
    func stop() { _ = Darwin.shutdown(fd, SHUT_RDWR) }
    func set(_ level: Int32, _ option: Int32, _ value: Int32) throws {
        var v = value
        if setsockopt(fd, level, option, &v, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            throw BridgeError.system("无法设置网络接口")
        }
    }
    func blocking(_ yes: Bool) throws {
        let original = fcntl(fd, F_GETFL)
        if fcntl(fd, F_SETFL, yes ? original & ~O_NONBLOCK : original | O_NONBLOCK) < 0 {
            throw BridgeError.system("无法设置连接模式")
        }
    }
    func prepare(timeout: Int) throws {
        var t = timeval(tv_sec: timeout, tv_usec: 0)
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            guard setsockopt(fd, SOL_SOCKET, option, &t, socklen_t(MemoryLayout.size(ofValue: t))) == 0
                else { throw BridgeError.system("设置超时失败") }
        }
        try? set(IPPROTO_TCP, TCP_NODELAY, 1)
        try? set(SOL_SOCKET, SO_KEEPALIVE, 1)
        try? set(SOL_SOCKET, SO_SNDBUF, 1_048_576)
        try? set(SOL_SOCKET, SO_RCVBUF, 1_048_576)
    }
    func read(_ count: Int) throws -> Data {
        guard count > 0, count <= 1_048_576 else { throw BridgeError("消息长度超出限制") }
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < count {
                let n = recv(fd, raw.baseAddress! + offset, count - offset, 0)
                if n < 0 && errno == EINTR { continue }
                if n == 0 { throw BridgeError("对方已断开") }
                guard n > 0 else { throw BridgeError.system("接收中断") }
                offset += n
            }
        }
        return data
    }
    func write(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw BridgeError.system("发送中断") }
                offset += n
            }
        }
    }
}

struct Endpoint: Equatable {
    let host: String
    let index: UInt32
    let port: UInt16
    var isLoopback: Bool { host == "::1" && index == 0 }
    var isLocal: Bool { host.hasPrefix("fe80:") && index != 0 && TextSafety.address(host, family: AF_INET6) }
    var printed: String { "[\(host)]:\(port)" }

    init(_ host: String, _ index: UInt32, _ port: UInt16) {
        self.host = host; self.index = index; self.port = port
    }
    init(from address: sockaddr_in6) throws {
        var address = address
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &address.sin6_addr, &text, socklen_t(text.count)) != nil
            else { throw BridgeError("地址格式有误") }
        host = String(cString: text)
        index = address.sin6_scope_id
        port = UInt16(bigEndian: address.sin6_port)
    }
    func addr<R>(_ body: (UnsafePointer<sockaddr>, socklen_t) throws -> R) throws -> R {
        var v = sockaddr_in6()
        v.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        v.sin6_family = sa_family_t(AF_INET6)
        v.sin6_scope_id = index
        v.sin6_port = port.bigEndian
        guard inet_pton(AF_INET6, host, &v.sin6_addr) == 1 else { throw BridgeError("地址格式有误") }
        return try withUnsafePointer(to: &v) { p in
            try p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
    }
    func boundSocket(_ type: Int32) throws -> SocketHandle {
        let s = try SocketHandle(socket(AF_INET6, type, 0))
        try s.set(IPPROTO_IPV6, IPV6_V6ONLY, 1)
        try s.set(SOL_SOCKET, SO_REUSEADDR, 1)
        if index > 0 {
            try s.set(IPPROTO_IPV6, IPV6_BOUND_IF, Int32(bitPattern: index))
        }
        try blockingBind(s)
        return s
    }
    private func blockingBind(_ socket: SocketHandle) throws {
        let status = try addr { Darwin.bind(socket.fd, $0, $1) }
        if status != 0 { throw BridgeError.system("无法绑定雷雳网桥") }
    }

    func dial(from local: Endpoint) throws -> SocketHandle {
        guard (isLoopback && local.isLoopback) || (isLocal && local.isLocal && local.index == index),
              port > 1023 else { throw BridgeError("只能连接同一雷雳网桥上的麋鹿闪桥设备") }
        let connection = try local.boundSocket(SOCK_STREAM)
        try connection.blocking(false)
        let status = try addr { Darwin.connect(connection.fd, $0, $1) }
        if status != 0 {
            guard errno == EINPROGRESS else { throw BridgeError.system("连接失败") }
            var pollItem = pollfd(fd: connection.fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&pollItem, 1, 4_000) > 0 else { throw BridgeError("连接超时，请检查两端防火墙和线缆") }
            var error: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(connection.fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0
                else { throw BridgeError.system("对方暂时无法连接", error) }
        }
        try connection.blocking(true)
        return connection
    }
}

/// Listening socket is bound to the bridge's exact IPv6 link-local address.
/// The discovery packet contains no machine name, file name or user text.
final class Discovery {
    static let udpPort: UInt16 = 49237
    let local: Endpoint
    private let tcp: SocketHandle
    private let tcpSource: DispatchSourceRead
    private var udpSource: DispatchSourceRead?
    private var udp: SocketHandle?
    private var bonjour: BonjourDiscovery?
    private let queue: DispatchQueue
    private let deviceID: String
    var onConnection: ((SocketHandle, Endpoint) -> Void)?
    var onBeacon: ((String, Endpoint) -> Void)?
    var onError: ((String) -> Void)?

    init(endpoint: Endpoint, queue: DispatchQueue, id: String) throws {
        guard endpoint.isLoopback || endpoint.isLocal else { throw BridgeError("缺少雷雳网桥 IPv6 链路地址") }
        tcp = try endpoint.boundSocket(SOCK_STREAM)
        try tcp.blocking(false)
        guard Darwin.listen(tcp.fd, 10) == 0 else { throw BridgeError.system("无法开始监听") }
        var address = sockaddr_in6()
        var size = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let descriptor = tcp.fd
        let status = withUnsafeMutablePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &size) }
        }
        guard status == 0 else { throw BridgeError.system("无法获取监听端口") }
        local = Endpoint(endpoint.host, endpoint.index, UInt16(bigEndian: address.sin6_port))
        self.deviceID = id
        self.queue = queue
        tcpSource = DispatchSource.makeReadSource(fileDescriptor: tcp.fd, queue: queue)
        tcpSource.setEventHandler { [weak self] in self?.acceptNext() }
        tcpSource.setCancelHandler { [tcp] in _ = tcp.fd }
        tcpSource.resume()
    }
    deinit { stop() }
    func stop() {
        tcpSource.cancel(); udpSource?.cancel()
        if let published = bonjour {
            queue.async { published.stop() }
            bonjour = nil
        }
    }

    func makeBeaconSocket() throws {
        guard !local.isLoopback && udp == nil else { return }
        let service = BonjourDiscovery(local:local,id:deviceID,queue:queue)
        service.receive = { [weak self] id, endpoint in self?.onBeacon?(id,endpoint) }
        service.error = { [weak self] text in self?.onError?(text) }
        bonjour = service
        service.start()
        let listener = try SocketHandle(socket(AF_INET6, SOCK_DGRAM, 0))
        try listener.set(IPPROTO_IPV6, IPV6_V6ONLY, 1)
        try listener.set(IPPROTO_IPV6, IPV6_BOUND_IF, Int32(bitPattern: local.index))
        try listener.set(IPPROTO_IPV6, IPV6_MULTICAST_IF, Int32(bitPattern: local.index))
        try listener.set(IPPROTO_IPV6, IPV6_MULTICAST_HOPS, 1)
        try listener.set(SOL_SOCKET, SO_REUSEADDR, 1)
        try listener.set(SOL_SOCKET, SO_REUSEPORT, 1)
        try listener.blocking(false)
        let status = try Endpoint("::", 0, Self.udpPort).addr { Darwin.bind(listener.fd, $0, $1) }
        guard status == 0 else { throw BridgeError.system("自动发现不可用，可手动连接") }
        udp = listener
        let source = DispatchSource.makeReadSource(fileDescriptor: listener.fd, queue: queue)
        source.setEventHandler { [weak self] in self?.receiveBeacon() }
        source.setCancelHandler { [listener] in _ = listener.fd }
        source.resume()
        udpSource = source
    }
    func announce() {
        bonjour?.retryKnown()
        guard let udp else { return }
        let packet = Data("FB1|\(deviceID)|\(local.port)".utf8)
        do {
            // ff02::1 is a link-scoped all-nodes group already joined by macOS.
            let count = try Endpoint("ff02::1", local.index, Self.udpPort).addr { p, n in
                packet.withUnsafeBytes { sendto(udp.fd, $0.baseAddress, $0.count, 0, p, n) }
            }
            if count != packet.count { throw BridgeError.system("自动发现发送失败，请检查本地网络权限") }
        } catch { onError?(error.localizedDescription) }
    }
    private func acceptNext() {
        var address = sockaddr_in6()
        var size = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let descriptor = withUnsafeMutablePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(tcp.fd, $0, &size) }
        }
        guard descriptor >= 0 else { return }
        do {
            let s = try SocketHandle(descriptor)
            let from = try Endpoint(from: address)
            guard (local.isLoopback && from.isLoopback) || (from.isLocal && from.index == local.index)
                else { return }
            try s.blocking(true)
            onConnection?(s, from)
        } catch { onError?(error.localizedDescription) }
    }

    private func receiveBeacon() {
        guard let udp else { return }
        var data = [UInt8](repeating: 0, count: 100)
        var sender = sockaddr_in6(), size = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let n = withUnsafeMutablePointer(to: &sender) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(udp.fd, &data, 100, 0, $0, &size) }
        }
        guard n > 0, n < 100, let peer = try? Endpoint(from: sender), peer.isLocal,
              peer.index == local.index, peer.host != local.host else { return }
        let parts = String(decoding: data.prefix(n), as: UTF8.self).split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "FB1", parts[1].count == 64,
              parts[1].allSatisfy({ $0.isHexDigit }), let port = UInt16(parts[2]), port > 1023 else { return }
        let id = String(parts[1])
        if id > deviceID { onBeacon?(id, Endpoint(peer.host, local.index, port)) }
    }
}
