import SwiftUI
import AppKit
import CryptoKit
import BridgeCore
import ServiceManagement

enum SectionID: String, CaseIterable, Identifiable {
    case overview = "连接概览"
    case internet = "网络共享"
    case transfer = "传输中心"
    case roam = "键鼠漫游"
    case wall = "任务大屏"
    case compute = "多机算力"
    case control = "多机中控"
    case backup = "增量备份"
    case studio = "媒体工坊"
    case ai = "本地 AI"
    case developer = "开发预览"
    case ports = "雷雳端口"
    case diagnostics = "连接诊断"
    case access = "授权中心"
    case settings = "偏好设置"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .internet: return "globe"
        case .transfer: return "arrow.left.arrow.right"
        case .roam: return "computermouse"
        case .wall: return "rectangle.split.2x2"
        case .compute: return "cpu"
        case .control: return "desktopcomputer.and.macbook"
        case .backup: return "clock.arrow.circlepath"
        case .studio: return "film.stack"
        case .ai: return "sparkles"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .ports: return "bolt.horizontal.circle"
        case .diagnostics: return "waveform.path.ecg"
        case .access: return "lock.shield"
        case .settings: return "gearshape"
        }
    }
}

enum Panel: Identifiable {
    case grant(String)
    case networkAccess
    case guide, manual, code(NearbyMac), confirmForget(String), address, help, networkInfo
    var id: String {
        switch self {
        case .grant(let id): return "grant" + id
        case .networkAccess: return "networkAccess"
        case .guide: return "guide"
        case .manual: return "manual"
        case .code(let peer): return peer.id
        case .confirmForget(let id): return "forget" + id
        case .address: return "address"
        case .help: return "help"
        case .networkInfo: return "networkInfo"
        }
    }
}
struct Note: Identifiable {
    let id = UUID()
    let peer: String
    let text: String
    let time = Date()
    let incoming: Bool
}
struct Activity: Identifiable {
    let id = UUID()
    let time = Date()
    let message: String
    let warning: Bool
}
struct Rates {
    var received: Double = 0
    var sent: Double = 0
}

enum NetworkState: Equatable {
    case off, starting, sharing, asking(String), applying(String), using(String), stopping
    var hostID: String? {
        switch self { case .asking(let id), .applying(let id), .using(let id): return id; default: return nil }
    }
    var busy: Bool {
        switch self { case .starting, .asking, .applying, .stopping: return true; default: return false }
    }
    var label: String {
        switch self {
        case .off: return "未开启"
        case .starting: return "正在开启共享"
        case .sharing: return "本机正在共享网络"
        case .asking: return "正在申请地址"
        case .applying: return "正在配置网络"
        case .using: return "正在使用共享网络"
        case .stopping: return "正在恢复网络"
        }
    }
}

