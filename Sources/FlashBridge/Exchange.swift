import SwiftUI
import AppKit
import BridgeCore

enum Format {
    static func bytes(_ n: Int64) -> String {
        if n == 0 { return "0 B" }
        let units = ["B","KB","MB","GB","TB","PB"]
        var value = Double(n), i = 0
        while value >= 1000 && i < units.count-1 { value /= 1000; i += 1 }
        return String(format: value >= 100 || i == 0 ? "%.0f %@" : "%.1f %@",value,units[i])
    }
    static func rate(_ n: Double) -> String { bytes(Int64(max(0,n))) + "/s" }
    static func link(_ n: Double) -> String {
        n > 125_000_000 ? String(format:"%.2f Gb/s", n * 8e-9) : String(format:"%.1f Mb/s", n * 8e-6)
    }
    static func compact(_ path: URL) -> String {
        (path.path as NSString).abbreviatingWithTildeInPath
    }
}

extension AppState {
    func pickFiles(for target: String? = nil) {
        guard let id = target ?? selected?.id else { section = .transfer; tell("请先与另一台 Mac 配对"); return }
        let picker = NSOpenPanel()
        picker.title = "发送到 \(displayName(id))"; picker.prompt = "发送"
        picker.canChooseDirectories = true; picker.canChooseFiles = true
        picker.allowsMultipleSelection = true
        picker.message = "文件夹会先压缩成 ZIP。已授权的收件设备会自动接收。"
        picker.begin { [weak self] result in
            if result == .OK { self?.sendFiles(picker.urls,to:id) }
        }
    }
    func sendFiles(_ items: [URL], to id: String) {
        sendGroup(items,to:[id])
    }
    func sendGroup(_ items:[URL],to targets:[String]) {
        let devices = Array(Set(targets))
        guard !devices.isEmpty,Set(devices).isSubset(of:Set(paired.map(\.id))) else { tell("请检查所选设备是否在线",warning:true); return }
        guard items.count * devices.count + activeTransfers.count + pendingArchives <= 30 else {
            tell("收件人和文件的组合最多 30 项，更多文件可放进同一文件夹"); return
        }
        section = .transfer
        for item in items where item.isFileURL {
            let attributes = try? item.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            if attributes?.isSymbolicLink == true { tell("请直接选择原文件",warning:true); continue }
            if attributes?.isDirectory == true {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlashBridge-\(UUID().uuidString)",isDirectory:true)
                guard !folder.resolvingSymlinksInPath().pathComponents.starts(with:item.resolvingSymlinksInPath().pathComponents) else {
                    tell("不能打包包含临时文件的上级目录，请选择具体的文件夹", warning:true); continue
                }
                let archive = folder.appendingPathComponent(item.lastPathComponent + ".zip")
                pendingArchives += 1; updatePower()
                DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                    let result = Result { () -> Void in
                        _ = try TextSafety.fileName(archive.lastPathComponent)
                        try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
                        let output = try ShellTool.run("/usr/bin/ditto", ["-c","-k","--sequesterRsrc","--keepParent",item.path,archive.path],timeout:3600)
                        guard output.status == 0 else { throw BridgeError("文件夹压缩失败，请检查读取权限和可用空间") }
                    }
                    DispatchQueue.main.async {
                        guard let self else { try? FileManager.default.removeItem(at:folder); return }
                        self.pendingArchives -= 1; self.updatePower()
                        if case .failure(let error) = result {
                            try? FileManager.default.removeItem(at:folder); self.tell(error.localizedDescription,warning:true); return
                        }
                        guard let mesh = self.mesh, devices.contains(where:{ id in self.paired.contains { $0.id == id } }) else {
                            try? FileManager.default.removeItem(at:folder); self.tell("打包完成前对方已断开",warning:true); return
                        }
                        // All targets open their own handle before unlinking our private ZIP.
                        mesh.sendFile(archive,toDevices:devices) { try? FileManager.default.removeItem(at:folder) }
                    }
                }
            } else { mesh?.sendFile(item,toDevices:devices) }
        }
    }

    func chooseInbox() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true; picker.canChooseFiles = false
        picker.canCreateDirectories = true; picker.allowsMultipleSelection = false
        picker.prompt = "设为收件箱"
        picker.begin { [weak self] response in
            if response == .OK, let root = picker.url {
                self?.receiveDirectory = root; self?.defaults.set(root,forKey:"inbox")
            }
        }
    }
    func openInbox() {
        do {
            try FileManager.default.createDirectory(at:receiveDirectory,withIntermediateDirectories:true)
            NSWorkspace.shared.open(receiveDirectory)
        } catch { tell("无法打开收件箱，请在偏好设置中更换路径",warning:true) }
    }
    func processTransfer(_ item: TransferInfo) {
        if let i = transfers.firstIndex(where: { $0.id == item.id }) { transfers[i] = item }
        else {
            transfers.insert(item,at:0)
            if item.incoming && item.status == .waiting && !item.test {
                if accessReady.contains(item.peerID) && access.permits(.receive,from:item.peerID) && paired.contains(where: { $0.id == item.peerID }) {
                    mesh?.accept(item.id,directory:receiveDirectory)
                } else {
                    tell("\(displayName(item.peerID)) 发来文件，请在传输中心确认")
                    if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
                }
            }
        }
        if item.status.finished {
            if let url = item.url, let temp = archives.removeValue(forKey:url) { try? FileManager.default.removeItem(at:temp) }
            if item.status == .complete {
                record(item.test ? "测速完成 · \(Format.link(item.bytesPerSecond))" : "文件已校验 · \(Format.bytes(item.size))")
                if item.incoming && !item.test { tell("文件已保存到收件箱") }
            } else if case .stopped(let problem) = item.status { record("传输停止 · " + problem,warning:true) }
            if transfers.count > 100, let index = transfers.lastIndex(where:{ $0.status.finished }) { transfers.remove(at:index) }
        }
        updatePower()
    }

    func addMessage(_ message: Note) {
        messages.insert(message,at:0)
        if messages.count > 40 { messages.removeLast() }
    }
    func sendDraft() {
        guard let peer = selected, !draft.isEmpty else { return }
        guard draft.utf8.count <= 32768 else { tell("超过 32 KB，请改发文件",warning:true); return }
        mesh?.sendText(draft,to:peer.id)
        addMessage(.init(peer:peer.id,text:draft,incoming:false))
        draft = ""
    }
    func paste() {
        let board = NSPasteboard.general
        if let files = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL], !files.isEmpty {
            guard let peer = selected else { tell("请先选择目标设备"); return }
            let alert = NSAlert()
            alert.messageText = "发送剪贴板里的 \(files.count) 项给 \(peer.name)？"
            alert.informativeText = files.prefix(6).map(\.lastPathComponent).joined(separator:"\n") + (files.count > 6 ? "\n…" : "")
            alert.addButton(withTitle:"发送")
            alert.addButton(withTitle:"取消")
            if alert.runModal() == .alertFirstButtonReturn { sendFiles(files,to:peer.id) }
            return
        }
        if board.string(forType:.string) == nil, let image = NSImage(pasteboard:board) {
            guard let peer = selected else { tell("请先选择目标设备"); return }
            let alert = NSAlert()
            alert.messageText = "把剪贴板图片发送给 \(peer.name)？"
            alert.informativeText = "这张图片将以 PNG 文件传输。"
            let preview = NSImageView(frame:.init(x:0,y:0,width:280,height:145))
            preview.imageScaling = .scaleProportionallyDown
            preview.image = image
            alert.accessoryView = preview
            alert.addButton(withTitle:"发送图片")
            alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            guard let tiff = image.tiffRepresentation, let raw = NSBitmapImageRep(data:tiff),
                  let png = raw.representation(using:.png,properties:[:]) else { tell("无法转换图片",warning:true); return }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlashBridge-\(UUID().uuidString)",isDirectory:true)
            let file = folder.appendingPathComponent("剪贴板图片-\(Int(Date().timeIntervalSince1970)).png")
            do {
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                try png.write(to:file,options:.withoutOverwriting)
                archives[file] = folder
                mesh?.sendFile(file,to:peer.id)
            } catch { try? FileManager.default.removeItem(at:folder); tell("无法创建图片文件",warning:true) }
            return
        }
        guard let value = board.string(forType:.string), !value.isEmpty else { tell("剪贴板没有可用的文字、图片或文件"); return }
        guard value.utf8.count <= 32768 else { tell("文本超过 32 KB，请改发文件",warning:true); return }
        draft = value
    }
    func copy(_ text: String, message: String = "已复制") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text,forType:.string); tell(message)
    }
    func copyReport() {
        let data = [
            "Milu FlashBridge · \(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.0")",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(model)",
            "Thunderbolt ports: \(ports.count)",
            "Bridge: \(machine.bridge?.name ?? "-"), active: \(machine.bridge?.active == true), IPv6 link: \(machine.bridge?.ready == true)",
            "Interface members: \(machine.bridge?.members.joined(separator:", ") ?? "-")",
            "Uplink: \(machine.upstream ?? "-"), DNS servers: \(machine.dns.count)",
            "Listening: \(address != nil), automatic discovery: \(autoDiscover), paired now: \(paired.count)",
            "Sharing: \(state.label), active clients: \(guests.count)",
            "Transfers: \(activeTransfers.count)"
        ]
        copy(data.joined(separator:"\n"),message:"已复制诊断摘要，不含设备名、地址或文件内容")
    }
}
