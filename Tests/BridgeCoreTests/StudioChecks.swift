#if DEBUG
@testable import BridgeCore
import Foundation

struct WorkResults {
    var access = [String:GrantMessage]()
    var input = InputTestState()
    var wall = WallTestState()
    var web = [WebPreview]()
    var answers = [UUID:Answer]()
    var engines = [String:String]()
    var policy = [String:PeerAccess]()
    var reports = [String:MachineReport]()
    var actions = [MiniAction]()
    var jobs = [UUID:MediaJob]()
    var batches = [UUID:ParallelBatch]()
    var snapshots = [UUID:SnapshotInfo]()
    mutating func handle(_ event:WorkEvent) {
        switch event {
        case .wall(let event): wall.handle(event)
        case .roaming(let event): input.handle(event)
        case .access(let id,let value):access[id] = value
        case .web(let previews): web = previews
        case .answer(let value): answers[value.id] = value
        case .engine(let id,let name): engines[id] = name
        case .permission(let id,let grant): policy[id] = grant
        case .report(let id,let report): reports[id] = report
        case .action(_,let action): actions.append(action)
        case .job(let job): jobs[job.id] = job
        case .parallel(let batch): batches[batch.id] = batch
        case .snapshot(let snapshot): snapshots[snapshot.id] = snapshot
        default: break
        }
    }
}