@MainActor final class AppState: ObservableObject {
    @Published var desk = DeskState()
    let roamer = RoamController()
    let wall = WallController()
    let reportSampler = ReportSampler()
    var samplingReport = false
    var nextReport = Date.distantPast
    @Published var section: SectionID = .overview {
        didSet { if oldValue == .wall && section != .wall { wall.focus(nil);if wall.fullScreen { wall.toggleFullScreen() } } }
    }
    @Published var panel: Panel?
    @Published var machine = MachineSnapshot()
    @Published var ports = [PortInfo]()
    @Published var portError: String?
    @Published var loadingPorts = false
    @Published var address: String?
    @Published var peers = [NearbyMac]()
    @Published var messages = [Note]()
    @Published var events = [Activity]()
    @Published var transfers = [TransferInfo]()
    @Published var selection = ""
    @Published var notice: Activity?
    @Published var traffic = [Rates]()
    @Published var pendingArchives = 0
    @Published var draft = ""
    @Published var publishedFolders = [String:String]()
    @Published var sharedWithMe = [String:FolderPage]()
    @Published var state = NetworkState.off
    @Published var plan: RoutePlan?
    @Published var grants = [String: Int]()
    @Published var guests = Set<String>()
    var networkRetryAfter = Date.distantPast
    @Published var probe: String?
    @Published var probing = false
    @Published var diagnosticRunning = false
    @Published var lastCheck: Date?
    @Published var trusted: [String:String]
    @Published var awake: Bool
    @Published var autoDiscover: Bool
    @Published var receiveDirectory: URL
    @Published var machineName: String
    @Published var launchedAtLogin = false
    @Published var paused = false
    @Published var localID = ""
    @Published var menuVisible: Bool
    @Published var theme: String
    @Published var access = AccessBook(owner:"")
    @Published var remoteAccess = [String:AccessSummary]()
    @Published var helperReady = false
    @Published var helperStarting = false
    @Published var keepAvailable = false
    @Published var autoNetworkPaused = false
    var lastSentAccess = [String:AccessSummary]()
    var accessReady = Set<String>()
    var nextAccessRefresh = Date.distantPast
    var pendingWorkstation = [String:String]()
    var locked = false
    var consoleInactive = false
    var displayAsleep = false
    var accessObservers = [(NotificationCenter,NSObjectProtocol)]()
    var accessGeneration = UUID()
    var meshGeneration = UUID()
    var lastRemoteRequest = [String:Date]()
    @Published var startupIssue: String?
    @Published var loadingHardware = true

