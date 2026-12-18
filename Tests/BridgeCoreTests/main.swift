import BridgeCore
import Foundation
import CryptoKit
import Darwin

var checkCount = 0
func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
    guard try condition() else { throw BridgeError("FAIL \(label)") }
    checkCount += 1
    print("✓ \(label)")
}

func expectFailure(_ label: String, _ action: () throws -> Void) throws {
    var failed = false
    do { try action() } catch { failed = true }
    try check(failed, label)
}

struct Observed {
    #if DEBUG
    var work = WorkResults()
    #endif
    var address: String?
    var peers = [String: NearbyMac]()
    var trusted = Set<String>()
    var files = [UUID: TransferInfo]()
    var listings = [String:FolderPage]()
    var publishing = [String:String]()
    var texts = [String]()
    var requests = Set<String>()
    var leases = [String: InternetLease]()
    var users = Set<String>()
    var warnings = [String]()
}

final class Monitor {
    private let lock = NSCondition()
    private var model = Observed()
    func on(_ event: MeshEvent) {
        lock.lock(); defer { lock.broadcast(); lock.unlock() }
        switch event {
        case .workspace(let info):
            #if DEBUG
            model.work.handle(info)
            #else
            _ = info
            #endif
        case .devices(let list): model.peers = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        case .listening(let address): model.address = address
        case .trusted(let id, _): model.trusted.insert(id)
        case .forgotten(let id): model.trusted.remove(id)
        case .text(_, let text): model.texts.append(text)
        case .networkRequest(let id): model.requests.insert(id)
        case .lease(let id, let lease): model.leases[id] = lease
        case .joined(let id): model.users.insert(id)
        case .left(let id): model.users.remove(id)
        case .transfer(let info): model.files[info.id] = info
        case .listing(let id,let page): model.listings[id] = page
        case .publishing(let id,let folder): model.publishing[id] = folder
        case .denied(_, let text), .notice(let text): model.warnings.append(text)
        }
    }
    var state: Observed { lock.lock(); defer { lock.unlock() }; return model }
    func wait(_ label: String, timeout: TimeInterval = 6, until: (Observed) -> Bool) throws {
        lock.lock(); defer { lock.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while !until(model) {
            if !lock.wait(until: deadline) {
                throw BridgeError("Timeout: \(label) \(model.warnings) \(model.files.values.map(\.status.label))")
            }
        }
        try check(true, label)
    }
}

func basic(_ temp: URL) throws {
    let identityDirectory = temp.appendingPathComponent("Keys")
    let key = try Identity.load(directory: identityDirectory)
    try check(try Identity.load(directory: identityDirectory).deviceID == key.deviceID, "身份跨启动稳定")
    try check(try Identity().deviceID != key.deviceID, "新设备身份独立")
    for bad in ["../x", "foo/bar", "aaa:bbb", ".hidden", "a\u{202E}txt", "a\nb", " ", String(repeating:"文", count: 120)] {
        try expectFailure("拒绝不安全的文件名") { _ = try TextSafety.fileName(bad) }
    }
    try check(try TextSafety.fileName("设计文件 01.jpg") == "设计文件 01.jpg", "中文文件名")
    let config: [String: Any] = ["VirtualNetworkInterfaces": ["Bridge": ["bridge0":["Interfaces":["en1"]],"bridge2":["Interfaces":["en8","en9"]]]]]
    let ports = ["Interfaces":["en8","en9"].map { ["BSD Name": $0, "SCNetworkInterfaceInfo":["UserDefinedName":"Thunderbolt 1"]] as [String:Any] }]
    try check(Hardware.bridgeConfig(preferences: config, interfaces: ports)?.0 == "bridge2", "识别非 bridge0 的雷雳网桥")
    try check(Hardware.bridgeConfig(preferences: config, interfaces: [:]) == nil, "不误用普通网桥")
    let report = #"{"SPThunderboltDataType":[{"receptacle_1_tag":{"receptacle_id_key":"4","receptacle_status_key":"receptacle_no_devices_connected","current_speed_key":"Up to 40 Gb/s"}},{"receptacle_1_tag":{"receptacle_id_key":"2","receptacle_status_key":"receptacle_connected"},"_items":[{"device_name_key":"Dock","_items":[{"_name":"SSD"}]}]}]}"#
    let parsed = try Hardware.parsePorts(Data(report.utf8))
    try check(parsed.count == 2 && parsed[0].devices == ["Dock","SSD"] && !parsed[1].connected && parsed[1].capacity == "40 Gb/s", "解析级联外设与空闲端口")
    try check(!InternetLease(network: 89, slot: 3, dns: ["1.1.1.1;id"]).valid, "拒绝异常 DNS")
    try check(!InternetLease(network: 256, slot: 1, dns: ["127.0.0.1"]).valid, "拒绝无效租约")
    let hardware = Hardware.snapshot()
    print("本机只读探测 · 网桥 \(hardware.bridge?.name ?? "无") / 外网 \(hardware.upstream ?? "无") / 雷雳端口 \((try? Hardware.ports().count) ?? 0)")
}

func integration(_ temp: URL) throws {
    let keys = try (1...3).map { _ in try Identity() }
    let monitors = (1...3).map { _ in Monitor() }
    let nodes = keys.enumerated().map { index, key in
        MeshNode(identity: key, name: "Mac \(index+1)", model: "Test", trusted: [], onEvent: monitors[index].on)
    }
    defer { nodes.forEach { $0.shutdown() } }
    let ids = keys.map(\.deviceID)
    let a = nodes[0], b = nodes[1], c = nodes[2]
    let ma = monitors[0], mb = monitors[1], mc = monitors[2]
    for i in nodes.indices {
        nodes[i].startLocalCheck()
        try monitors[i].wait("本机回环监听 \(i+1)") { $0.address != nil }
    }
    a.connect(address: "[2001:db8::1]:12345")
    try ma.wait("拒绝公网连接地址") { !$0.warnings.isEmpty }
    let pairs = [(0,1), (0,2), (1,2)]
    for (i,j) in pairs { nodes[i].connect(address: monitors[j].state.address!) }
    for (i,j) in pairs {
        let left = monitors[i], right = monitors[j]
        try left.wait("加密握手 \(i+1)→\(j+1)") { $0.peers[ids[j]] != nil }
        try right.wait("加密握手 \(j+1)→\(i+1)") { $0.peers[ids[i]] != nil }
        let code = left.state.peers[ids[j]]!.verificationCode
        try check(code.count == 6 && right.state.peers[ids[i]]?.verificationCode == code, "双方校验码一致")
        nodes[i].confirm(id: ids[j], code: "invalid")
        nodes[i].sendText("forbidden", to: ids[j])
        nodes[i].confirm(id: ids[j], code: code)
        try right.wait("单侧确认不可传输") { $0.peers[ids[i]]?.confirmedThere == true && $0.peers[ids[i]]?.ready == false }
        nodes[j].confirm(id: ids[i], code: code)
        try left.wait("配对成功") { $0.peers[ids[j]]?.ready == true }
    }
    try check(monitors.allSatisfy { $0.state.trusted.count == 2 && $0.state.texts.isEmpty }, "三节点互信且无未授权数据")
    #if DEBUG
    try exerciseRoaming(nodes,monitors)
    try exerciseWall(nodes,monitors)
    #endif
    a.advertiseInternet(true)
    for i in [1,2] {
        try monitors[i].wait("发现可用出口 \(i)") { $0.peers[ids[0]]?.sharingInternet == true }
        nodes[i].requestInternet(ids[0])
        try ma.wait("收到入网请求") { $0.requests.contains(ids[i]) }
        let lease = InternetLease(network: 42, slot: i+1, dns: ["1.1.1.1"])
        a.grantInternet(lease, to: ids[i])
        try monitors[i].wait("收到独立地址 \(i)") { $0.leases[ids[0]] == lease }
        nodes[i].joinComplete(ids[0])
    }
    try ma.wait("一台主机与两台客户机协商完成") { $0.users.count == 2 }
    c.leaveInternet(ids[0])
    try ma.wait("单独离开不影响另一台") { $0.users == [ids[1]] }
    b.sendText("你好 ⚡️\nMac 三", to: ids[2])
    try mc.wait("客户机间双行文本") { $0.texts == ["你好 ⚡️\nMac 三"] }
    let inbox = temp.appendingPathComponent("收件箱")
    try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    let source = temp.appendingPathComponent("大文件.bin")
    let data = Data((0..<8192).map { UInt8($0 % 241) })
    var content = Data()
    for _ in 0..<1025 { content.append(data) }
    try content.write(to: source)
    let old = inbox.appendingPathComponent(source.lastPathComponent)
    try Data("keep".utf8).write(to: old)
    a.sendFile(source, to: ids[1]); c.benchmark(ids[0], megabytes: 16)
    try mb.wait("文件等待接收许可") { $0.files.values.contains { $0.status == .waiting } }
    guard let token = mb.state.files.values.first(where:{ $0.incoming && !$0.test && $0.status == .waiting && $0.name == source.lastPathComponent })?.id else { throw BridgeError("找不到待接收的文件") }
    b.accept(token, directory: inbox)
    try ma.wait("发送端收到校验确认") { $0.files[token]?.status == .complete }
    try mb.wait("接收端已完成交付") { $0.files[token]?.status == .complete }
    guard let received = mb.state.files[token],let result = received.url else { throw BridgeError("文件未交付") }
    try check(try Data(contentsOf: result) == content, "8 MiB 多帧文件内容一致")
    try check(try Data(contentsOf: old) == Data("keep".utf8), "重名文件保留")
    try check(received.digest?.count == 64 && received.digest == ma.state.files[token]?.digest, "SHA-256 完整性校验")
    try mc.wait("并发链路测速") { $0.files.values.contains { $0.test && $0.status == .complete && $0.bytesPerSecond > 0 } }
    let small = temp.appendingPathComponent("空文件")
    try Data().write(to: small)
    c.sendFile(small, to: ids[1])
    try mb.wait("接收空文件请求") { $0.files.values.contains { $0.name == "空文件" } }
    let empty = mb.state.files.values.first { $0.name == "空文件" }!.id
    b.accept(empty, directory: inbox)
    try mc.wait("零字节文件完成") { $0.files[empty]?.status == .complete }
    a.sendFile(source, to: ids[2])
    try mc.wait("取消前等待") { $0.files.values.contains { $0.incoming && !$0.test } }
    let declined = mc.state.files.values.first { $0.incoming && !$0.test }!.id
    c.cancel(declined)
    try ma.wait("对方取消后停止") { $0.files[declined]?.status.finished == true }
    try batchTest(temp,nodes,monitors,inbox)
    try folderTest(temp,nodes,monitors,inbox,source)
    b.stop()
    try ma.wait("断开检测") { $0.peers[ids[1]] == nil }
    try check(ma.state.publishing.isEmpty && mb.state.listings.isEmpty,"断开后不再共享文件夹")
    b.startLocalCheck()
    try mb.wait("恢复监听") { $0.address != nil }
    b.connect(address: ma.state.address!)
    try ma.wait("已配对设备重连免重复确认") { $0.peers[ids[1]]?.ready == true }
    a.forget(ids[1])
    try mb.wait("撤销双方信任") { !$0.trusted.contains(ids[0]) && $0.peers[ids[0]] == nil }
    try check(try !FileManager.default.contentsOfDirectory(atPath: inbox.path).contains { $0.hasSuffix(".part") }, "无残留临时文件")
}

do {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("FlashBridgeTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    try basic(temp)
    try routeTests()
    #if DEBUG
    try accessChecks(temp)
    try standbyChecks()
    try controlChannelTests()
    if CommandLine.arguments.contains("--parallel-only") {
        let group = try TestCluster(temp)
        defer { group.stop() }
        _ = try group.nodesWithThird()
        if CommandLine.arguments.contains("--video-only") {
            var policy = PeerAccess();policy.compute = true
            for node in group.nodes.dropFirst() { node.configureAccess([group.ids[0]:policy]) }
            try group.ma.wait("视频算力授权已生效") { $0.work.policy.values.filter(\.compute).count == 2 }
            try group.parallelMovies(temp)
        } else { try group.parallelChecks() }
    } else { try TestCluster(temp).run() }
    #endif
    if CommandLine.arguments.contains("--loopback") && !CommandLine.arguments.contains("--parallel-only") {
        #if DEBUG
        try testManyDisplays()
        try testGrantTransport()
        #endif
        for index in 1...3 {
            let dir = temp.appendingPathComponent("run-\(index)")
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            try integration(dir)
            try FileManager.default.removeItem(at:dir)
        }
    }
    print("\(checkCount) 项检查通过")
} catch {
    fputs("检查失败 \(error.localizedDescription)\n", stderr)
    exit(1)
}
