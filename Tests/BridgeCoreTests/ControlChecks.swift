#if DEBUG
@testable import BridgeCore
import Foundation
import Darwin

func makePair() throws -> (SocketHandle,SocketHandle) {
    var fds = [Int32](repeating:-1,count:2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw BridgeError("Cannot create local socket pair") }
    let first = try SocketHandle(fds[0]), second = try SocketHandle(fds[1])
    try first.prepare(timeout:2); try second.prepare(timeout:2)
    return (first,second)
}

func controlChannelTests() throws {
    for mode in ["host","client","stop","bad","timeout"] {
        let (app,helper) = try makePair()
        let system = MockNetwork()
        let done = DispatchSemaphore(value:0)
        DispatchQueue.global(qos:.userInitiated).async {
            defer { done.signal() }
            try? RouteWorker.serve(socket:helper,system:system)
        }
        let lease = InternetLease(network:44, slot:2, dns:["1.1.1.1"])
        let plan = RoutePlan(bridge:"bridge9",upstream:mode == "client" ? nil : "en5",lease:lease)
        func request(_ message:RouteMessage) throws {
            try LocalControl.send(message,app)
            let reply = try LocalControl.read(app)
            if let error = reply.error { throw BridgeError(error) }
        }
        try request(RouteMessage(action:.configure,plan:plan))
        if plan.isHost { try request(RouteMessage(action:.authorize,slots:[2,3])) }
        try request(RouteMessage(action:.verify))
        switch mode {
        case "bad":
            try app.write(Data([0xFF,0xFF,0xFF,0xFF]))
            let error = try LocalControl.read(app)
            try check(error.error != nil,"助手拒绝超长控制指令")
        case "timeout": break
        case "stop": try request(RouteMessage(action:.stop))
        default: app.stop()
        }
        try check(done.wait(timeout:.now()+4) == .success && system.empty, "网络助手会话结束后已还原 · \(mode)")
    }
    do {
        let (one,two) = try makePair()
        let first = try Identity(), second = try Identity()
        let done = DispatchSemaphore(value:0)
        DispatchQueue.global().async {
            defer { done.signal() }
            do {
                let session = try SecureSession(two,identity:second,expected:first.deviceID)
                try session.write(Data("hello".utf8))
                try two.write(Data.number(UInt32(17)) + Data(repeating:0,count:17))
            } catch { two.stop() }
        }
        let session = try SecureSession(one,identity:first,expected:second.deviceID)
        try check(try session.read() == Data("hello".utf8), "本机加密帧解密正确")
        try expectFailure("拒绝被篡改的认证标签") { _ = try session.read() }
        _ = done.wait(timeout:.now()+1)
    }
    do {
        let (one,two) = try makePair()
        let first = try Identity(), second = try Identity()
        DispatchQueue.global().async {
            _ = try? SecureSession(two,identity:second,expected:first.deviceID)
            two.stop()
        }
        try expectFailure("拒绝不匹配的设备指纹") {
            _ = try SecureSession(one,identity:first,expected:"different")
        }
        one.stop()
    }
}
#endif
