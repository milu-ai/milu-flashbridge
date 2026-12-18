import Foundation
import Darwin

public struct PeerAccess: Codable, Equatable {
    public var monitor = false
    public var manage = false
    public var compute = false
    public var backup = false
    public var ai = false
    public init() {}
    public var enabled: Bool { monitor || manage || compute || backup || ai }
}

public struct MachineReport: Codable, Equatable {
    public let chip: String
    public let cores: Int
    public let gpuCores: Int?
    public let cpu: Double?
    public let memory: UInt64
    public let memoryUsed: UInt64?
    public let diskFree: Int64?
    public let diskTotal: Int64?
    public let uptime: TimeInterval
    public let system: String
    public let thermal: String
    public let lowPower: Bool
    public let runningJobs: Int
    public let awake: Bool
    public let engine: String
    public let model: String

    var valid: Bool {
        chip.utf8.count <= 256 && model.utf8.count <= 256 && (1...2048).contains(cores)
        && (0...1).contains(cpu ?? 0) && (memoryUsed ?? 0) <= memory && memory > 0
        && (diskTotal ?? 0) >= (diskFree ?? 0) && (diskFree ?? 0) >= 0
        && (0...1.0e10).contains(uptime) && thermal.count < 30 && system.count < 80 && engine.count < 200
    }
}

/// One sampler per process or test. Use deltas of user, system, idle and nice
/// ticks. Wired, active and compressed pages approximate the active footprint.
public final class ReportSampler: @unchecked Sendable {
    private var previous: [UInt32]?
    private var chip: String?
    private var graphicsCount: Int?
    private let lock = NSLock()
    public init() {}

    private func platform() {
        guard chip == nil else { return }
        var n = 0
        let key = "machdep.cpu.brand_string"
        if sysctlbyname(key,nil,&n,nil,0) == 0 && (2...512).contains(n) {
            var data = [CChar](repeating:0,count:n)
            if sysctlbyname(key,&data,&n,nil,0) == 0 { chip = String(cString:data) }
        }
        if let dump = try? ShellTool.run("/usr/sbin/system_profiler",["SPHardwareDataType","SPDisplaysDataType","-json"],timeout:10),
           let root = try? JSONSerialization.jsonObject(with:Data(dump.output.utf8)) as? [String:Any] {
            let hardware = (root["SPHardwareDataType"] as? [[String:Any]])?.first
            let gpu = (root["SPDisplaysDataType"] as? [[String:Any]])?.first
            chip = hardware?["chip_type"] as? String ?? chip
            if let count = gpu?["sppci_cores"] { graphicsCount = Int("\(count)") }
        }
        chip = chip ?? Hardware.modelName()
    }

    public func sample(jobs:Int = 0, awake:Bool = false, engine:String = "") -> MachineReport {
        lock.lock(); defer { lock.unlock() }
        platform()
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_,host) }
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride/MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to:&load) { ptr in
            ptr.withMemoryRebound(to:integer_t.self,capacity:capacity) { host_statistics(host,HOST_CPU_LOAD_INFO,$0,&count) }
        }
        var busy:Double?
        if result == KERN_SUCCESS {
            let t = load.cpu_ticks, ticks = [t.0,t.1,t.2,t.3]
            if let previous {
                let delta = zip(ticks,previous).map { Double($0 &- $1) }, total = delta.reduce(0,+)
                if total > 0 { busy = min(1,max(0,1-delta[2]/total)) }
            }
            previous = ticks
        }
        var virtual = vm_statistics64()
        var pages = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let width = Int(pages)
        let status = withUnsafeMutablePointer(to:&virtual) { ptr in
            ptr.withMemoryRebound(to:integer_t.self,capacity:width) { host_statistics64(host,HOST_VM_INFO64,$0,&pages) }
        }
        let process = ProcessInfo.processInfo
        let used = (UInt64(virtual.active_count)+UInt64(virtual.wire_count)+UInt64(virtual.compressor_page_count)) * UInt64(vm_kernel_page_size)
        let disk = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys:[.volumeTotalCapacityKey,.volumeAvailableCapacityKey])
        let os = process.operatingSystemVersion
        let thermal: String
        switch process.thermalState {
        case .nominal: thermal = "正常"
        case .fair: thermal = "温热"
        case .serious: thermal = "偏热"
        case .critical: thermal = "过热"
        @unknown default: thermal = "未知"
        }
        return MachineReport(chip:chip ?? "Mac",cores:max(1,process.activeProcessorCount),gpuCores:graphicsCount,
                             cpu:busy,memory:process.physicalMemory,
                             memoryUsed:status == KERN_SUCCESS ? min(used,process.physicalMemory) : nil,
                             diskFree:disk?.volumeAvailableCapacity.map(Int64.init),diskTotal:disk?.volumeTotalCapacity.map(Int64.init),
                             uptime:process.systemUptime,system:"macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                             thermal:thermal,lowPower:process.isLowPowerModeEnabled,runningJobs:jobs,
                             awake:awake,engine:engine,model:Hardware.modelName())
    }
}

