import SwiftUI
import AppKit
import Combine
import BridgeCore

@MainActor
final class Desktop: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let state = AppState()
    private var window: NSWindow!
    private var item: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()
    private var dateOfExit: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let content = NSHostingView(rootView:RootView().environmentObject(state))
        content.sizingOptions = [.minSize]
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1080,height:754),
                              styleMask:[.titled,.closable,.resizable,.miniaturizable,.fullSizeContentView],
                              backing:.buffered,defer:false)
        self.window = window
        state.wall.window = window
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.title = "麋鹿闪桥"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width:965,height:636)
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        #if DEBUG
        if let index = CommandLine.arguments.firstIndex(of:"--ui-check"), index + 1 < CommandLine.arguments.count {
            review(URL(fileURLWithPath:CommandLine.arguments[index+1]))
            return
        }
        #endif
        window.setFrameAutosaveName("FlashBridge.Main")
        NSApp.mainMenu = buildMenu()
        state.$menuVisible.removeDuplicates().sink { [weak self] visible in self?.statusItem(visible) }.store(in:&cancellables)
        state.$theme.removeDuplicates().sink { theme in
            NSApp.appearance = theme == "light" ? NSAppearance(named:.aqua) : theme == "dark" ? NSAppearance(named:.darkAqua) : nil
        }.store(in:&cancellables)
        show()
        state.start()
    }

    func windowDidExitFullScreen(_ notification:Notification) { state.wall.fullScreen = false }
    func windowDidFailToEnterFullScreen(_ window:NSWindow) { state.wall.fullScreen = false }
    func windowDidResignKey(_ notification:Notification) { state.wall.releaseViewer() }
    func windowWillClose(_ notification:Notification) { state.wall.endViewing() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if state.sending || !state.activeTransfers.isEmpty || !state.desk.web.isEmpty || state.state != .off {
            let alert = NSAlert()
            alert.messageText = "退出麋鹿闪桥？"
            alert.informativeText = "未完成的任务、暂停的传输和开发预览会停止，共享网络也会关闭。只关闭窗口可保持这些任务继续运行。"
            alert.addButton(withTitle:"退出并停止")
            alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        state.shutdown()
        if state.router != nil {
            dateOfExit = Date()
            waitForCleanup()
            return .terminateLater
        }
        return .terminateNow
    }

    private func waitForCleanup() {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [weak self] in
            if self?.state.router == nil || (self?.dateOfExit?.timeIntervalSinceNow ?? 0) < -8 {
                NSApp.reply(toApplicationShouldTerminate:true)
            } else { self?.waitForCleanup() }
        }
    }
    @objc func show() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    @objc private func openAbout() { show(); state.panel = .help }
    @objc private func openSettings() { show(); state.section = .settings }
    @objc private func stopDisplay() { state.wall.stopSharing() }
    @objc private func stopPointer() { state.roamer.stop("键鼠漫游已停止") }
    @objc private func openManual() { state.openManual() }
    @objc private func openGuide() { show(); state.panel = .guide }
    @objc private func gotoPage(_ button:NSMenuItem) {
        guard SectionID.allCases.indices.contains(button.tag) else { return }
        show(); state.section = SectionID.allCases[button.tag]
    }
    @objc private func refresh() { state.rescan() }
    @objc private func sendFile() { show(); state.pickFiles() }
    @objc private func inbox() { state.openInbox() }
    @objc private func toggleNetworking() {
        show(); state.section = .internet
        if state.state != .off { state.disconnectManually() }
        else if !state.availableHosts.isEmpty { state.connectInternet() }
        else if state.canStart { state.startHost() }
    }

    private func statusItem(_ visible:Bool) {
        if !visible {
            if let item { NSStatusBar.system.removeStatusItem(item); self.item = nil }
            return
        }
        guard item == nil else { return }
        let status = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        status.button?.image = MiluMark.menuIcon()
        status.button?.toolTip = "麋鹿闪桥"
        let menu = NSMenu(title:"麋鹿闪桥")
        menu.delegate = self; status.menu = menu; item = status
    }

    func menuNeedsUpdate(_ menu:NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle:state.status,action:nil,keyEquivalent:"")
        menu.addItem(withTitle:state.state == .off ? "网络共享未开启" : state.state.label,action:nil,keyEquivalent:"")
        menu.addItem(.separator())
        add(menu,"打开麋鹿闪桥",#selector(show))
        add(menu,state.state != .off ? "停止网络共享" : state.availableHosts.isEmpty ? "共享本机网络…" : "一键上网…",#selector(toggleNetworking))
        add(menu,"发送文件…",#selector(sendFile))
        add(menu,"打开收件箱",#selector(inbox))
        menu.addItem(.separator())
        let activity = state.desk.activeJobs.count + state.desk.activeCopies.count + state.desk.serving.count + (state.desk.parallelBusy ? 1 : 0)
        if activity > 0 { menu.addItem(withTitle:"\(activity) 项协作任务进行中",action:nil,keyEquivalent:"") }
        if state.roamer.running { add(menu,"立即停止键鼠漫游",#selector(stopPointer)) }
        if state.wall.publishing != nil { add(menu,"停止共享屏幕",#selector(stopDisplay)) }
        for page in [SectionID.roam,.compute,.wall,.control,.access,.backup,.studio,.ai,.developer] {
            guard let index = SectionID.allCases.firstIndex(of:page) else { continue }
            let item = add(menu,page.rawValue,#selector(gotoPage(_:)))
            item.tag = index
            item.image = NSImage(systemSymbolName:page.symbol,accessibilityDescription:nil)
        }
        menu.addItem(.separator())
        add(menu,"偏好设置…",#selector(openSettings))
        menu.addItem(withTitle:"退出麋鹿闪桥",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
    }

    @discardableResult
    private func add(_ menu:NSMenu,_ title:String,_ selector:Selector,_ key:String = "") -> NSMenuItem {
        let entry = menu.addItem(withTitle:title,action:selector,keyEquivalent:key)
        entry.target = self; return entry
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func group(_ title:String) -> NSMenu {
            let menu = NSMenu(title:title)
            let entry = NSMenuItem(title:title,action:nil,keyEquivalent:"")
            main.addItem(entry); entry.submenu = menu; return menu
        }
        let app = group("麋鹿闪桥")
        add(app,"关于麋鹿闪桥",#selector(openAbout))
        app.addItem(.separator())
        add(app,"偏好设置…",#selector(openSettings),",")
        app.addItem(.separator())
        app.addItem(withTitle:"隐藏麋鹿闪桥",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"退出麋鹿闪桥",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file = group("文件")
        add(file,"发送文件…",#selector(sendFile),"o")
        add(file,"打开收件箱",#selector(inbox),"i")
        file.addItem(.separator())
        file.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit = group("编辑")
        for (name,selector,key) in [("撤销","undo:","z"),("重做","redo:","Z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:name,action:NSSelectorFromString(selector),keyEquivalent:key)
        }
        let view = group("显示")
        for (index, page) in SectionID.allCases.enumerated() {
            add(view,page.rawValue,#selector(gotoPage(_:)),index < 9 ? String(index+1) : "").tag = index
        }
        view.addItem(.separator()); add(view,"重新扫描",#selector(refresh),"r")
        let windows = group("窗口")
        add(windows,"显示麋鹿闪桥",#selector(show))
        windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        windows.addItem(withTitle:"缩放",action:#selector(NSWindow.performZoom(_:)),keyEquivalent:"")
        NSApp.windowsMenu = windows
        let help = group("帮助")
        add(help,"使用指南",#selector(openGuide),"?")
        add(help,"完整使用说明",#selector(openManual))
        return main
    }

    #if DEBUG
    private var previews = [MeshNode]()
    private func connectPreviewPeers() {
        let keys = (0..<3).map { _ in try! Identity() }
        let names = ["我的 Mac", "MacBook Pro", "Mac mini"]
        state.trusted = [keys[1].deviceID:names[1],keys[2].deviceID:names[2]]
        for i in keys.indices {
            let peer = MeshNode(identity:keys[i],name:names[i],model:i == 1 ? "MacBookPro18,1" : "Mac14,3",
                                trusted:Set(keys.map(\.deviceID))) { [weak self] event in
                if i == 0 { DispatchQueue.main.async { self?.state.handle(event) } }
            }
            previews.append(peer)
        }
        state.mesh = previews[0];state.localID = keys[0].deviceID
        state.access = AccessBook(owner:state.localID)
        var policy = DeviceAccess()
        policy.rights = DeviceRight.workstation
        state.access.save(policy,for:keys[1].deviceID)
        state.locked = true
        for i in 1...2 {
            let display = RoamDisplay(id:UInt32(i),width:i == 1 ? 1728:1920,height:i == 1 ? 1117:1080,main:true)
            state.roamer.event(.offered(keys[i].deviceID,[display]))
        }
        state.updateReport(state.localID,state.reportSampler.sample())
        var rights = PeerAccess()
        rights.monitor = true;rights.manage = true;rights.compute = true;rights.ai = true;rights.backup = true
        for peer in previews.suffix(2) {
            peer.configureAccess([keys[0].deviceID:rights],backupRoot:FileManager.default.temporaryDirectory)
            peer.publishReport(state.reportSampler.sample())
        }
        previews[1].advertiseInternet(true)
        try! previews[0].previewConnection(to:previews[1])
        try! previews[0].previewConnection(to:previews[2])
    }
    // No stored identity, external networking or configuration changes in UI review.
    private func review(_ folder: URL) {
        NSApp.appearance = NSAppearance(named:.aqua)
        state.wall.attach(to:state)
        print("图形登录会话检查",state.desktopIssue == nil)
        state.loadingHardware = false
        state.machine = Hardware.snapshot(); state.ports = (try? Hardware.ports()) ?? []
        state.machineName = "我的 Mac"
        state.roamer.screens = [LocalSurface(id:CGMainDisplayID(),name:"主显示器",bounds:CGRect(x:0,y:0,width:1920,height:1080))]
        state.localID = "preview"
        _ = state.reportSampler.sample();state.updateReport(state.localID,state.reportSampler.sample())
        state.trusted = [:]; state.theme = "light"
        window.setContentSize(NSSize(width:1080,height:754))
        window.orderBack(nil)
        do { try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true) }
        catch { print(error); exit(3) }
        var cases = SectionID.allCases.map { ($0,false,false) } + [(.overview,true,false),(.overview,false,true),(.access,false,true),(.access,true,false),(.internet,false,true),(.transfer,false,true),(.ports,false,true),(.roam,false,true),(.wall,false,true),(.compute,false,true),(.compute,true,false),(.control,false,true),(.studio,false,true),(.backup,false,true),(.ai,false,true),(.developer,false,true),(.control,true,false),(.studio,true,false),(.ai,true,false),(.roam,true,false),(.wall,true,false)]
        var wallModes = ["share","grid","full","focus","workers","batch","text","progress","completed","comparison"]
        func next() {
            if cases.isEmpty,wallModes.isEmpty { exit(0) }
            let mode = cases.isEmpty ? wallModes.removeFirst() : ""
            if !mode.isEmpty {
                window.setContentSize(.init(width:1280,height:840))
                let choosing = ["workers","batch","text"].contains(mode)
                let compute = choosing || ["progress","completed","comparison"].contains(mode)
                if compute { state.wall.focus(nil) }
                if mode == "batch" { state.desk.draft.choose(.media(.preview)) }
                if mode == "text" { state.desk.draft.choose(.summary) }
                cases.append((choosing ? .compute:.wall,false,false))
                state.wall.sharingTab = mode == "share"
                if mode == "share" {
                    state.wall.recipient = state.wall.targets.first?.id ?? ""
                    state.wall.reloadScreens()
                }
                state.wall.feeds = mode == "share" || compute ? [] : WallExamples.feeds()
                state.wall.fullScreen = mode == "full" || mode == "focus" || mode == "progress"
                if mode == "progress" { state.desk.draft.choose(.pdf);state.submitParallel(trial:true) }
                if mode == "comparison",let trial = state.desk.parallel { state.submitParallel(trial:true,compare:trial) }
                if mode == "focus" { state.wall.focus(state.wall.feeds[1].id) }
            }
            let (page,dark,narrow) = cases.removeFirst()
            if narrow && previews.isEmpty {
                window.setContentSize(.init(width:965,height:645))
                connectPreviewPeers()
            }
            if page == .wall && (narrow || dark) { state.wall.feeds = WallExamples.feeds() }
            NSApp.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            state.theme = dark ? "dark" : "light"
            state.section = page
            let deadline = Date().addingTimeInterval(40)
            func capture() {
                if ["completed","comparison"].contains(mode) && (state.desk.parallelBusy || state.desk.draft.submitting) {
                    guard Date() < deadline else { exit(6) }
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { capture() }
                    return
                }
                guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { exit(4) }
                view.cacheDisplay(in:view.bounds,to:rep)
                guard let png = rep.representation(using:.png,properties:[:]) else { exit(5) }
                try! png.write(to:folder.appendingPathComponent(page.rawValue + (!mode.isEmpty ? "-"+mode : dark ? "-dark" : narrow ? "-compact" : "") + ".png"))
                if page == .wall && mode.isEmpty { state.wall.feeds = [] }
                next()
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+(mode == "progress" ? 0.78:0.38)) { capture() }
        }
        next()
    }
    #endif
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let desktop = Desktop()
    application.setActivationPolicy(.regular)
    application.delegate = desktop
    withExtendedLifetime(desktop) { application.run() }
}
