import AppKit
import SwiftUI
import BridgeCore

struct BackupPlan: Codable, Identifiable {
    var id = UUID()
    var folder: URL
    var device: String?
    var destination: URL?
    var automatic = false
    var lastStart: Date?
    var lastSuccess: Date?
}

struct SavedVersion: Identifiable, Codable {
    let id: UUID
    let title: String
    let location: URL
    let date: Date
    let count: Int
    let bytes: Int64
    let from: String
}

struct DeskState {
    var drive:DriveCheck?
    var driveProgress = 0.0
    var drives = [DriveResult]()
    var reports = [String:MachineReport]()
    var updated = [String:Date]()
    var cpuHistory = [String:[Double]]()
    var granted = [String:PeerAccess]()
    var permitted = [String:PeerAccess]()
    var awakeUntil = [String:Date]()
    var jobs = [MediaJob]()
    var snapshots = [SnapshotInfo]()
    var web = [WebPreview]()
    var engines = [String:String]()
    var answers = [Answer]()
    var serving = [UUID:String]()
    var language = LanguageConfig()
    var modelNames = [String]()
    var loadingModels = false
    var engineIssue: String?
    var useExtract = false
    var notes = ""
    var extract:Extract?
    var analyzing = false
    var prompt = ""
    var chatPeer = ""
    var recipe: MediaRecipe = .proxy
    var localWorker = true
    var workers = Set<String>()
    var staged = [URL]()
    var plans = [BackupPlan]()
    var versions = [SavedVersion]()
    var restoring: String?
    var recovery: SnapshotRecovery?
    var source: URL?
    var backupTarget = ""
    var output = DeskState.folder("麋鹿闪桥成品")
    var storage = DeskState.folder("麋鹿闪桥备份")
    var destination: URL?
    var activeJobs: [MediaJob] { jobs.filter { !$0.phase.complete } }
    var activeCopies: [SnapshotInfo] { snapshots.filter { !$0.phase.complete } }
    var busy: Bool {
        drive != nil || !serving.isEmpty || answers.contains(where:\.pending) || !activeJobs.isEmpty || !activeCopies.isEmpty || restoring != nil
    }
    static func folder(_ name: String) -> URL {
        let base = FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask)[0]
        if name.hasPrefix("麋鹿") {
            let prior = base.appendingPathComponent(String(name.dropFirst(2)),isDirectory:true)
            if (try? FileManager.default.attributesOfItem(atPath:prior.path)[.type] as? FileAttributeType) == .typeDirectory {
                return prior
            }
        }
        return base.appendingPathComponent(name,isDirectory:true)
    }
}

