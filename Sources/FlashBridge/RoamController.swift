import AppKit
import SwiftUI
import BridgeCore

struct LocalSurface:Identifiable {
    let id:CGDirectDisplayID
    let name:String
    let bounds:CGRect
    var descriptor:RoamDisplay { .init(id:id,width:Int(bounds.width),height:Int(bounds.height),main:id == CGMainDisplayID()) }
    var caption:String { name+" · \(Int(bounds.width)) × \(Int(bounds.height))" }
    static func detect() -> [LocalSurface] {
        NSScreen.screens.compactMap { screen in
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = n.uint32Value
            return LocalSurface(id:id,name:screen.localizedName,bounds:CGDisplayBounds(id))
        }
    }
}

@MainActor
final class RoamController:ObservableObject {
    @Published var screens = LocalSurface.detect()
    @Published var layout = [String:RoamAssignment]()
    @Published private var grants = [String:[RoamDisplay]]()
    @Published private var invitations = [String:[RoamDisplay]]()
    private var requests = [String:UUID]()
    private var response:UUID?
    private var savedRole:(Bool,String)?
    var onDemand:Bool { response != nil }
    var offers:[String:[RoamDisplay]] { grants.merging(invitations) { _,invitation in invitation } }
    @Published var source:UInt32 = CGMainDisplayID()
    @Published var speed:Double = 1
    @Published var excludeCorners = true
    @Published var receiver = false
    @Published var chosenController = ""
    @Published private(set) var running = false
    @Published private(set) var controlling:String?
    @Published private(set) var controlledBy:String?
    @Published private(set) var linked = [String:RoamLink]()
    @Published private(set) var permitted = false
    @Published private(set) var error:String?
    private var waiting:(peer:String,key:UUID,stamp:Double,ratio:Double)?
    private var active:UUID?
    private let quartz = QuartzInput()
    private var playback:QuartzPlayback?
    private var motion = PointerScale()
    private var panel:NSPanel?
    private var timer:Timer?
    private var observers = [(NotificationCenter,NSObjectProtocol)]()
    private var lastReturn = 0.0
    private var lastTick = 0.0
    private weak var app:AppState?
    var origin:LocalSurface? { screens.first { $0.id == source } }
    var ready:[String] { layout.keys.filter { id in offers[id]?.contains(where:{ $0.id == layout[id]?.display }) == true } }
    private var now:Double { ProcessInfo.processInfo.systemUptime }

