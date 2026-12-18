import AppKit
import BridgeCore
import UniformTypeIdentifiers

struct ParallelDraft {
    var kind = ParallelTask.pdf
    var files = [URL]()
    var excluded = Set<String>()
    var submitting = false
    var history = [ParallelBatch]()
    var comparison: ParallelBatch?

    mutating func choose(_ newKind:ParallelTask) {
        if kind == newKind { return }
        kind = newKind
        if files.count > kind.inputLimit || !files.allSatisfy(kind.accepts) { files.removeAll() }
    }
}

extension AppState {
    func workerIssue(_ id:String,for kind:ParallelTask) -> String? {
        if id == localID {
            guard !localID.isEmpty else { return "本机尚未就绪" }
            if kind.usesAI && !desk.language.configured { return "请配置本地 AI" }
        } else {
            if access.restricted || access.relinquishing[id] != nil { return "已暂停或放弃授权" }
            guard studioPeers.contains(where:{ $0.id == id }) else { return "设备离线或版本过旧" }
            if kind.usesAI {
                guard desk.permitted[id]?.ai == true else { return "需对方开启「使用本机 AI」" }
                if desk.engines[id] == nil || desk.engines[id]?.hasSuffix(" · 待配置") == true { return "对方需要配置模型" }
            } else if desk.permitted[id]?.compute != true { return "需对方开启「分担媒体任务」" }
        }
        return nil
    }
    var parallelCandidates:[String] { [localID] + paired.map(\.id) }
    func parallelWorkers(_ kind:ParallelTask) -> [String] {
        let available = parallelCandidates.filter {
            !desk.draft.excluded.contains($0) && workerIssue($0,for:kind) == nil
        }
        // Prefer a cool, idle node for the first fragment. Missing telemetry
        // never requires granting additional monitoring privileges.
        func load(_ id:String) -> Int {
            guard let r = desk.reports[id],let date = desk.updated[id],date.timeIntervalSinceNow > -20 else { return 30 }
            let heat = r.thermal == "过热" ? 400 : r.thermal == "偏热" ? 200 : 0
            return heat + (r.runningJobs > 0 ? 140 : 0) + (r.lowPower ? 50 : 0) + Int(100 * (r.cpu ?? 0.3))
        }
        return available.sorted { load($0) < load($1) }
    }
    func chooseParallelFiles() {
        let picker = NSOpenPanel()
        let kind = desk.draft.kind
        picker.title = kind.title
        picker.prompt = "选择"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = kind.isBatch
        switch kind {
        case .trial: return
        case .pdf: picker.allowedContentTypes = [.pdf]
        case .video: picker.allowedContentTypes = [.movie]
        case .summary, .translation:
            picker.allowedContentTypes = [.plainText]+["md","markdown"].compactMap { UTType(filenameExtension:$0) }
        case .media(let recipe):
            picker.allowedContentTypes = recipe.category == "视频" ? (recipe == .audio ? [.movie,.audio] : [.movie]) : [.image]
        }
        picker.begin { [weak self] result in
            guard let self,result == .OK,self.desk.draft.kind == kind else { return }
            self.addParallelFiles(picker.urls)
        }
    }

    func addParallelFiles(_ urls:[URL]) {
        guard !urls.isEmpty else { return }
        var draft = desk.draft
        if draft.files.isEmpty,!draft.kind.accepts(urls[0]) || (!draft.kind.isBatch && urls.count > 1) {
            let candidates:[ParallelTask] = [.pdf,.summary,.video,.media(.preview),.media(.h264),.media(.audio)]
            if let match = candidates.first(where:{ urls.count <= $0.inputLimit && urls.allSatisfy($0.accepts) }) {
                draft.choose(match)
            }
        }
        if !draft.kind.isBatch && urls.count != 1 { tell("这个任务每次选择一个文件",warning:true); return }
        var seen = Set(draft.kind.isBatch ? draft.files:[])
        let accepted = urls.filter { draft.kind.accepts($0) && seen.insert($0).inserted }
        let room = draft.kind.inputLimit - (draft.kind.isBatch ? draft.files.count : 0)
        if !accepted.isEmpty {
            draft.files = (draft.kind.isBatch ? draft.files:[]) + accepted.prefix(room)
            desk.draft = draft
        }
        let ignored = urls.count - min(room,accepted.count)
        if ignored > 0 { tell("已跳过 \(ignored) 项重复、格式不匹配或超出数量限制的文件",warning:true) }
    }

