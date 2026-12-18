import Foundation
import CryptoKit
import Darwin

struct RouteMessage: Codable {
    enum Action: String, Codable { case configure, authorize, verify, stop, reply }
    var action: Action
    var plan: RoutePlan?
    var slots: Set<Int>?
    var error: String?
}

enum LocalControl {
    static func path(_ id: UUID) -> String { "/private/tmp/cn.flashbridge.\(id.uuidString).sock" }
    static func address(_ id: UUID, _ use: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = path(id).utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { ptr in
            bytes.withUnsafeBytes { ptr.copyMemory(from: $0) }
        }
        return withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { use($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func check(_ socket: SocketHandle, uid: uid_t) throws {
        var peer = uid_t.max, group = gid_t.max
        guard getpeereid(socket.fd, &peer, &group) == 0, peer == uid else { throw BridgeError("本机网络助手的身份不符") }
        try socket.prepare(timeout: 20)
    }
    static func send(_ message: RouteMessage, _ socket: SocketHandle) throws {
        let payload = try JSONEncoder().encode(message)
        guard payload.count <= 4096 else { throw BridgeError("指令过长") }
        try socket.write(Data.number(UInt32(payload.count)) + payload)
    }
    static func read(_ socket: SocketHandle) throws -> RouteMessage {
        let length = try socket.read(4).uint32
        guard length > 0, length <= 4096 else { throw BridgeError("网络助手消息格式错误") }
        return try JSONDecoder().decode(RouteMessage.self, from: socket.read(Int(length)))
    }
}

/// Runs as root only for an explicit local sharing session. It cannot open
/// remote connections, run caller-provided programs, or write persistent settings.
public enum RouteWorker {
    public static func run(id: UUID, user: uid_t) throws {
        guard geteuid() == 0, user > 0 else { throw BridgeError("网络助手需要管理员授权") }
        let socket = try SocketHandle(Darwin.socket(AF_UNIX, SOCK_STREAM, 0))
        guard LocalControl.address(id, { Darwin.connect(socket.fd, $0, $1) }) == 0 else { throw BridgeError("未找到主程序") }
        try LocalControl.check(socket, uid: user)
        // Avoid overlapping ownership of PF forwarding and split default routes.
        let lockPath = "/private/var/run/cn.flashbridge.session.lock"
        let lockFD = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else { throw BridgeError.system("无法锁定共享会话") }
        defer { Darwin.close(lockFD) }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            try? LocalControl.send(.init(action: .reply, error: "已有一个麋鹿闪桥网络会话正在运行"), socket)
            return
        }
        defer { unlink(lockPath) }
        // Close the control channel on a normal termination signal, letting the
        // synchronous worker unwind and reverse all completed configuration.
        let observers = [SIGTERM,SIGINT,SIGQUIT].map { number in
            Darwin.signal(number,SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal:number,queue:.global(qos:.userInitiated))
            source.setEventHandler { socket.stop() }
            source.resume()
            return source
        }
        defer { observers.forEach { $0.cancel() } }
        try serve(socket:socket,system:NativeRoutingSystem())
    }

    static func serve(socket: SocketHandle, system: RoutingSystem) throws {
        var session: RouteTransaction?
        defer { session?.stop() }
        do {
            while true {
                let message = try LocalControl.read(socket)
                switch message.action {
                case .configure:
                    guard let plan = message.plan, session == nil else { throw BridgeError("共享配置有误") }
                    let worker = RouteTransaction(plan: plan, system: system)
                    session = worker; try worker.start()
                case .authorize:
                    guard let session, let slots = message.slots else { throw BridgeError("共享尚未开始") }
                    try session.setLeases(slots)
                case .verify:
                    guard let session else { throw BridgeError("共享尚未开始") }
                    try session.verify()
                case .stop:
                    let issues = session?.stop() ?? []
                    try LocalControl.send(.init(action: .reply, error: issues.isEmpty ? nil : "部分设置未恢复 · " + issues.joined(separator: " / ")), socket)
                    return
                case .reply: throw BridgeError("指令类型无效")
                }
                try LocalControl.send(.init(action: .reply), socket)
            }
        } catch {
            let issues = session?.stop() ?? []
            let suffix = issues.isEmpty ? "" : " · " + issues.joined(separator: " / ")
            try? LocalControl.send(.init(action: .reply, error: error.localizedDescription + suffix), socket)
            throw error
        }
    }
}

/// Serializes configuration and teardown, including explicit cancellation while
/// macOS is showing its authorization prompt. The UI never handles credentials.
public final class RouteSession {
    public enum Event {
        case ready
        case allowed(Set<Int>)
        case stopped(String?)
    }

    private let queue = DispatchQueue(label: "cn.flashbridge.session", qos: .userInitiated)
    private let callback: (Event) -> Void
    private let expectedDigest: String
    private var worker: SocketHandle?
    private var heartbeat: DispatchSourceTimer?
    private var ended = false
    private let cancelLock = NSLock()
    private var cancelled = false
    private var isCancelled: Bool {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return cancelled
    }

    public init(expectedDigest: String, callback: @escaping (Event) -> Void) {
        self.expectedDigest = expectedDigest
        self.callback = callback
    }
    deinit { heartbeat?.cancel(); worker?.stop() }

    public func start(_ plan: RoutePlan) {
        queue.async { [self] in
            guard !ended, worker == nil else { return }
            guard !isCancelled else { finish(nil); return }
            do {
                try plan.validate(Hardware.snapshot())
                let socket = try authorize()
                worker = socket
                guard !isCancelled else { finish(nil); return }
                try request(.init(action: .configure, plan: plan))
                guard !isCancelled else { finish(nil); return }
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 5, repeating: 5)
                timer.setEventHandler { [weak self] in
                    do { try self?.request(.init(action: .verify)) }
                    catch { self?.finish(error.localizedDescription) }
                }
                timer.resume(); heartbeat = timer
                callback(.ready)
            } catch { finish(isCancelled ? nil : error.localizedDescription) }
        }
    }

    private func request(_ message: RouteMessage) throws {
        guard let worker else { throw BridgeError("网络助手未连接") }
        try LocalControl.send(message, worker)
        let response = try LocalControl.read(worker)
        guard response.action == .reply else { throw BridgeError("网络助手响应异常") }
        if let error = response.error { throw BridgeError(error) }
    }
    public func update(slots: Set<Int>) {
        queue.async { [self] in
            guard !ended, !isCancelled else { return }
            do { try request(.init(action: .authorize, slots: slots)); callback(.allowed(slots)) }
            catch { finish(error.localizedDescription) }
        }
    }

    public func stop() {
        cancelLock.lock(); cancelled = true; cancelLock.unlock()
        queue.async { self.finish(nil) }
    }

    private func finish(_ issue: String?) {
        guard !ended else { return }
        ended = true
        heartbeat?.cancel(); heartbeat = nil
        var message = issue
        if worker != nil, issue == nil {
            do { try request(.init(action: .stop)) }
            catch { message = error.localizedDescription }
        }
        worker?.stop(); worker = nil
        callback(.stopped(message))
    }

    private func authorize() throws -> SocketHandle {
        guard let path = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("BridgeRoute"),
              FileManager.default.isExecutableFile(atPath: path.path) else { throw BridgeError("请从完整的麋鹿闪桥 App 启动") }
        let digest = try Data(contentsOf: path).digest().hex
        guard digest == expectedDigest else {
            throw BridgeError("网络助手与当前版本不匹配，请使用完整的麋鹿闪桥安装包")
        }
        let id = UUID(), socketPath = LocalControl.path(id)
        let server = try SocketHandle(Darwin.socket(AF_UNIX, SOCK_STREAM, 0))
        guard LocalControl.address(id, { Darwin.bind(server.fd, $0, $1) }) == 0 else { throw BridgeError.system("无法建立本机控制通道") }
        defer { unlink(socketPath) }
        guard chmod(socketPath, 0o600) == 0, Darwin.listen(server.fd, 2) == 0 else { throw BridgeError.system("无法监听网络助手") }
        let bootstrap = Self.bootstrap(path: path.path, digest: digest, id: id, user: getuid())
        let script = """
        on run argv
          do shell script (item 1 of argv) with prompt "麋鹿闪桥需要临时配置雷雳网桥，结束共享时将恢复设置。" with administrator privileges
        end run
        """
        let result = try ShellTool.run("/usr/bin/osascript", ["-e", script, bootstrap], timeout: 160, includeErrors: true)
        guard result.status == 0 else {
            if result.output.contains("-128") || result.output.contains("-60006") { throw BridgeError("已取消授权") }
            throw BridgeError("未能启动网络助手 · " + TextSafety.label(result.output, limit: 160))
        }
        var item = pollfd(fd: server.fd, events: Int16(POLLIN), revents: 0)
        guard poll(&item, 1, 8000) > 0 else { throw BridgeError("网络助手启动超时，请检查 App 完整性") }
        let connection = try SocketHandle(accept(server.fd, nil, nil))
        try LocalControl.check(connection, uid: 0)
        return connection
    }

    // Copy into a private root-owned directory, check its exact bytes again,
    // then run that copy. No network or peer-provided value enters this script.
    public static func bootstrap(path: String, digest: String, id: UUID, user: uid_t) -> String {
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        precondition(digest.count == 64 && digest.allSatisfy { $0.isHexDigit })
        return """
        set -eu
        umask 077
        cd /private/var/run
        tmp=$(/usr/bin/mktemp -d /private/var/run/cn.flashbridge.XXXXXXXX)
        trap '/bin/rm -f "$tmp/route"; /bin/rmdir "$tmp"' EXIT
        /bin/cp \(quoted) "$tmp/route"
        /usr/sbin/chown root:wheel "$tmp/route"
        /bin/chmod 500 "$tmp/route"
        actual=$(/usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/shasum -a 256 "$tmp/route" | /usr/bin/cut -d ' ' -f 1)
        [ "$actual" = "\(digest)" ] || exit 71
        trap - EXIT
        (
          trap '' HUP
          trap '/bin/rm -f "$tmp/route"; /bin/rmdir "$tmp"' EXIT
          /usr/bin/env -i PATH=/usr/bin:/bin:/sbin:/usr/sbin "$tmp/route" --session \(id.uuidString) \(user)
        ) </dev/null >/dev/null 2>&1 &
        """
    }
}
