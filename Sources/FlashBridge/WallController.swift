import AppKit
import SwiftUI
import BridgeCore

@MainActor final class WallFeed: ObservableObject, Identifiable {
    let id: String
    let name: String
    let share: WallShare
    let link: WallLink?
    @Published var image: CGImage?
    let connected = ProcessInfo.processInfo.systemUptime
    init(link:WallLink,name:String) {
        id = link.peer; self.name = name; share = link.share;self.link = link
    }
    #if DEBUG
    init(name:String,picture:CGImage,control:Bool) {
        id = UUID().uuidString;self.name = name;image = picture;link = nil
        share = WallShare(display:.init(id:1,width:picture.width,height:picture.height,main:true),canControl:control)
    }
    #endif
}

/// Tickets, input leases and pending requests live only in memory. The viewer
/// uses an ordinary first responder in the selected image, never a global tap.
@MainActor final class WallController: ObservableObject {
    @Published var progressTab = false {
        didSet { if progressTab && !oldValue { focus(nil) } }
    }
    @Published var sharingTab = false
    @Published var displays = LocalSurface.detect()
    @Published var display: UInt32 = CGMainDisplayID()
    @Published var recipient = ""
    @Published var allowControl = false
    @Published private var grants = [String:WallShare]()
    @Published private var invitations = [String:WallShare]()
    private var requests = [String:UUID]()
    private var response:UUID?
    var offers:[String:WallShare] { grants.merging(invitations) { _,invitation in invitation } }
    var onDemand:Bool { response != nil }
    func remembered(_ id:String) -> Bool { grants[id] != nil && invitations[id] == nil }
    @Published var joining = Set<String>()
    @Published var feeds = [WallFeed]()
    @Published private(set) var publishing: String?
    @Published private(set) var sending = false
    @Published private(set) var controlled = false
    @Published private(set) var selected: String?
    @Published private(set) var controlling = false
    @Published private(set) var waiting: UUID?
    @Published var fullScreen = false
    @Published var error: String?
    weak var window: NSWindow?
    private weak var app: AppState?
    private var publisher: ScreenPublisher?
    private var out: WallLink?
    private var zoomed = false
    private var playback: QuartzPlayback?
    private var modifiers: UInt64 = 0
    private var localLease = WallLease()
    private var remoteLease = WallLease()
    private let quartz = QuartzInput()
    private var indicator: NSPanel?
    private var timer: Timer?
    private var lastTick = 0.0
    private var tokens = [(NotificationCenter,NSObjectProtocol)]()
    var active: Bool { publishing != nil || !feeds.isEmpty || !joining.isEmpty }
    var ownsInput: Bool { publishing != nil || controlling || waiting != nil }
    var focused: WallFeed? { feeds.first { $0.id == selected } }
    var targets: [NearbyMac] { app?.paired.filter(\.wallCapable) ?? [] }
    var available: [NearbyMac] {
        targets.filter { device in
            offers[device.id] != nil && !feeds.contains { $0.id == device.id } && publishing != device.id
        }
    }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func attach(to app: AppState) {
        self.app = app
        quartz.emergency = { [weak self] in self?.interruptSharing("已紧急停止屏幕共享") }
        quartz.route = { [weak self] _,_ in
            if self?.controlled == true { self?.interruptSharing("检测到本机鼠标点击，已收回屏幕控制") }
            return false
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification,NSWorkspace.screensDidSleepNotification,NSWorkspace.sessionDidResignActiveNotification] {
            observe(workspace,name)
        }
        observe(DistributedNotificationCenter.default(),Notification.Name("com.apple.screenIsLocked"))
        observe(NotificationCenter.default,NSApplication.didChangeScreenParametersNotification)
        observe(NotificationCenter.default,NSApplication.willResignActiveNotification)
    }
    private func observe(_ center:NotificationCenter,_ name:Notification.Name) {
        let token = center.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if name == NSApplication.willResignActiveNotification { self.releaseViewer(); return }
                if name == NSApplication.didChangeScreenParametersNotification {
                    self.reloadScreens()
                    if self.publishing != nil { self.stopSharing("显示器发生变化，已停止共享") }
                    self.releaseViewer()
                } else { self.stopAll() }
            }
        }
        tokens.append((center,token))
    }
    func reloadScreens() {
        #if DEBUG
        if CommandLine.arguments.contains("--ui-check") {
            displays = [LocalSurface(id:1,name:"主显示器",bounds:CGRect(x:0,y:0,width:1920,height:1080)),
                        LocalSurface(id:2,name:"外接显示器",bounds:CGRect(x:1920,y:0,width:2560,height:1440))]
            if !displays.contains(where:{ $0.id == display }) { display = 1 }
            return
        }
        #endif
        displays = LocalSurface.detect()
        if !displays.contains(where:{ $0.id == display }) { display = CGMainDisplayID() }
    }
    private func updateState() {
        app?.updatePower()
        if !active { timer?.invalidate();timer = nil;return }
        if timer != nil { return }
        lastTick = now
        let t = Timer(timeInterval:0.35,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth() }
        }
        timer = t; RunLoop.main.add(t,forMode:.common)
    }
    private func checkHealth() {
        defer { lastTick = now }
        if now-lastTick > 4 { stopAll();error = "桌面长时间无响应，已结束屏幕会话";return }
        if publishing != nil {
            if !CGPreflightScreenCaptureAccess() || (allowControl && (!QuartzInput.allowed(false) || !quartz.operational || quartz.secure)) {
                stopSharing("系统权限或安全输入发生变化，已停止共享")
            }
        }
        if controlling && (quartz.secure || !NSApp.isActive || window?.isKeyWindow != true) { releaseViewer() }
        for item in feeds where item.link != nil && item.image == nil && now-item.connected > 12 {
            leave(item.id);error = "等待画面超时，请让对方检查录屏权限并重新共享"
        }
    }
    func updateGrant(_ id:String,summary:AccessSummary) {
        let share = summary.paused ? nil:summary.screen
        if share != grants[id],requests[id] != nil { leave(id) }
        grants[id] = share
    }
    func cancelGranted(_ id:String) {
        grants[id] = nil
        if requests[id] != nil { leave(id) }
    }
    func refused(_ id:String,token:UUID,message:String) {
        guard requests[id] == token else { return }
        leave(id);error = message
    }
    func cancelServing(_ id:String,token:UUID) {
        if response == token,publishing == id { stopSharing() }
    }
    private func interruptSharing(_ reason:String) {
        if let id = publishing { app?.suspendDesktop(id) }
        stopSharing(reason)
    }
    /// Re-evaluate the selected surface immediately before issuing the ticket.
    /// Missing TCC privileges must never launch a prompt on the receiver.
    func serve(_ id:String,share:WallShare,token:UUID) -> String? {
        guard let app,let mesh = app.mesh,targets.contains(where:{ $0.id == id }),
              publishing == nil,feeds.isEmpty,joining.isEmpty,!fullScreen,!app.roamer.running else {
            return "该 Mac 正在共享、监看或使用键鼠漫游"
        }
        reloadScreens()
        guard app.desktopIssue == nil,CGPreflightScreenCaptureAccess(),
              displays.contains(where:{ $0.descriptor == share.display }) else { return "显示器、锁屏状态或录屏权限已变化" }
        if share.canControl {
            guard !quartz.secure,QuartzInput.allowed(false) else { return "该 Mac 正在安全输入或缺少辅助功能权限" }
            do { try quartz.arm(controller:false) } catch { quartz.stop();return error.localizedDescription }
        }
        error = nil;progressTab = false;sharingTab = true;display = share.display.id;allowControl = share.canControl
        recipient = id;publishing = id;response = token
        mesh.shareDisplay(share,with:id,request:token)
        showIndicator();updateState()
        DispatchQueue.main.asyncAfter(deadline:.now()+12) { [weak self] in
            guard let self,self.response == token,!self.sending else { return }
            self.stopSharing()
        }
        return nil
    }

    func share() {
        guard let app, let mesh = app.mesh, publishing == nil,!fullScreen else { return }
        guard !app.access.restricted,app.desktopIssue == nil else { error = "请恢复授权并解锁本机后再共享";return }
        reloadScreens()
        guard let target = targets.first(where:{ $0.id == recipient }),
              let screen = displays.first(where:{ $0.id == display }) else { error = "请选择接收设备和屏幕";return }
        guard feeds.isEmpty,joining.isEmpty else { error = "请先结束本机正在观看的画面，避免转发其他设备内容";return }
        guard !app.roamer.running else { error = "请先停止键鼠漫游，避免远端在共享会话中操作本机";return }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            error = "请在系统设置中允许屏幕录制，按系统提示重开后再点开始共享";return
        }
        if allowControl {
            guard !quartz.secure else { error = "请先离开安全输入框";return }
            guard QuartzInput.allowed(false) else {
                QuartzInput.requestPermission(sender:false)
                error = "允许控制需开启辅助功能，按系统提示重开后再试";return
            }
            do { try quartz.arm(controller:false) }
            catch { quartz.stop();self.error = error.localizedDescription;return }
        }
        error = nil;publishing = target.id
        mesh.shareDisplay(.init(display:screen.descriptor,canControl:allowControl),with:target.id)
        showIndicator();updateState()
    }

    func stopSharing(_ reason: String? = nil) {
        guard publishing != nil else { return }
        releaseHost()
        if let response,let publishing,let reason {
            app?.mesh?.sendAccess(.refused(.screen,response,TextSafety.label(reason,limit:128)),to:publishing)
        }
        publishing = nil;response = nil;sending = false;zoomed = false;allowControl = false
        out?.close();out = nil
        publisher?.stop();publisher = nil
        quartz.stop();indicator?.orderOut(nil);indicator = nil
        app?.mesh?.stopSharingDisplay()
        updateState()
        if let reason { error = reason;app?.tell(reason) }
    }
    func join(_ id: String) {
        progressTab = false
        guard publishing == nil,available.contains(where:{ $0.id == id }),!joining.contains(id),
              let mesh = app?.mesh else { return }
        error = nil;joining.insert(id);updateState()
        if invitations[id] != nil { mesh.viewDisplay(id);return }
        guard let revision = app?.remoteAccess[id]?.revision,grants[id] != nil else { leave(id);return }
        let token = UUID()
        requests[id] = token
        mesh.sendAccess(.request(.screen,revision,token),to:id)
        DispatchQueue.main.asyncAfter(deadline:.now()+12) { [weak self] in
            if let self,self.joining.contains(id),self.requests[id] == token {
                self.leave(id);self.error = "该设备未能及时接入，请检查桌面状态后重试"
            }
        }
    }
    func joinAll() { for peer in available { join(peer.id) } }

    func leave(_ id:String) {
        if selected == id { focus(nil) }
        joining.remove(id)
        if let key = requests.removeValue(forKey:id) { app?.mesh?.sendAccess(.cancel(.screen,key),to:id) }
        feeds.first { $0.id == id }?.link?.close()
        feeds.removeAll { $0.id == id }
        app?.mesh?.stopViewingDisplay(id)
        if feeds.isEmpty && fullScreen && !progressTab { toggleFullScreen() }
        updateState()
    }
    func endViewing() {
        for id in Set(feeds.map(\.id)).union(joining) { leave(id) }
    }
    func stopAll() { stopSharing();endViewing() }
    func close() {
        stopAll()
        for (center,token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }
    func offline(_ id:String) {
        if publishing == id { stopSharing("查看设备已断开") }
        if recipient == id { recipient = "" }
        invitations[id] = nil;grants[id] = nil;requests[id] = nil
        if joining.contains(id) || feeds.contains(where:{ $0.id == id }) { leave(id) }
    }
    func toggleFullScreen() {
        guard let window else { return }
        if fullScreen {
            fullScreen = false
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        } else if !feeds.isEmpty || (progressTab && app?.desk.parallel != nil) {
            fullScreen = true
            if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }
    func escape() {
        if selected != nil { focus(nil) }
        else if fullScreen { toggleFullScreen() }
    }
    func focus(_ id:String?) {
        if selected != id {
            releaseViewer()
            focused?.link?.send(.focus(false))
            selected = id
            focused?.link?.send(.focus(true))
        }
        error = nil
        if focused?.share.canControl == true { beginViewer() }
    }
    func beginViewer() {
        guard let feed = focused,feed.image != nil,feed.share.canControl,let link = feed.link,
              waiting == nil,!controlling,link.live else { return }
        guard app?.roamer.running != true else { error = "请先停止键鼠漫游，再控制此屏幕";return }
        guard !quartz.secure,NSApp.isActive else { error = "离开安全输入状态后再控制此屏幕";return }
        let key = UUID()
        if link.send(.request(key)) {
            waiting = key
            DispatchQueue.main.asyncAfter(deadline:.now()+3) { [weak self] in
                if self?.waiting == key { self?.releaseViewer(); self?.error = "对方未确认控制，请重试" }
            }
        }
    }
    func releaseViewer() {
        if let key = remoteLease.active ?? waiting { focused?.link?.send(.finish(key)) }
        if controlling || waiting != nil {
            remoteLease.finish();controlling = false;waiting = nil
        }
    }
    func input(_ command:(UUID)->WallCommand) {
        guard controlling,let key = remoteLease.active,let link = focused?.link else { return }
        guard NSApp.isActive,window?.isKeyWindow == true,!quartz.secure,link.live,
              now-lastTick < 4,link.send(command(key)) else { releaseViewer();return }
    }
    private func releaseHost() {
        if let key = localLease.active { out?.send(.finish(key)) }
        localLease.finish();playback?.release();playback = nil;modifiers = 0
        if controlled { controlled = false;showIndicator() }
    }
    private func hostCommand(_ command:WallCommand,link:WallLink) {
        switch command {
        case .focus(let value):
            zoomed = value;publisher?.focus(value)
            if !value { releaseHost() }
        case .request(let key):
            guard allowControl,link.share.canControl,quartz.operational,!quartz.secure,
                  QuartzInput.allowed(false),now-lastTick < 4,
                  let screen = displays.first(where:{ $0.descriptor == link.share.display }),
                  localLease.begin(key,focused:zoomed,authorized:allowControl) else {
                link.send(.finish(key));return
            }
            playback = QuartzPlayback(side:.right,ratio:0.5,bounds:screen.bounds)
            controlled = true;showIndicator()
            if !link.send(.accepted(key)) { stopSharing("控制连接已关闭") }
        case .finish(let key):
            if key == localLease.active { releaseHost() }
        case .pointer,.input:
            guard controlled,allowControl,localLease.accepts(command),let playback else { return }
            guard !quartz.secure,quartz.operational,now-lastTick < 4 else { stopSharing("输入环境已变化");return }
            switch command {
            case .pointer(_,let point):playback.place(point,flags:modifiers)
            case .input(_,let event):modifiers = event.flags;_ = playback.input(event)
            default:break
            }
        default:break
        }
    }

    func event(_ event: WallEvent) {
        switch event {
        case .offer(let id,let info,let token):
            if let token {
                guard requests[id] == token,joining.contains(id),grants[id] == info,info != nil else {
                    app?.mesh?.sendAccess(.cancel(.screen,token),to:id)
                    if requests[id] == token { leave(id);error = "目标显示器或权限有变化，请重新接入" }
                    return
                }
                app?.mesh?.viewDisplay(id,request:token);return
            }
            invitations[id] = info
            if info == nil { if joining.contains(id) { leave(id) } }
            else if let app { app.tell("\(app.displayName(id)) 邀请你在「任务大屏」查看屏幕") }
        case .connected(let link):
            guard link.live else { link.close();if link.viewer { leave(link.peer) } else if publishing == link.peer { stopSharing() };return }
            if link.viewer {
                guard joining.remove(link.peer) != nil, offers[link.peer] == link.share,publishing == nil else { link.close();updateState();return }
                feeds.append(WallFeed(link:link,name:app?.displayName(link.peer) ?? "Mac"))
                feeds.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } else {
                guard publishing == link.peer, out == nil, link.share.canControl == allowControl,link.share.display.id == display else {
                    link.close();return
                }
                out = link;sending = true
                let capture = ScreenPublisher(link:link) { [weak self] text in
                    guard self?.out?.id == link.id else { return }
                    self?.stopSharing(text)
                }
                publisher = capture;showIndicator()
                Task { await capture.start() }
            }
            updateState()
        case .picture(let id,let serial):
            guard let feed = feeds.first(where:{ $0.id == id && $0.link?.id == serial }),
                  let picture = feed.link?.takeImage() else { return }
            feed.image = picture
        case .command(let id,let serial,let value):
            if let out,out.id == serial,out.peer == id,out.live { hostCommand(value,link:out);return }
            guard let feed = focused,feed.id == id,feed.link?.id == serial,feed.link?.live == true else {return}
            switch value {
            case .accepted(let token):
                guard token == waiting,NSApp.isActive,window?.isKeyWindow == true,!quartz.secure,
                      app?.roamer.running != true,remoteLease.begin(token,focused:true,authorized:feed.share.canControl) else {
                    feed.link?.send(.finish(token));if token == waiting { waiting = nil };return
                }
                waiting = nil;controlling = true
            case .finish(let token):
                if token == waiting || token == remoteLease.active { releaseViewer() }
            default:break
            }
        case .closed(let id,let key):
            if out?.id == key { stopSharing("对方已停止查看，本次共享已结束") }
            if feeds.contains(where:{ $0.id == id && $0.link?.id == key }) { leave(id) }
        case .error(let id,let message):
            if joining.contains(id) { leave(id) }
            if publishing == id { stopSharing(message) }
            error = message;updateState()
        }
    }

    private func showIndicator() {
        guard let publishing,let app else { return }
        indicator?.orderOut(nil)
        let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display }
        guard let bounds = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let rect = NSRect(x:bounds.midX-209,y:bounds.maxY-51,width:418,height:42)
        let panel = NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.level = .statusBar;panel.backgroundColor = .clear;panel.isOpaque = false
        panel.isReleasedWhenClosed = false;panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary]
        let name = app.displayName(publishing)
        let title = controlled ? "\(name) 正在控制本机" : sending ? "\(name) 正在查看本机屏幕" : "正在等待 \(name) 查看屏幕"
        let content = HStack(spacing:10) {
            Image(systemName:"rectangle.inset.filled.and.person.filled").foregroundStyle(Color.orange)
            Text(title).lineLimit(1)
            Spacer(minLength:4)
            Button("停止并暂停") { [weak self] in self?.interruptSharing("已停止共享并暂停该设备的桌面权限") }
                .buttonStyle(.borderedProminent).tint(.red)
        }.font(.system(size:13,weight:.medium)).foregroundStyle(Color.white)
            .padding(.horizontal,14).frame(width:418,height:42).background(Color.black.opacity(0.90),in:Capsule())
        panel.contentView = NSHostingView(rootView:content)
        panel.orderFrontRegardless();indicator = panel
    }
}