    func showParallelBoard() {
        wall.focus(nil)
        wall.progressTab = true
        section = .wall
    }

    func submitParallel(trial:Bool = false,retry:ParallelBatch? = nil,compare:ParallelBatch? = nil) {
        guard !desk.parallelBusy,!desk.draft.submitting,let mesh else { tell("请等待当前任务结束或本机就绪");return }
        let kind = retry?.kind ?? (trial ? .trial : desk.draft.kind)
        let inputs = retry?.failedInputs ?? (trial ? [] : desk.draft.files)
        let previous = retry.map { Set($0.workers.map(\.id)) }
        if let compare {
            guard trial,compare.kind == .trial,compare.phase == .finished,compare.participating > 1,
                  compare.id == desk.parallel?.id, !localID.isEmpty else { return }
        }
        let selected = compare != nil ? [localID] : parallelWorkers(kind).filter { previous?.contains($0) ?? true }
        guard !selected.isEmpty else { tell("没有可用的处理设备，请检查授权或勾选本机",warning:true);return }
        guard kind == .trial || (!inputs.isEmpty && inputs.allSatisfy(kind.accepts)) else { tell("请先选择文件");return }
        let remote = selected.filter { $0 != localID }
        let permission:DeviceRight = kind.usesAI ? .textDelivery:.mediaDelivery
        let ask = remote.filter { !access.permits(permission,from:$0) }
        if !ask.isEmpty && kind != .trial {
            let alert = NSAlert()
            alert.messageText = "允许把任务分给这些 Mac？"
            let payload:String
            switch kind {
            case .pdf: payload = "各自分配到的 PDF 页面图像"
            case .video: payload = "分配到的视频片段（不含原音轨）"
            case .summary,.translation: payload = "分配到的原文段落，交由对方配置的 AI 服务处理"
            default: payload = "各自分配到的完整素材"
            }
            let list = remote.map { displayName($0)+" · "+$0.prefix(8).uppercased() }.joined(separator:"\n")
            alert.informativeText = "通过雷雳网桥加密发送\(payload)。工作机可以读取内容，只选择你信任的设备。\n\n"+list
            alert.showsSuppressionButton = mayGrant && !access.restricted
            alert.suppressionButton?.title = kind.usesAI ? "记住这些设备，分发长文免确认" : "记住这些设备，分发媒体任务免确认"
            alert.addButton(withTitle:"开始处理")
            alert.addButton(withTitle:"取消")
            let generation = accessGeneration
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            guard generation == accessGeneration,remote.allSatisfy({workerIssue($0,for:kind) == nil}) else {
                tell("设备或授权已变化，请检查后重新开始",warning:true);return
            }
            if alert.suppressionButton?.state == .on {
                for id in ask { setRight(permission,enabled:true,for:id) }
            }
        }
        desk.draft.comparison = compare
        desk.draft.submitting = true
        mesh.startParallel(kind,files:inputs,workers:selected,destination:desk.output)
        showParallelBoard()
    }

    func receiveParallel(_ batch:ParallelBatch) {
        desk.draft.submitting = false
        desk.parallel = batch
        guard batch.phase.ended else { return }
        desk.draft.history.insert(batch,at:0)
        desk.draft.history = Array(desk.draft.history.prefix(8))
        nextReport = .distantPast
        let message = batch.kind.title + " · " + batch.phase.rawValue
        if section == .wall && wall.progressTab { record(message,warning:batch.issue != nil) }
        else { tell(message,warning:batch.issue != nil) }
    }

    func revealParallel(_ file:URL) {
        guard FileManager.default.fileExists(atPath:file.path) else { tell("成品已移动或删除",warning:true);return }
        if wall.fullScreen { wall.toggleFullScreen() }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}