public enum MiniAction: String, Codable, CaseIterable {
    case locate = "响铃定位"
    case stayAwake = "保持唤醒 1 小时"
    case allowSleep = "解除保持唤醒"
}

public enum WorkEvent {
    case permission(String,PeerAccess)
    case report(String,MachineReport?)
    case action(String,MiniAction)
    case actionReply(String,String)
    case job(MediaJob)
    case parallel(ParallelBatch)
    case snapshot(SnapshotInfo)
    case engine(String,String?)
    case answer(Answer)
    case servingAI(String,UUID,Bool)
    case web([WebPreview])
    case roaming(RoamEvent)
    case wall(WallEvent)
    case access(String,GrantMessage)
}

final class WorkState {
    var access: [String:PeerAccess] = [:]
    var remote: [String:PeerAccess] = [:]
    var report: MachineReport?
    var lastCommand: [String:Date] = [:]
    var backupRoot: URL?
    let backupQueue = DispatchQueue(label:"cn.flashbridge.backup",qos:.utility)
    var copies = [UUID:SnapshotRun]()
    var parallel: ParallelRun?
    var renders = [UUID:RenderWork]()
    var renderOrder = [UUID]()
    var isFinishing = false
    var inference = [UUID:InferenceTask]()
    var engines = [String:String]()
    var ai = LanguageConfig()
    let web = PreviewHub()
}

private enum RoomSignal: Codable {
    case permission(PeerAccess)
    case report(MachineReport)
    case action(MiniAction)
    case reply(String)
}

extension Peer {
    func transmit<T:Encodable>(_ topic:String, _ value:T) {
        guard info.ready,info.advanced,!revoking,let payload = try? JSONEncoder().encode(value),
              payload.count <= 175_000 else { return }
        send(Control(.workspace,text:topic,payload:payload))
    }
}

extension MeshNode {
    func workEvent(_ event:WorkEvent) { emit(.workspace(event)) }
    public func configureAccess(_ grants: [String:PeerAccess],backupRoot:URL? = nil) {
        queue.async { [self] in
            work.backupRoot = backupRoot
            for (id,old) in work.access where grants[id] != old {
                changedPermissions(id,old:old,next:grants[id] ?? .init())
            }
            work.access = grants
            for peer in peers.values where peer.info.ready && peer.info.advanced { sendPolicy(peer) }
        }
    }

    public func publishReport(_ report:MachineReport) {
        queue.async { [self] in
            work.report = report
            for peer in peers.values where work.access[peer.info.id]?.monitor == true && peer.info.ready {
                peer.transmit("control",RoomSignal.report(report))
            }
        }
    }

    public func requestAction(_ action:MiniAction, on id:String) {
        queue.async { [self] in
            guard work.remote[id]?.manage == true, let peer = peers[id],peer.info.ready else {
                emit(.notice("对方尚未允许远程管理")); return
            }
            peer.transmit("control",RoomSignal.action(action))
        }
    }

    public func actionResponse(_ text:String,to id:String) {
        queue.async { self.peers[id]?.transmit("control",RoomSignal.reply(TextSafety.label(text,limit:100))) }
    }

    private func sendPolicy(_ peer:Peer) {
        var access = work.access[peer.info.id] ?? .init()
        if work.backupRoot == nil { access.backup = false }
        peer.transmit("control",RoomSignal.permission(access))
        announceEngine(peer)
        if access.monitor,let report = work.report {
            peer.transmit("control",RoomSignal.report(report))
        }
    }
    func workConnected(_ peer:Peer) { sendPolicy(peer) }

