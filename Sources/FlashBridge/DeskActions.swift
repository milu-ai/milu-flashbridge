import AppKit
import SwiftUI
import BridgeCore
import UniformTypeIdentifiers

extension AppState {
    func saveBackup(start:Bool) {
        guard let folder = desk.source else { return }
        let id = desk.backupTarget.isEmpty ? nil : desk.backupTarget
        let dest = id == nil ? desk.destination : nil
        guard let folderInfo = try? folder.resourceValues(forKeys:[.isDirectoryKey]),
              folderInfo.isDirectory == true,folder.path != "/",!folder.lastPathComponent.hasPrefix("."),
              dest != nil || id != nil else { tell("请先选择可用的项目和目标",warning:true);return }
        if let dest,(folder.pathComponents.starts(with:dest.pathComponents) || dest.pathComponents.starts(with:folder.pathComponents)) {
            tell("源目录与备份目录不能彼此包含",warning:true);return
        }
        var plan = BackupPlan(folder:folder,device:id,destination:dest)
        if let saved = desk.plans.first(where:{ $0.folder == folder && $0.device == id && $0.destination == dest }) {
            plan = saved
        } else {
            desk.plans.insert(plan,at:0);saveSetting("plans.v2",desk.plans)
        }
        if start { runPlan(plan) } else { tell("备份方案已保存") }
    }

    func runPlan(_ plan:BackupPlan) {
        if let peer = plan.device,desk.permitted[peer]?.backup != true {
            tell("请连接 \(displayName(peer)) 并允许接收备份",warning:true);return
        }
        if let folder = plan.destination,!FileManager.default.fileExists(atPath:folder.path) {
            tell("备份目录不可用，请检查外接磁盘",warning:true);return
        }
        guard FileManager.default.fileExists(atPath:plan.folder.path),!desk.activeCopies.contains(where:{
            $0.origin == localID && $0.source == plan.folder && $0.destination == (plan.device ?? localID)
        }) else { tell("源目录不可用或已有同一备份正在运行",warning:true);return }
        guard let i = desk.plans.firstIndex(where:{ $0.id == plan.id }) else { return }
        desk.plans[i].lastStart = Date();saveSetting("plans.v2",desk.plans)
        mesh?.backup(folder:plan.folder,to:plan.device,local:plan.destination)
    }
    func receiveSnapshot(_ item:SnapshotInfo) {
        if let i = desk.snapshots.firstIndex(where:{ $0.id == item.id }) { desk.snapshots[i] = item }
        else { desk.snapshots.insert(item,at:0) }
        if desk.snapshots.count > 40,let i = desk.snapshots.lastIndex(where:{ $0.phase.complete }) { desk.snapshots.remove(at:i) }
        guard item.phase.complete else { return }
        if case .failed(let error) = item.phase { tell("备份已停止 · "+error,warning:true);return }
        if let saved = item.output {
            let info = SavedVersion(id:item.id,title:item.title,location:saved,date:Date(),count:item.total,bytes:item.totalBytes,from:item.origin)
            desk.versions.insert(info,at:0); desk.versions = Array(desk.versions.prefix(200))
            saveSetting("versions.v2",desk.versions)
        }
        if let source = item.source,let i = desk.plans.firstIndex(where:{ plan in
            guard source.standardizedFileURL.path == plan.folder.standardizedFileURL.path else { return false }
            if let id = plan.device { return id == item.destination }
            return item.output?.deletingLastPathComponent().deletingLastPathComponent().path == plan.destination?.path
        }) { desk.plans[i].lastSuccess = Date();saveSetting("plans.v2",desk.plans) }
        tell("\(item.title) 已备份 · 复用 \(item.reused) 份文件")
    }

