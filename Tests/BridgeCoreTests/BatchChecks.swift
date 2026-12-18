import Foundation
import BridgeCore

func batchTest(_ temp:URL, _ nodes:[MeshNode], _ monitors:[Monitor], _ inbox:URL) throws {
    let ids = nodes.map { $0.identity.deviceID }
    let a = nodes[0], b = nodes[1], c = nodes[2], ma = monitors[0], mb = monitors[1], mc = monitors[2]
    let fm = FileManager.default
    var expected = [String:Data]()
    for i in 1...7 {
        let name = "batch-\(i).data"
        let file = temp.appendingPathComponent(name)
        let data = Data(repeating: UInt8(i),count:2_097_152 + i*12345)
        try data.write(to:file)
        expected[name] = data
        (i % 2 == 1 ? a : c).sendFile(file,to:ids[1])
    }
    try mb.wait("两台设备并发发来 7 个文件") { $0.files.values.filter { $0.name.hasPrefix("batch-") }.count == 7 }
    for item in mb.state.files.values where item.name.hasPrefix("batch-") { b.accept(item.id,directory:inbox) }
    try mb.wait("多文件队列持续传输",timeout:12) { $0.files.values.filter { $0.name.hasPrefix("batch-") && $0.status == .complete }.count == 7 }
    try check(try expected.allSatisfy { try Data(contentsOf:inbox.appendingPathComponent($0.key)) == $0.value }, "并发接收数据一致")
    let big = temp.appendingPathComponent("cancel-active.bin")
    try Data().write(to:big)
    let f = try FileHandle(forWritingTo:big)
    try f.truncate(atOffset:268_435_456)
    try f.close()
    b.sendFile(big,to:ids[0])
    try ma.wait("大文件等待用户确认") { $0.files.values.contains { $0.name == "cancel-active.bin" } }
    let token = ma.state.files.values.first { $0.name == "cancel-active.bin" }!.id
    a.accept(token,directory:inbox)
    try ma.wait("大文件已开始写入") { ($0.files[token]?.bytes ?? 0) > 0 }
    a.cancel(token)
    try mb.wait("中途取消发送端停止") {
        if case .stopped = $0.files[token]?.status { return true }
        return false
    }
    let files = try fm.contentsOfDirectory(atPath:inbox.path)
    try check(!files.contains("cancel-active.bin") && !files.contains(where: { $0.hasSuffix(".part") }),"中途取消清理文件")
    let changes = temp.appendingPathComponent("truncate.bin")
    try Data(repeating:85,count:555_555).write(to:changes)
    c.sendFile(changes,to:ids[0])
    try ma.wait("源文件变动前收到请求") { $0.files.values.contains { $0.name == "truncate.bin" } }
    let altered = ma.state.files.values.first { $0.name == "truncate.bin" }!.id
    let handle = try FileHandle(forWritingTo:changes)
    try handle.truncate(atOffset:40); try handle.close()
    a.accept(altered,directory:inbox)
    try ma.wait("源文件截断后不会交付不完整文件") {
        if case .stopped = $0.files[altered]?.status { return true }
        return false
    }
    try check(!fm.fileExists(atPath:inbox.appendingPathComponent("truncate.bin").path),"失败文件未落入最终位置")
    a.sendText("after cancellation",to:ids[2])
    try mc.wait("失败和取消不影响后续消息") { $0.texts.contains("after cancellation") }
}