    func receiveWork(_ command:Control,peer:Peer) throws {
        guard peer.info.ready,peer.info.advanced,!peer.revoking,let payload = command.payload,
              payload.count <= 175_000 else { throw BridgeError("无效的协作消息") }
        let id = peer.info.id
        switch command.text {
        case "access": try receiveAccess(payload,peer:peer)
        case "wall": try receiveWallPolicy(payload,peer:peer)
        case "roam": try receiveRoamPolicy(payload,peer:peer)
        case "web": try receivePreview(payload,peer:peer)
        case "ai": try receiveInference(payload,peer:peer)
        case "copy": try receiveCopy(payload,peer:peer)
        case "media": try receiveJob(payload,peer:peer)
        case "control":
            switch try JSONDecoder().decode(RoomSignal.self,from:payload) {
            case .permission(let policy):
                work.remote[id] = policy
                if let run = work.parallel, !(run.info.kind.usesAI ? policy.ai : policy.compute) {
                    excludeParallel(id, reason:"对方已收回算力授权")
                }
                workEvent(.permission(id,policy))
                if !policy.monitor { workEvent(.report(id,nil)) }
            case .report(let report):
                guard work.remote[id]?.monitor == true,report.valid else { return }
                workEvent(.report(id,report))
            case .action(let value):
                guard work.access[id]?.manage == true else {
                    peer.transmit("control",RoomSignal.reply("该设备未获管理权限")); return
                }
                if let last = work.lastCommand[id],Date().timeIntervalSince(last) < 1 { return }
                work.lastCommand[id] = Date()
                workEvent(.action(id,value))
            case .reply(let message):
                workEvent(.actionReply(id,TextSafety.label(message,limit:120)))
            }
        default: break
        }
    }

    func changedPermissions(_ id:String,old:PeerAccess,next:PeerAccess) {
        if old.ai && !next.ai {
            for entry in Array(work.inference.values) where entry.peer == id && entry.item == nil { finishAI(entry.key,error:"已撤销 AI 权限") }
        }
        if old.backup && !next.backup {
            for run in Array(work.copies.values) where run.info.origin == id { endCopy(run,error:"已撤销备份权限") }
        }
        if old.compute && !next.compute {
            for job in Array(work.renders.values) where job.item.assisting && job.item.origin == id { endJob(job,error:"已撤销计算权限") }
        }
        if old.manage && !next.manage { workEvent(.action(id,.allowSleep)) }
    }
    func workDisconnected(_ id:String) {
        excludeParallel(id, reason:"设备已断开")
        endRoamingWith(id)
        endWallWith(id)
        for item in Array(work.web.offers.values) where item.peer == id { removeWeb(item.id) }
        work.engines[id] = nil; workEvent(.engine(id,nil))
        for entry in Array(work.inference.values) where entry.peer == id { finishAI(entry.key,error:"节点已离线") }
        for run in Array(work.copies.values) where run.remote == id { endCopy(run,error:"备份节点断开",notify:false) }
        for job in Array(work.renders.values) where job.otherID == id && !job.isLocal { endJob(job,error:"节点已离线",notify:false) }
        work.remote[id] = nil
        work.lastCommand[id] = nil
        workEvent(.permission(id,.init()))
        workEvent(.report(id,nil))
        managed = managed.filter { $0.value.peer != id }
    }
    func forgetWork(_ id:String) {
        if let old = work.access.removeValue(forKey:id) { changedPermissions(id,old:old,next:.init()) }
        workDisconnected(id)
        for flow in Array(flows.values) where flow.info.peerID == id { cancelInternal(flow,reason:"已取消配对",notify:false) }
    }
    func tickWork() {
        tickCopies()
        for stream in Array(work.web.streams.values) where Date().timeIntervalSince(stream.lastActivity) > (stream.started ? 240 : 12) { stopWeb(stream) }
        for entry in Array(work.inference.values) where Date().timeIntervalSince(entry.start) > 270 { finishAI(entry.key,error:"推理超时") }
        for job in Array(work.renders.values) where !job.isLocal && job.item.phase != .queued && Date().timeIntervalSince(job.lastUpdate) > 150 {
            endJob(job,error:"节点响应超时")
        }
    }
    func shutdownWork() {
        work.isFinishing = true
        if let run = work.parallel { finishParallel(run, phase:.cancelled) }
        clearLocalInput()
        stopPublishingDisplay()
        for key in Array(work.web.offers.keys) { removeWeb(key) }
        for key in Array(work.inference.keys) { finishAI(key,error:"已退出") }
        for run in Array(work.copies.values) { endCopy(run,error:"已退出") }
        for job in Array(work.renders.values) { endJob(job,error:"已退出") }
    }
}