    func recover(_ version:URL,title:String,to destination:URL?) {
        guard desk.recovery == nil else { tell("请等待当前恢复或校验任务结束");return }
        let task = SnapshotRecovery()
        let label = destination == nil ? "校验备份" : "恢复副本"
        desk.recovery = task;desk.restoring = label;updatePower()
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result = Result { try task.recover(version,to:destination,title:title) { n,count in
                DispatchQueue.main.async { self?.desk.restoring = label+" · \(n) / \(count)" }
            } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.desk.restoring = nil; self.desk.recovery = nil; self.updatePower()
                switch result {
                case .success(let output):
                    if let output { NSWorkspace.shared.activateFileViewerSelecting([output]); self.tell("已恢复至独立文件夹") }
                    else { self.tell("清单中所有文件的校验值均匹配") }
                case .failure(let error): self.tell(error.localizedDescription,warning:true)
                }
            }
        }
    }

    var availableWorkers: [String] {
        (desk.localWorker && !localID.isEmpty ? [localID] : []) + studioPeers.compactMap { peer in
            desk.permitted[peer.id]?.compute == true && desk.workers.contains(peer.id) ? peer.id:nil
        }
    }
    func addMedia(_ urls:[URL]) {
        var duplicate = Set(desk.staged)
        var ignored = 0
        for url in urls {
            guard url.isFileURL,desk.recipe.accepts(url.lastPathComponent),duplicate.insert(url).inserted,desk.staged.count < 500 else {
                ignored += 1;continue
            }
            desk.staged.append(url)
        }
        if ignored > 0 { tell("已跳过 \(ignored) 项重复、不兼容或超出 500 项限制的素材") }
    }
    func pickMedia() {
        let picker = NSOpenPanel()
        picker.title = "添加素材"; picker.prompt = "添加到列表"
        picker.canChooseFiles = true; picker.canChooseDirectories = false;picker.allowsMultipleSelection = true
        picker.allowedContentTypes = desk.recipe.category == "视频" ? (desk.recipe == .audio ? [.movie,.audio] : [.movie]) : [.image]
        picker.begin { [weak self] result in if result == .OK { self?.addMedia(picker.urls) } }
    }
    func dispatchMedia(files:[URL]? = nil,recipe:MediaRecipe? = nil) {
        let option = recipe ?? desk.recipe
        let inputs = (files ?? desk.staged).filter { option.accepts($0.lastPathComponent) }
        let workers = availableWorkers
        guard !inputs.isEmpty,!workers.isEmpty,let mesh else { tell("请先选择兼容的素材和处理设备");return }
        guard inputs.count + desk.activeJobs.count <= 500 else { tell("队列最多容纳 500 份素材",warning:true);return }
        let remote = workers.filter { $0 != localID }
        let ask = remote.filter { !access.permits(.mediaDelivery,from:$0) }
        if !ask.isEmpty {
            let alert = NSAlert()
            alert.messageText = "让所选设备分担这批任务？"
            alert.informativeText = "共 \(inputs.count) 份素材。麋鹿闪桥会将分配的原文件加密传至 \(remote.map(nameFor).joined(separator:"、"))。对方能读取分到的素材，请确认这些设备可信。"
            alert.showsSuppressionButton = !access.restricted
            alert.suppressionButton?.title = "记住这批设备，下次分发素材免确认"
            alert.addButton(withTitle:"开始处理");alert.addButton(withTitle:"取消")
            let generation = accessGeneration
            guard alert.runModal() == .alertFirstButtonReturn, generation == accessGeneration,
                  remote.allSatisfy({ desk.permitted[$0]?.compute == true }) else { return }
            if alert.suppressionButton?.state == .on {
                for id in ask { setRight(.mediaDelivery,enabled:true,for:id) }
            }
        }
        mesh.processMedia(inputs,recipe:option,workers:workers,destination:desk.output)
        if files == nil {let taken = Set(inputs);desk.staged.removeAll { taken.contains($0) } }
    }

    var chatTarget: String { desk.chatPeer.isEmpty ? localID : desk.chatPeer }
    func changeEngine(_ config:LanguageConfig) {
        desk.language = config
        saveSetting("language.v2",config); mesh?.localEngine(config)
        desk.engineIssue = nil; desk.loadingModels = false
    }
    func loadModels() {
        guard !desk.loadingModels else { return }
        let config = desk.language
        desk.loadingModels = true;desk.engineIssue = nil
        Task {
            do {
                let names = try await LocalLanguage.models(config)
                guard config == desk.language else { return }
                desk.modelNames = names
                if config.service != .apple && !names.contains(config.model) {
                    var current = config; current.model = names.first ?? ""; changeEngine(current)
                }
                desk.loadingModels = false
            } catch {
                guard config == desk.language else { return }
                desk.loadingModels = false;desk.modelNames = []
                desk.engineIssue = error.localizedDescription
            }
        }
    }
    func submitPrompt() {
        let input = desk.prompt.trimmingCharacters(in:.whitespacesAndNewlines)
        let target = chatTarget
        guard !input.isEmpty, input.utf8.count <= 24_576, !target.isEmpty else { tell("每轮请输入 1 字节至 24 KB 的文字"); return }
        guard target == localID || desk.engines[target] != nil else { tell("对方未连接或未授权使用 AI");return }
        let engine = target == localID ? desk.language.label : desk.engines[target]
        var history = [ChatTurn](), bytes = 0
        for old in desk.answers where old.peerID == target && old.engine == engine {
            guard let reply = old.output else { continue }
            bytes += reply.utf8.count + old.question.utf8.count
            if bytes > 32_768 || history.count == 6 { break }
            history.insert(ChatTurn(question:old.question,answer:reply),at:0)
        }
        mesh?.ask(input,history:history,worker:target)
        desk.prompt = ""
    }
}

extension AppState {
    func openManual() {
        guard let file = Bundle.main.url(forResource:"FlashBridgeGuide",withExtension:"html"),NSWorkspace.shared.open(file) else {
            tell("请打开安装包中的「快速开始.html」");return
        }
    }
}