    func attach(to app:AppState) {
        guard self.app == nil else { return }
        self.app = app
        layout = app.readSetting("directions.v3",fallback:layout).filter { app.trusted[$0.key] != nil }
        let pref = UInt32(clamping:app.defaults.integer(forKey:"pointerScreen.v3"))
        if screens.contains(where:{ $0.id == pref }) { source = pref }
        if app.defaults.object(forKey:"pointerSpeed.v3") != nil {
            speed = min(2.5,max(0.5,app.defaults.double(forKey:"pointerSpeed.v3")))
        }
        excludeCorners = !app.defaults.bool(forKey:"useCorners.v3")
        quartz.emergency = { [weak self] in self?.interrupt("已紧急停止，键鼠已回到本机") }
        quartz.route = { [weak self] type,event in self?.route(type,event) ?? false }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification,NSWorkspace.screensDidSleepNotification,NSWorkspace.sessionDidResignActiveNotification] {
            observe(workspace,name)
        }
        observe(DistributedNotificationCenter.default(),Notification.Name("com.apple.screenIsLocked"))
        observe(NotificationCenter.default,NSApplication.didChangeScreenParametersNotification)
    }
    private func observe(_ center:NotificationCenter,_ name:Notification.Name) {
        let token = center.addObserver(forName:name,object:nil,queue:.main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.running { self.stop("锁屏、睡眠或显示器变化，键鼠漫游已停止") }
                if note.name == NSApplication.didChangeScreenParametersNotification { self.refreshScreens() }
            }
        }
        observers.append((center,token))
    }
    func refreshScreens() {
        screens = LocalSurface.detect()
        if origin == nil { source = CGMainDisplayID() }
    }
    func refreshPermission() { permitted = QuartzInput.allowed(!receiver) }
    func requestPermission() { QuartzInput.requestPermission(sender:!receiver);refreshPermission() }
    func save() {
        guard let app else { return }
        app.saveSetting("directions.v3",layout)
        app.defaults.set(Int(source),forKey:"pointerScreen.v3")
        app.defaults.set(speed,forKey:"pointerSpeed.v3")
        app.defaults.set(!excludeCorners,forKey:"useCorners.v3")
    }
    func position(_ peer:String,side:ScreenSide?,slot:UInt32? = nil) {
        guard !running else { return }
        if let side,let displays = offers[peer],!displays.isEmpty {
            let selected = slot ?? layout[peer]?.display ?? displays.first(where:\.main)?.id ?? displays[0].id
            if let other = layout.first(where:{ $0.value.side == side && $0.key != peer }) {
                if let old = layout[peer]?.side { layout[other.key]?.side = old }
                else { layout[other.key] = nil }
            }
            layout[peer] = RoamAssignment(side,display:displays.contains { $0.id == selected } ? selected:displays[0].id)
        } else { layout[peer] = nil }
        if let app {
            var ignored = Set(app.defaults.stringArray(forKey:"skipRoaming.v1") ?? [])
            if side == nil { ignored.insert(peer) } else { ignored.remove(peer) }
            app.defaults.set(Array(ignored),forKey:"skipRoaming.v1")
        }
        save()
    }
    func remove(_ peer:String) {
        offline(peer)
        layout[peer] = nil;save()
        if let app { app.defaults.set((app.defaults.stringArray(forKey:"skipRoaming.v1") ?? []).filter { $0 != peer },forKey:"skipRoaming.v1") }
    }
    func offline(_ peer:String) {
        invitations[peer] = nil;grants[peer] = nil;requests[peer] = nil
        if receiver && peer == chosenController {
            if running { stop("主控设备已断开") }
            chosenController = ""
        }
        closePeer(peer)
    }
    private func closePeer(_ id:String) {
        let link = linked.removeValue(forKey:id)
        if id == controlling || waiting?.peer == id || controlledBy == id { releaseFocus() }
        link?.close()
        if running && !receiver && linked.isEmpty && ready.isEmpty { stop("键鼠连接已断开") }
    }

    func updateGrant(_ id:String,summary:AccessSummary) {
        let screens = summary.paused || summary.displays.isEmpty ? nil:summary.displays
        if screens != grants[id],requests[id] != nil { cancelGranted(id) }
        grants[id] = screens
        if screens != nil { suggestPlacement(id) }
    }
    func cancelGranted(_ id:String) {
        grants[id] = nil
        guard let token = requests.removeValue(forKey:id) else { return }
        app?.mesh?.sendAccess(.cancel(.roaming,token),to:id)
        closePeer(id)
        if running && !receiver && linked.isEmpty && requests.isEmpty { stop() }
    }
    func refused(_ id:String,token:UUID,message:String) {
        guard requests[id] == token else { return }
        cancelGranted(id);error = message
        if let summary = app?.remoteAccess[id] { updateGrant(id,summary:summary) }
    }
    func cancelServing(_ id:String,token:UUID) {
        if response == token,chosenController == id { stop() }
    }
    func serve(_ id:String,token:UUID) -> String? {
        guard !running,let app,app.desktopIssue == nil,!app.wall.ownsInput else { return "键鼠正在使用或桌面不可用" }
        savedRole = (receiver,chosenController)
        receiver = true;chosenController = id;response = token
        start()
        guard running else {
            restoreRole()
            return error ?? "无法开启键鼠漫游"
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+12) { [weak self] in
            guard let self,self.response == token,self.linked[id] == nil else { return }
            self.stop()
        }
        return nil
    }
    private func restoreRole() {
        if let previous = savedRole {
            receiver = previous.0;chosenController = previous.1
            savedRole = nil;refreshPermission()
        }
        response = nil
    }
    private func interrupt(_ message:String) {
        if receiver { app?.suspendDesktop(chosenController) }
        stop(message)
    }
    private func suggestPlacement(_ id:String) {
        guard !running,layout[id] == nil,app?.defaults.stringArray(forKey:"skipRoaming.v1")?.contains(id) != true else { return }
        let used = Set(layout.values.map(\.side))
        if let side = [ScreenSide.right,.left,.top,.bottom].first(where:{ !used.contains($0) }) { position(id,side:side) }
    }

    func start() {
        guard !running,let app,let mesh = app.mesh else { return }
        guard !receiver || (!app.access.restricted && app.desktopIssue == nil) else { error = "请先恢复本机授权并解锁桌面";return }
        guard !app.wall.ownsInput else { error = "请先结束任务大屏的屏幕共享或键鼠控制";return }
        refreshScreens();refreshPermission()
        guard permitted else { error = "请先在系统设置中授予所需权限";return }
        guard !quartz.secure else { error = "系统正处于安全输入状态，请离开密码框后重试";return }
        guard origin != nil else { error = "找不到可用的显示器";return }
        if receiver {
            guard app.studioPeers.contains(where:{ $0.id == chosenController && $0.inputCapable }) else { error = "请选择已配对的主控 Mac";return }
        } else {
            guard !ready.isEmpty else { error = "请在另一台 Mac 上允许接收控制，并选择屏幕位置";return }
        }
        do { try quartz.arm(controller:!receiver) }
        catch { quartz.stop();self.error = error.localizedDescription;return }
        error = nil;if response == nil { save() }
        running = true;lastTick = now;lastReturn = now
        if receiver {
            mesh.allowInput(from:chosenController,displays:screens.map(\.descriptor),request:response)
            badge("已允许 \(app.displayName(chosenController)) 控制本机",screen:source)
        } else {
            for id in ready {
                if invitations[id] != nil { mesh.connectInput(to:id);continue }
                guard let revision = app.remoteAccess[id]?.revision,grants[id] != nil else { continue }
                let token = UUID()
                requests[id] = token
                mesh.sendAccess(.request(.roaming,revision,token),to:id)
                DispatchQueue.main.asyncAfter(deadline:.now()+12) { [weak self] in
                    if let self,self.linked[id] == nil { self.refused(id,token:token,message:"键鼠连接超时，请重试") }
                }
            }
        }
        let timer = Timer(timeInterval:0.2,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchdog() }
        }
        self.timer = timer;RunLoop.main.add(timer,forMode:.common)
        app.record(receiver ? "已允许选定设备使用键鼠" : "键鼠漫游已开启")
        app.updatePower()
    }
    private func watchdog() {
        defer { lastTick = now }
        guard running else { return }
        if now - lastTick > 2.5 || !quartz.operational || !QuartzInput.allowed(!receiver) {
            stop("权限或输入通道发生变化，已恢复本机控制");return
        }
        if quartz.secure { stop("系统进入安全输入状态，已停止漫游");return }
        if let waiting,now-waiting.stamp > 0.9 {
            linked[waiting.peer]?.send(.finish(waiting.key));releaseFocus()
            error = "目标未及时确认，光标已留在本机"
        }
        if let id = controlling ?? controlledBy, linked[id]?.live != true { stop("键鼠连接中断，已回到本机") }
    }

    func stop(_ message:String? = nil) {
        let wasRunning = running
        running = false
        if let id = controlling ?? controlledBy ?? waiting?.peer,let key = active ?? waiting?.key { linked[id]?.send(.finish(key)) }
        releaseFocus()
        timer?.invalidate();timer = nil
        quartz.stop();panel?.orderOut(nil);panel = nil
        for link in linked.values { link.close() }
        linked.removeAll()
        for (id,key) in requests { app?.mesh?.sendAccess(.cancel(.roaming,key),to:id) }
        requests.removeAll();restoreRole()
        if wasRunning { app?.mesh?.stopInput();app?.updatePower() }
        if let message,wasRunning { app?.tell(message) }
    }
    func close() {
        stop()
        for (center,token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    private func releaseFocus(at fraction:Double? = nil) {
        let previous = controlling
        quartz.restoreKeyboard()
        motion = PointerScale()
        playback?.release();playback = nil
        if let id = previous,let layout = layout[id],let bounds = origin?.bounds {
            let point = layout.side.landing(fraction ?? 0.5,in:bounds,inset:18)
            CGWarpMouseCursorPosition(point)
        }
        waiting = nil;active = nil;controlling = nil;controlledBy = nil;lastReturn = now
        panel?.orderOut(nil);panel = nil
        if running && receiver,let app { badge("已允许 \(app.displayName(chosenController)) 控制本机",screen:source) }
    }

    private func route(_ kind:CGEventType,_ event:CGEvent) -> Bool {
        guard running else { return false }
        if receiver {
            if controlledBy != nil { interrupt("检测到本机点击，已收回控制") }
            return false
        }
        if let id = controlling,let key = active {
            if kind == .keyDown && event.getIntegerValueField(.keyboardEventKeycode) == 53 &&
                event.flags.contains([.maskControl,.maskAlternate]) {
                stop("已紧急停止键鼠漫游");return true
            }
            guard !quartz.secure,now-lastTick < 2.5,let link = linked[id],link.live else {
                stop("输入环境变化，已回到本机");return true
            }
            if let primitive = RoamInput.convert(kind,event,speed:speed,motion:&motion),!link.send(.input(key,primitive)) {
                stop("输入连接中断，已回到本机")
            }
            return true
        }
        guard kind == .mouseMoved,waiting == nil,now-lastReturn > 0.28,
              event.flags.intersection([.maskCommand,.maskControl,.maskAlternate,.maskShift]).isEmpty,
              let origin,!quartz.secure else { return false }
        let point = event.location
        let delta = CGPoint(x:Double(event.getIntegerValueField(.mouseEventDeltaX)),y:Double(event.getIntegerValueField(.mouseEventDeltaY)))
        let others = screens.filter { $0.id != origin.id }.map(\.bounds)
        for (id,link) in linked where link.live && link.controller {
            guard let assigned = layout[id],assigned.side.isOuterEdge(point:point,delta:delta,bounds:origin.bounds,others:others,
                                                                        corner:excludeCorners ? 32:0) else { continue }
            let key = UUID(),ratio = assigned.side.fraction(point,in:origin.bounds)
            if link.send(.enter(key,assigned.display,assigned.side,ratio)) { waiting = (id,key,now,ratio) }
            break
        }
        return false
    }

    func event(_ event:RoamEvent) {
        switch event {
        case .offered(let id,let displays,let request):
            if let request {
                guard running,!receiver,requests[id] == request,grants[id] == displays,ready.contains(id) else {
                    app?.mesh?.sendAccess(.cancel(.roaming,request),to:id)
                    refused(id,token:request,message:"屏幕配置发生变化，请重试")
                    return
                }
                app?.mesh?.connectInput(to:id,request:request);return
            }
            invitations[id] = displays
            if displays == nil {
                if linked[id]?.controller == true { closePeer(id) }
                requests[id] = nil
                if running && !receiver && linked.isEmpty && requests.isEmpty { stop() }
            } else { suggestPlacement(id) }
        case .connected(let link):
            guard running,link.controller != receiver,receiver ? link.peer == chosenController : ready.contains(link.peer) else {
                link.close();return
            }
            linked[link.peer] = link
        case .closed(let id,let key):
            guard linked[id]?.id == key else { return }
            closePeer(id)
            requests[id] = nil
            if running && (receiver || linked.isEmpty && requests.isEmpty) { stop("键鼠专用连接已关闭，请重新开启") }
        case .unavailable(let id,let text):
            guard running else { return }
            if let token = requests[id] { refused(id,token:token,message:text);return }
            if let response { app?.mesh?.sendAccess(.refused(.roaming,response,text),to:chosenController) }
            error = text
            if receiver || linked.isEmpty && ready.count <= 1 { stop() }
            else { closePeer(id) }
        case .revoked(let id):
            if receiver && id == chosenController && running { stop("接收控制授权已结束") }
        case .frame(let id,let serial,let frame):
            guard running,let link = linked[id],link.id == serial,link.live else { return }
            guard now-lastTick < 2.5,!quartz.secure else { stop("系统已暂停键鼠漫游");return }
            handle(frame,via:link)
        }
    }

    private func handle(_ frame:RoamFrame,via link:RoamLink) {
        guard let app else { return }
        let id = link.peer
        switch frame {
        case .enter(let key,let display,let side,let ratio):
            guard receiver,chosenController == id,active == nil,let target = screens.first(where:{ $0.id == display }) else {
                link.send(.decline(key));return
            }
            let input = QuartzPlayback(side:side,ratio:ratio,bounds:target.bounds)
            active = key;controlledBy = id;playback = input
            badge("\(app.displayName(id)) 正在控制本机",screen:display)
            input.position()
            if !link.send(.accept(key)) { stop("连接已关闭") }
        case .accept(let key):
            guard !receiver,waiting?.key == key,waiting?.peer == id,let origin,
                  let side = layout[id]?.side,let ratio = waiting?.ratio,let position = CGEvent(source:nil)?.location,
                  abs(side.fraction(position,in:origin.bounds)-ratio) < 0.12,
                  hypot(position.x-side.landing(ratio,in:origin.bounds,inset:0).x,position.y-side.landing(ratio,in:origin.bounds,inset:0).y) < 55,
                  NSEvent.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
                  NSEvent.pressedMouseButtons == 0 else {
                link.send(.finish(key));if waiting?.key == key { releaseFocus() };return
            }
            do {
                try quartz.takeKeyboard(display:source)
                self.waiting = nil;controlling = id;active = key
                badge("键鼠已移至 \(app.displayName(id))",screen:source)
            } catch {
                link.send(.finish(key));stop();self.error = error.localizedDescription
            }
        case .decline(let key):
            if waiting?.key == key && waiting?.peer == id { releaseFocus();error = "目标屏幕不可用，请确认对方的显示器" }
        case .input(let key,let input):
            guard receiver,key == active,controlledBy == id,let playback else { return }
            if let ratio = playback.input(input) {
                _ = link.send(.back(key,ratio));releaseFocus()
            }
        case .back(let key,let ratio):
            if key == active && id == controlling { releaseFocus(at:ratio) }
        case .finish(let key):
            if key == active && (id == controlling || id == controlledBy) || waiting?.key == key && waiting?.peer == id { releaseFocus() }
        }
    }

    private func badge(_ label:String,screen:UInt32) {
        panel?.orderOut(nil)
        let visible = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screen }
        guard let rect = visible?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let view = NSPanel(contentRect:NSRect(x:rect.midX-197,y:rect.maxY-56,width:394,height:38),
                           styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        view.backgroundColor = .clear;view.isOpaque = false;view.level = .statusBar
        view.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary]
        view.ignoresMouseEvents = true;view.isReleasedWhenClosed = false;view.hidesOnDeactivate = false
        let content = HStack(spacing:10) {
            Image(systemName:"keyboard").foregroundStyle(Color.mint)
            Text(label).lineLimit(1)
            Spacer(minLength:8)
            Text("⌃⌥Esc 停止").foregroundStyle(Color.white.opacity(0.85))
        }.font(.system(size:13,weight:.medium)).foregroundStyle(Color.white).padding(.horizontal,15)
            .frame(width:394,height:38).background(Color.black.opacity(0.87),in:Capsule())
        view.contentView = NSHostingView(rootView:content)
        view.orderFrontRegardless();panel = view
    }
}