    let model = Hardware.modelName()
    let defaults: UserDefaults
    var mesh: MeshNode?
    var router: RouteSession?
    var sessionID = UUID()
    var routeGeneration = UUID()
    var networkAutomatic = false
    var leaseSent = Set<String>()
    var probeID = UUID()
    var lastNetworkError: String?
    var archives: [URL: URL] = [:]
    private var identity: Identity?
    private var ticker: Timer?
    private var monitorPending = false
    private var currentLink: String?
    private var lastTick = ProcessInfo.processInfo.systemUptime
    private var lastProfile = Date.distantPast
    private var manualScan = false
    private var retryTime = Date.distantPast
    private var powerAssertion: NSObjectProtocol?
    private var lastToastID = UUID()
    private var hasStarted = false
    private var wasAwakened = false
    private var isAsleep = false
    private var isLeaving = false
    private var previousIDs = Set<String>()
    private let sampler = DispatchQueue(label: "cn.flashbridge.hardware", qos: .utility)
    private var observers = [NSObjectProtocol]()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: ["awake":true, "autoDiscover":true, "menuVisible":true, "theme":"system"])
        awake = defaults.bool(forKey:"awake")
        autoDiscover = defaults.bool(forKey:"autoDiscover")
        menuVisible = defaults.bool(forKey:"menuVisible")
        theme = defaults.string(forKey:"theme") ?? "system"
        keepAvailable = defaults.bool(forKey:"keepAvailable.v1")
        machineName = TextSafety.label(defaults.string(forKey:"machineName") ?? Host.current().localizedName ?? "我的 Mac")
        trusted = defaults.dictionary(forKey:"trusted.v1") as? [String:String] ?? [:]
        receiveDirectory = defaults.url(forKey:"inbox") ??
            DeskState.folder("麋鹿闪桥收件箱")
    }

    var paired: [NearbyMac] { peers.filter(\.ready) }
    var availableHosts: [NearbyMac] { paired.filter(\.sharingInternet) }
    var selected: NearbyMac? { paired.first { $0.id == selection } ?? paired.first }
    var pending: [NearbyMac] { peers.filter { !$0.ready } }
    var fileOffers: [TransferInfo] { transfers.filter { $0.incoming && $0.status == .waiting } }
    var activeTransfers: [TransferInfo] { transfers.filter { !$0.status.finished } }
    var currentRate: Rates { traffic.last ?? Rates() }
    var canStart: Bool { !access.restricted && !helperStarting && !paired.isEmpty && machine.canHost && machine.bridge?.ready == true }
    var sending: Bool {
        pendingArchives > 0 || activeTransfers.contains { [.active,.queued,.verifying].contains($0.status) } || desk.busy
    }
    var colorScheme: ColorScheme? { theme == "dark" ? .dark : (theme == "light" ? .light : nil) }
    var uplink: String {
        if machine.hasVPN { return "VPN" }
        return machine.upstreamLabel ?? machine.upstream ?? "未检测到出口"
    }
    var status: String {
        if paused { return "已暂停连接" }
        if !paired.isEmpty { return "已连接 \(paired.count) 台 Mac" }
        if !pending.isEmpty { return "等待配对" }
        if loadingHardware { return "正在检查接口" }
        if machine.bridge == nil { return "未找到雷雳网桥" }
        if machine.bridge?.ready == true { return "正在发现设备" }
        return "等待雷雳连接"
    }
    func displayName(_ id: String) -> String {
        peers.first { $0.id == id }?.name ?? trusted[id] ?? "Mac · " + id.prefix(5)
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        launchedAtLogin = SMAppService.mainApp.status == .enabled
        restoreDesk()
        roamer.attach(to:self)
        wall.attach(to:self)
        do {
            let dir = try FileManager.default.url(for:.applicationSupportDirectory, in:.userDomainMask, appropriateFor:nil, create:true)
            let key = try Identity.load(directory:dir.appendingPathComponent("cn.flashbridge.desktop", isDirectory:true))
            localID = key.deviceID; identity = key
            restoreAccess();watchConsole()
            setupMesh()
            record("本机身份已就绪")
        } catch { startupIssue = error.localizedDescription; tell("本机身份无法读取 · " + error.localizedDescription, warning:true) }
        refreshPorts()
        refreshMachine()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats:true) { [weak self] _ in
            Task { @MainActor in self?.refreshMachine() }
        }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName:NSWorkspace.willSleepNotification, object:nil, queue:.main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isAsleep = true
                self.endNetwork()
                self.mesh?.stop()
                self.currentLink = nil
            }
        })
        observers.append(nc.addObserver(forName:NSWorkspace.didWakeNotification, object:nil, queue:.main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isAsleep = false; self.wasAwakened = true
                self.refreshMachine(); self.refreshPorts()
            }
        })
    }

    private func setupMesh() {
        guard let identity else { return }
        meshGeneration = UUID()
        let generation = meshGeneration
        mesh?.shutdown()
        for id in previousIDs { accessOffline(id);clearDeskSession(id);roamer.offline(id);wall.offline(id) }
        previousIDs = [];peers = [];address = nil
        mesh = MeshNode(identity:identity, name:machineName, model:model, trusted:Set(trusted.keys)) { [weak self] event in
            DispatchQueue.main.async { if self?.meshGeneration == generation { self?.handle(event) } }
        }
        applyAccess()
        mesh?.localEngine(desk.language)
        currentLink = nil
    }

    func refreshMachine() {
        guard !monitorPending, !isAsleep, !isLeaving else { return }
        refreshDesk();refreshAccess()
        monitorPending = true
        sampler.async { [weak self] in
            let sample = Hardware.snapshot()
            DispatchQueue.main.async { self?.apply(sample) }
        }
    }

    private func apply(_ sample: MachineSnapshot) {
        monitorPending = false
        guard !isLeaving, !isAsleep else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0.05, now - lastTick)
        let changed = sample.bridge?.ready != machine.bridge?.ready || sample.bridge?.linkLocal != machine.bridge?.linkLocal
        if !loadingHardware && !changed && !wasAwakened && machine.wideCounters == sample.wideCounters {
            func speed(_ current: UInt64, _ previous: UInt64) -> Double {
                if sample.wideCounters && current < previous { return 0 }
                let delta = current >= previous ? current - previous : (1 << 32) - previous + current
                return sample.bridge?.ready == true ? Double(delta) / elapsed : 0
            }
            traffic.append(.init(received:speed(sample.rx,machine.rx),sent:speed(sample.tx,machine.tx)))
            if traffic.count > 60 { traffic.removeFirst(traffic.count-60) }
        } else { traffic = [] }
        wasAwakened = false; lastTick = now
        if changed && !loadingHardware { refreshPorts() }
        machine = sample; loadingHardware = false
        if lastProfile.timeIntervalSinceNow < -25 && NSApp.isActive { refreshPorts() }
        let link = sample.bridge.flatMap { bridge in
            !paused && bridge.ready ? "\(bridge.index)/\(bridge.linkLocal)/\(autoDiscover)" : nil
        }
        if link != currentLink || (link != nil && address == nil && Date() > retryTime) {
            if currentLink != nil { endNetwork() }
            currentLink = link; retryTime = Date().addingTimeInterval(12)
            if link != nil, let bridge = machine.bridge {
                mesh?.start(bridge:bridge,discover:autoDiscover); record("正在监听 \(bridge.name)")
            } else {
                mesh?.stop()
                if !paused { record("雷雳链路已断开") }
            }
        }
        resumeNetworkIfNeeded()
    }

    func refreshPorts() {
        guard !loadingPorts else { return }
        loadingPorts = true
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result = Result { try Hardware.ports() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastProfile = Date(); self.loadingPorts = false
                switch result {
                case .success(let ports):
                    for port in ports {
                        if let old = self.ports.first(where:{ $0.number == port.number }), old.connected != port.connected {
                            self.record("雷雳端口 \(port.number) · " + (port.connected ? "已接入设备" : "设备已移除"))
                        }
                    }
                    self.ports = ports; self.portError = nil
                    if self.manualScan { self.tell("扫描完成 · \(ports.count) 个端口，发现 \(self.peers.count) 台 Mac") }
                case .failure(let error): self.portError = error.localizedDescription
                }
                self.manualScan = false
                if self.diagnosticRunning { self.lastCheck = Date(); self.diagnosticRunning = false }
            }
        }
    }
    func rescan() { manualScan = true; refreshPorts(); refreshMachine(); mesh?.rescan() }
    func togglePause() {
        if !paused { wall.stopAll();roamer.stop();endNetwork() }
        paused.toggle()
        refreshMachine()
        record(paused ? "已暂停设备连接" : "已恢复设备连接")
    }
    func setName(_ text: String) {
        let name = TextSafety.label(text)
        guard !name.isEmpty, name != machineName else { return }
        guard !sending, activeTransfers.isEmpty, state == .off, desk.web.isEmpty,!roamer.running,!wall.active else {
            tell("请先结束协作任务、文件传输与网络共享再更名"); return
        }
        machineName = name; defaults.set(name, forKey:"machineName")
        setupMesh(); refreshMachine(); tell("本机名称已更新")
    }
    func savePreferences() {
        defaults.set(menuVisible,forKey:"menuVisible")
        defaults.set(awake,forKey:"awake"); defaults.set(autoDiscover,forKey:"autoDiscover")
        defaults.set(keepAvailable,forKey:"keepAvailable.v1")
        defaults.set(theme,forKey:"theme")
        updatePower(); refreshMachine()
    }
    func toggleLogin(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchedAtLogin = SMAppService.mainApp.status == .enabled
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { tell("请先将麋鹿闪桥放入「应用程序」再设置登录启动 · " + error.localizedDescription, warning:true) }
    }
    func updatePower() {
        let needed = ((keepAvailable && !paused && !access.restricted && !access.grants.isEmpty) || wall.active || roamer.running || !desk.awakeUntil.isEmpty || (awake && (sending || state != .off))) && !isLeaving
        if needed && powerAssertion == nil {
            powerAssertion = ProcessInfo.processInfo.beginActivity(options:[.idleSystemSleepDisabled, .userInitiatedAllowingIdleSystemSleep],
                                                                  reason:"麋鹿闪桥正在运行任务、保持唤醒或共享网络")
        } else if !needed, let powerAssertion {
            ProcessInfo.processInfo.endActivity(powerAssertion); self.powerAssertion = nil
        }
    }

    func record(_ text: String, warning: Bool = false) {
        events.insert(.init(message:text, warning:warning), at:0)
        if events.count > 100 { events.removeLast() }
    }
    func tell(_ text: String, warning: Bool = false) {
        let item = Activity(message:text,warning:warning)
        notice = item; lastToastID = item.id
        record(text,warning:warning)
        DispatchQueue.main.asyncAfter(deadline:.now() + (warning ? 8 : 3.5)) { [weak self] in
            if self?.lastToastID == item.id { self?.notice = nil }
        }
    }
    func shutdown() {
        isLeaving = true; ticker?.invalidate();wall.close();roamer.close()
        endNetwork(terminate:true)
        for (center,token) in accessObservers { center.removeObserver(token) };accessObservers.removeAll()
        mesh?.shutdown(); updatePower()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for folder in archives.values { try? FileManager.default.removeItem(at:folder) }
        archives.removeAll()
    }

    func handle(_ event: MeshEvent) {
        guard !isLeaving else { return }
        switch event {
        case .workspace(let value): handleWork(value);return
        case .listening(let address): self.address = address
        case .devices(let list):
            let ready = Set(list.filter(\.ready).map(\.id))
            for id in previousIDs.subtracting(ready) {
                record("已断开与 \(displayName(id)) 的连接")
                peerGone(id)
                clearDeskSession(id);accessOffline(id)
                roamer.offline(id)
                wall.offline(id)
            }
            for peer in list where peer.ready && !previousIDs.contains(peer.id) {
                record("\(peer.name) 已安全连接")
            }
            if let source = state.hostID, !list.contains(where: { $0.id == source && $0.ready && $0.sharingInternet }) {
                endNetwork()
            }
            let added = ready.subtracting(previousIDs)
            previousIDs = ready; peers = list
            pendingWorkstation = pendingWorkstation.filter { id,code in list.contains { $0.id == id && $0.verificationCode == code && !$0.ready } }
            for id in added { accessOnline(id) }
            resumeNetworkIfNeeded()
            if !ready.contains(selection) { selection = paired.first?.id ?? "" }
            if case .code(let old) = panel, !pending.contains(where: { $0.id == old.id && $0.verificationCode == old.verificationCode }) { panel = nil }
        case .trusted(let id, let name):
            trusted[id] = name; defaults.set(trusted, forKey:"trusted.v1")
            if let code = pendingWorkstation.removeValue(forKey:id), peers.contains(where:{ $0.id == id && $0.verificationCode == code }) {
                enableWorkstation(id)
            } else { tell("已与 \(name) 配对") }
        case .forgotten(let id):
            forgetAccess(id)
            roamer.remove(id)
            wall.offline(id)
            trusted[id] = nil; defaults.set(trusted, forKey:"trusted.v1")
            record("已移除设备 \(id.prefix(8))")
        case .text(let peer, let text):
            addMessage(.init(peer:peer, text:text, incoming:true))
            tell("\(displayName(peer)) 发来一段文字")
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        case .transfer(let item): processTransfer(item)
        case .publishing(let id, let folder):
            publishedFolders[id] = folder
            if folder != nil { tell("已向 \(displayName(id)) 开放只读访问") }
        case .listing(let id, let page):
            if let page, sharedWithMe[id]?.shareID != page.shareID {
                tell("\(displayName(id)) 共享了一个文件夹，在传输中心查看")
            }
            sharedWithMe[id] = page
        case .networkRequest(let id): allocate(id)
        case .lease(let id, let lease): useLease(lease, host:id)
        case .left(let id):
            if state.hostID == id { endNetwork() } else { release(id) }
        case .joined(let id):
            if grants[id] != nil { guests.insert(id); record("\(displayName(id)) 已接入网络") }
        case .denied(let id, let reason):
            if state.hostID == id { autoNetworkPaused = true;endNetwork(); tell(reason, warning:true) }
        case .notice(let text): tell(text, warning:true)
        }
        let count = fileOffers.count + pending.filter { !$0.confirmedHere }.count
        NSApp.dockTile.badgeLabel = count == 0 ? nil : String(count)
    }
}