final class TestCluster {
    let ids:[String]
    let nodes:[MeshNode]
    let monitors:[Monitor]
    let temp:URL
    let fm = FileManager.default
    var a:MeshNode { nodes[0] }
    var b:MeshNode { nodes[1] }
    var ma:Monitor { monitors[0] }
    var mb:Monitor { monitors[1] }
    init(_ temp:URL) throws {
        self.temp = temp
        let keys = try (0..<3).map { _ in try Identity() }
        let ids = keys.map(\.deviceID)
        self.ids = ids
        let monitors = keys.map { _ in Monitor() }
        self.monitors = monitors
        nodes = keys.enumerated().map { i,key in
            MeshNode(identity:key,name:"Test \(i)",model:"Apple Silicon",trusted:Set(ids),onEvent:monitors[i].on)
        }
        try pair()
    }
    func pair() throws {
        try a.previewConnection(to:b)
        try ma.wait("协作版握手") { $0.peers[self.ids[1]]?.ready == true && $0.peers[self.ids[1]]?.advanced == true }
        try mb.wait("协作版双向连接") { $0.peers[self.ids[0]]?.ready == true }
    }
    func stop() { nodes.forEach { $0.shutdown() } }
    func run() throws {
        defer { stop() }
        let sampler = ReportSampler()
        _ = sampler.sample()
        let report = sampler.sample()
        try check(report.valid,"读取主机资源快照")
        try ma.wait("新权限默认关闭") { $0.work.policy[self.ids[1]]?.enabled == false }
        var policy = PeerAccess(); policy.monitor = true; policy.manage = true
        b.configureAccess([ids[0]:policy]); b.publishReport(report)
        try ma.wait("被授权节点收到硬件快照") { $0.work.reports[self.ids[1]]?.chip == report.chip }
        a.requestAction(.locate,on:ids[1])
        try mb.wait("允许远程响铃") { $0.work.actions.contains(.locate) }
        b.configureAccess([:])
        try ma.wait("撤销后停止共享资源") { $0.work.reports[self.ids[1]] == nil && $0.work.policy[self.ids[1]]?.manage == false }
        let file = temp.appendingPathComponent("素材-恢复测试.bin")
        let out = temp.appendingPathComponent("In")
        try Data().write(to:file)
        let handle = try FileHandle(forWritingTo:file)
        for i in 0..<88 { try handle.write(contentsOf:Data(repeating:UInt8(i),count:1_048_576)) }
        try handle.close()
        a.sendFile(file,to:ids[1])
        try mb.wait("收到支持续传的文件") { $0.files.values.contains(where: { $0.resumable }) }
        let token = mb.state.files.values.first(where:{ $0.resumable })!.id
        b.accept(token,directory:out)
        try mb.wait("已写入部分文件") { ($0.files[token]?.bytes ?? 0) > 0 }
        b.pauseFile(token)
        try ma.wait("对端同步暂停") { $0.files[token]?.status == .paused }
        let paused = mb.state.files[token]!.bytes
        a.resumeFile(token)
        try mb.wait("从断点继续") { $0.files[token]?.status == .active && $0.files[token]?.resumeOffset == paused }
        b.stop()
        try ma.wait("物理链路丢失时保留发送任务") { $0.files[token]?.status == .interrupted && $0.peers.isEmpty }
        try mb.wait("保留接收进度") { $0.files[token]?.status == .interrupted && $0.peers.isEmpty }
        let offset = mb.state.files[token]!.bytes
        try pair()
        try ma.wait("重连后自动续传并校验",timeout:20) { $0.files[token]?.status == .complete }
        try check(ma.state.files[token]?.resumeOffset == offset && offset > 0,"接收端协商续传偏移量")
        try check(fm.contentsEqual(atPath:file.path,andPath:out.appendingPathComponent(file.lastPathComponent).path),"续传后逐字节一致")
        try batchTest(temp,nodesWithThird(),monitors,out)
        try folderTest(temp,nodes,monitors,out,file)
        try fanOut()
        try mediaChecks()
        try parallelChecks()
        try snapshotChecks()
        try serviceChecks()
        try testRoamGeometry()
        try testWall()
        let beforeDrive = Set(try fm.contentsOfDirectory(atPath:temp.path))
        let drive = try DriveCheck().measure(temp)
        try check(drive.read > 0 && drive.write > 0,"本机顺序写入并校验 128 MiB")
        let cancelDrive = DriveCheck()
        try expectFailure("测速可中途取消") { _ = try cancelDrive.measure(temp) { _ in cancelDrive.cancel() } }
        try check(try Set(fm.contentsOfDirectory(atPath:temp.path)) == beforeDrive,"测速和取消均未遗留临时文件")
        if CommandLine.arguments.contains("--loopback") { try codecChecks() }
    }
    func fanOut() throws {
        let source = temp.appendingPathComponent("两台同时接收.zip")
        let bytes = Data(repeating:0x2a,count:3_000_123)
        try bytes.write(to:source)
        let name = source.lastPathComponent
        let opened = DispatchSemaphore(value:0)
        a.sendFile(source,toDevices:[ids[1],ids[2],ids[1]]) {
            try? self.fm.removeItem(at:source)
            opened.signal()
        }
        try check(opened.wait(timeout:.now()+2) == .success && !fm.fileExists(atPath:source.path),"多台发送只需打包一次")
        for i in 1...2 {
            try monitors[i].wait("两个目标分别确认") { $0.files.values.contains { $0.name == name && $0.status == .waiting } }
        }
        let transfers = Array(ma.state.files.values.filter { $0.name == name })
        try check(transfers.count == 2,"合并相同目标")
        let accepted = transfers.first { $0.peerID == ids[1] }!.id
        let denied = transfers.first { $0.peerID == ids[2] }!.id
        nodes[2].cancel(denied)
        let destination = temp.appendingPathComponent("group")
        b.accept(accepted,directory:destination)
        try ma.wait("一端拒绝仍可完成另一端传输") { m in
            if case .stopped = m.files[denied]?.status { return m.files[accepted]?.status == .complete }
            return false
        }
        try check(try Data(contentsOf:destination.appendingPathComponent(name)) == bytes,"释放临时压缩包后读到完整内容")
    }
    func nodesWithThird() throws -> [MeshNode] {
        try nodes[2].previewConnection(to:a); try nodes[2].previewConnection(to:b)
        try monitors[2].wait("第三台加入") { $0.peers.values.filter(\.ready).count == 2 }
        return nodes
    }
}
#endif