extension AppState {
    var studioPeers: [NearbyMac] { paired.filter(\.advanced) }
    func nameFor(_ id: String) -> String { id == localID ? "本机" : displayName(id) }
    func readSetting<T:Decodable>(_ key:String, fallback:T) -> T {
        guard let data = defaults.data(forKey:key),let value = try? JSONDecoder().decode(T.self,from:data) else { return fallback }
        return value
    }
    func saveSetting<T:Encodable>(_ key:String, _ value:T) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data,forKey:key) }
    }
    func restoreDesk() {
        desk.granted = readSetting("access.v2",fallback:desk.granted).filter { trusted[$0.key] != nil }
        desk.language = readSetting("language.v2",fallback:desk.language)
        desk.versions = readSetting("versions.v2",fallback:desk.versions)
        desk.plans = readSetting("plans.v2",fallback:desk.plans)
        desk.output = defaults.url(forKey:"output.v2") ?? desk.output
        desk.storage = defaults.url(forKey:"storage.v2") ?? desk.storage
        desk.destination = defaults.url(forKey:"destination.v2")
    }
    func applyAccess() { mesh?.configureAccess(desk.granted,backupRoot:desk.storage) }

    func authorize(_ id:String,_ permission:PeerAccess) {
        guard trusted[id] != nil else { return }
        desk.granted[id] = permission.enabled ? permission : nil
        saveSetting("access.v2",desk.granted)
        if !permission.manage { desk.awakeUntil[id] = nil; updatePower() }
        applyAccess()
        nextReport = .distantPast
    }
    func revokeAll(_ id:String) {
        authorize(id,.init())
        clearDeskSession(id)
        desk.plans.removeAll { $0.device == id }; saveSetting("plans.v2",desk.plans)
        desk.answers.removeAll { $0.peerID == id }
        if case .grant(let device) = panel, device == id { panel = nil }
    }
    func clearDeskSession(_ id:String) {
        desk.permitted[id] = nil; desk.engines[id] = nil
        desk.awakeUntil[id] = nil; desk.workers.remove(id)
        updateReport(id,nil)
        updatePower()
    }

    func refreshDesk() {
        let now = Date()
        if desk.awakeUntil.values.contains(where:{ $0 <= now }) {
            desk.awakeUntil = desk.awakeUntil.filter { $0.value > now }
            updatePower()
        }
        guard !samplingReport, now >= nextReport, !localID.isEmpty else { return }
        let active = section == .control || desk.granted.contains { $0.value.monitor && previousConnection($0.key) }
        nextReport = now.addingTimeInterval(active ? 3 : 12)
        samplingReport = true
        let jobs = desk.activeJobs.filter { $0.worker == localID }.count + desk.serving.count
            + desk.answers.filter { $0.peerID == localID && $0.pending }.count
        let awake = !desk.awakeUntil.isEmpty || (self.awake && (sending || state != .off))
        let sampler = reportSampler
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let report = sampler.sample(jobs:jobs,awake:awake)
            DispatchQueue.main.async {
                guard let self else { return }
                self.samplingReport = false
                self.updateReport(self.localID,report)
                self.mesh?.publishReport(report)
            }
        }
    }
    private func previousConnection(_ id:String) -> Bool { studioPeers.contains { $0.id == id } }

    func updateReport(_ id:String,_ report:MachineReport?) {
        desk.reports[id] = report
        if let report {
            desk.updated[id] = Date()
            if let cpu = report.cpu {
                var history = desk.cpuHistory[id] ?? []
                history.append(cpu); desk.cpuHistory[id] = Array(history.suffix(24))
            }
        } else { desk.updated[id] = nil; desk.cpuHistory[id] = nil }
    }

    func performManagement(_ action:MiniAction,requester id:String) {
        guard id == localID || desk.granted[id]?.manage == true || action == .allowSleep else { return }
        let reply: String
        switch action {
        case .locate: NSSound.beep(); NSApp.requestUserAttention(.informationalRequest); reply = "已响铃"
        case .stayAwake:
            desk.awakeUntil[id] = Date().addingTimeInterval(3600)
            reply = "已阻止闲置睡眠 1 小时"
        case .allowSleep:
            guard desk.awakeUntil.removeValue(forKey:id) != nil else {
                if id != localID { mesh?.actionResponse("此设备没有保持请求",to:id) }
                return
            }
            reply = "已解除该设备的保持请求"
        }
        nextReport = .distantPast; updatePower()
        if id != localID { mesh?.actionResponse(reply,to:id) }
        tell("\(nameFor(id)) · \(reply)")
    }

    func handleWork(_ event:WorkEvent) {
        switch event {
        case .wall(let event):wall.event(event);return
        case .roaming(let event):roamer.event(event);return
        case .permission(let id,let access):
            let before = desk.permitted[id]
            desk.permitted[id] = access
            if !access.compute { desk.workers.remove(id) }
            if access.backup && before?.backup != true {
                for plan in desk.plans where plan.automatic && plan.device == id && (plan.lastStart?.timeIntervalSinceNow ?? -601) < -600 {
                    runPlan(plan)
                }
            }
        case .report(let id,let report): updateReport(id,report)
        case .action(let id,let action): performManagement(action,requester:id)
        case .actionReply(let id,let reply): tell("\(displayName(id)) · \(reply)")
        case .job(let item):
            if let index = desk.jobs.firstIndex(where:{ $0.id == item.id }) { desk.jobs[index] = item }
            else { desk.jobs.insert(item,at:0) }
            if item.phase.complete {
                if desk.jobs.count > 600,let index = desk.jobs.lastIndex(where:{ $0.phase.complete }) { desk.jobs.remove(at:index) }
                if desk.activeJobs.isEmpty {
                    if case .failed(let reason) = item.phase { tell("最后一项处理失败 · "+reason,warning:true) }
                    else { tell("媒体队列已结束，可在媒体工坊查看结果") }
                }
            }
        case .snapshot(let item): receiveSnapshot(item)
        case .web(let values): desk.web = values
        case .engine(let id,let value): desk.engines[id] = value
        case .answer(let answer):
            if let i = desk.answers.firstIndex(where:{ $0.id == answer.id }) { desk.answers[i] = answer }
            else { desk.answers.insert(answer,at:0) }
            if desk.answers.count > 80,let i = desk.answers.lastIndex(where:{ !$0.pending }) { desk.answers.remove(at:i) }
        case .servingAI(let id,let key,let active):
            desk.serving[key] = active ? id : nil
            if active { record("\(displayName(id)) 正在使用本机 AI") }
        }
        updatePower()
    }

    func chooseFolder(_ title:String, _ apply:@escaping (URL)->Void) {
        let panel = NSOpenPanel()
        panel.title = title; panel.prompt = "选择文件夹"
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.begin { result in
            guard result == .OK,let url = panel.url else { return }
            apply(url.resolvingSymlinksInPath())
        }
    }
    func revealFolder(_ url:URL) {
        do {
            try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
            guard NSWorkspace.shared.open(url) else { throw BridgeError("无法在访达打开文件夹") }
        } catch { tell(error.localizedDescription,warning:true) }
    }
}
