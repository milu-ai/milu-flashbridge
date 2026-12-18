import SwiftUI
import AppKit
import BridgeCore
import ServiceManagement

struct AccessScreen:View {
    @EnvironmentObject var app:AppState
    @ViewLocal private var incoming = false
    private var devices:[String] {
        app.trusted.keys.sorted { lhs,rhs in
            let a = app.paired.contains { $0.id == lhs }
            let b = app.paired.contains { $0.id == rhs }
            if a != b { return a }
            return app.displayName(lhs).localizedStandardCompare(app.displayName(rhs)) == .orderedAscending
        }
    }
    var body:some View {
        Card(gap:16) {
            HStack(spacing:13) {
                SmallIcon(symbol:app.access.restricted ? "pause.circle":"checkmark.shield",color:app.access.restricted ? .ochre:.sea,size:43)
                VStack(alignment:.leading,spacing:5) {
                    Text(app.access.restricted ? "本机授权已暂停" : "一次授权，重连后继续使用").font(.system(size:17,weight:.semibold))
                    Text(app.access.restricted ? "保留已选权限，恢复后才可再次访问。" : "按设备指纹保存。断开、重启或更名后仍然有效。")
                        .foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
                }
                Spacer()
                Action(app.access.restricted ? "恢复授权":"暂停授权",app.access.restricted ? "play.fill":"pause.fill",.soft) {
                    app.restrictAccess(!app.access.restricted)
                }
                Action(incoming ? "撤销本机授权":"撤销全部",nil,.destructive) { app.revokeEveryDevice() }
                    .help("立即收回本机授予所有设备的权限，停止相关服务和网络助手，保留配对和文件")
            }
            Hairline()
            HStack {
                Picker("授权方向",selection:$incoming) {
                    Text("我授权的设备").tag(false)
                    Text("授权给我的设备").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:259)
                Spacer()
                if incoming {
                    LinkButton("放弃全部权限") { app.giveUpAccess(Array(app.access.received.keys)) }
                        .disabled(app.access.received.isEmpty)
                } else {
                    Text("\(app.access.grants.count) 台已授权  /  \(app.trusted.count) 台已配对")
                        .font(.system(size:12.5)).foregroundStyle(Color.muted)
                }
            }
            if devices.isEmpty {
                DescriptionRow(icon:"link",title:"先配对你的主控 Mac",caption:"首次配对时核对六位数字，可同时将对方设为主控。") {
                    Action("去配对","arrow.right",.primary) { app.section = .overview }
                }
            } else if incoming {
                Hint(text:"在主控上可直接放弃远端授予的权限。离线设备会在重连后收到请求。只有对方能重新授权。")
                ForEach(devices,id:\.self) { id in ReceivedRow(id:id) }
            } else {
                Hint(text:"在工作机上将可信 Mac 设为主控，可查看并操作桌面、漫游键鼠、查看状态、响铃与保持唤醒、自动收件、接收备份、处理媒体和使用本机 AI。网络、目录与端口另选。",icon:"macmini")
                ForEach(devices,id:\.self) { id in GrantedRow(id:id) }
            }
        }
        WorkstationSetup()
    }
}

private struct GrantedRow:View {
    @EnvironmentObject var app:AppState
    let id:String
    private var policy:DeviceAccess { app.access.policy(id) }
    private var master:Bool { policy.rights.isSuperset(of:DeviceRight.workstation) }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:12) {
                PeerName(id:id)
                Spacer()
                if master {
                    Tag(title:"主控 · \(policy.count) 项",color:.sea)
                } else if !policy.enabled {
                    Action("仅开算力","cpu",.normal) { app.setRight(.compute,enabled:true,for:id) }
                        .disabled(!app.mayGrant)
                        .help("只分担图片、视频和 PDF 识别任务，不开放屏幕、键鼠、文件或语言模型。")
                    Action("设为主控","checkmark.shield",.soft) { app.enableWorkstation(id) }.disabled(!app.mayGrant)
                } else { Tag(title:policy.count == 1 && policy.allows(.compute) ? "仅算力":"已授权 \(policy.count) 项",color:.accentInk) }
                Action(policy.enabled ? "调整权限":"选择权限","slider.horizontal.3") { app.panel = .grant(id) }
                if policy.enabled {
                    Action("撤销",nil,.destructive) { app.revokeDevice(id) }
                        .help("停止该设备对本机的访问，保留配对和文件")
                }
            }
            if app.access.suspendedDesktop.contains(id) {
                HStack {
                    Hint(text:"紧急停止后，屏幕和键鼠权限已暂停。",color:.ochre)
                    Spacer()
                    LinkButton("恢复桌面权限") { app.resumeDesktop(id) }.disabled(!app.mayGrant)
                }
            }
        }
    }
}

private struct PeerName:View {
    @EnvironmentObject var app:AppState
    let id:String
    var body:some View {
        let online = app.paired.contains { $0.id == id }
        SmallIcon(symbol:"desktopcomputer",color:online ? .bridgeBlue:.muted)
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:6) {
                Dot(color:online ? .sea:.muted)
                Text(app.displayName(id)).fontWeight(.semibold).lineLimit(1)
            }
            Text((online ? "在线":"离线")+"  ·  "+String(id.prefix(12)).uppercased())
                .font(.system(size:11.5,design:.monospaced)).foregroundStyle(Color.muted)
        }.help(id.uppercased())
    }
}

private struct ReceivedRow:View {
    @EnvironmentObject var app:AppState
    let id:String
    var body:some View {
        let pending = app.access.relinquishing[id] != nil
        let known = app.access.received[id] != nil
        let summary = app.remoteAccess[id]
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:12) {
                PeerName(id:id)
                Spacer()
                if pending { Tag(title:"等待对方确认撤销",color:.ochre) }
                else if known {
                    if summary?.paused == true { Tag(title:"对方已暂停",color:.ochre) }
                    else if summary?.screen != nil {
                        Action("查看屏幕","display",.soft) {
                            app.wall.sharingTab = false;app.section = .wall;app.wall.join(id)
                        }.disabled(app.wall.publishing != nil)
                    }
                    Action("放弃权限",nil,.destructive) { app.giveUpAccess([id]) }
                } else { Tag(title:app.paired.contains { $0.id == id && !$0.accessCapable } ? "请对方升级至 2.3":"暂无长期授权",color:.muted) }
            }
            if let summary,known,!pending {
                let names = DeviceRight.allCases.filter { summary.rights.contains($0) }.map(\.label)
                    + (summary.folder ? ["只读目录"]:[]) + (summary.website ? ["开发预览"]:[])
                Text(names.joined(separator:" · ")).font(.system(size:12.5)).foregroundStyle(Color.muted)
                    .fixedSize(horizontal:false,vertical:true)
                if let problem = summary.unavailable ?? summary.inputIssue { Hint(text:problem,color:.ochre) }
            }
        }
    }
}

private struct WorkstationSetup:View {
    @EnvironmentObject var app:AppState
    @ViewLocal private var screen = false
    @ViewLocal private var accessibility = false
    @ViewLocal private var sender = false
    @ViewLocal private var hasDisplay = false
    @ViewLocal private var writeCheck:String?
    @ViewLocal private var testing = false
    var body:some View {
        Card(gap:15) {
            SectionHeading(title:"无人值守准备") {
                LinkButton("重新检查","arrow.clockwise") { refresh() }
            }
            DescriptionRow(icon:"power",color:.sea,title:"登录时启动",caption:"当前用户登录后启动应用。关闭窗口可保留后台连接。") {
                Toggle("登录时启动",isOn:Binding(get:{app.launchedAtLogin},set:{app.toggleLogin($0)})).labelsHidden().toggleStyle(.switch)
            }
            DescriptionRow(icon:"moon.zzz",color:.iris,title:"待命时保持唤醒",caption:"本机有长期授权时阻止闲置睡眠。仍可手动睡眠或锁屏，可能增加耗电。") {
                Toggle("待命时保持唤醒",isOn:$app.keepAvailable).labelsHidden().toggleStyle(.switch)
                    .onChange(of:app.keepAvailable) { app.savePreferences() }
            }
            if !app.autoDiscover || app.paused {
                DescriptionRow(icon:"antenna.radiowaves.left.and.right",color:.ochre,title:"自动发现尚未就绪",caption:"要实现接线自动连接，请恢复连接并开启自动发现。") {
                    LinkButton("前往偏好设置","arrow.right") { app.section = .settings }
                }
            }
            Hairline()
            HStack(spacing:12) {
                privacy("屏幕录制","提供画面",screen,"ScreenCapture")
                privacy("辅助功能","接收键鼠",accessibility,"Accessibility")
                privacy("输入监控","漫游主控端",sender,"ListenEvent")
            }
            DescriptionRow(icon:"folder.badge.gearshape",color:.sea,title:"收件箱和备份目录",
                caption:writeCheck ?? "提前检查写入权限。会创建缺失的目录，写入并移除空白测试文件。") {
                Action(testing ? "检查中…":"检查写入权限",nil,.soft) { testDirectories() }.disabled(testing || !app.mayGrant)
            }
            Hint(text:hasDisplay ? "屏幕与键鼠需已登录且解锁的桌面。首次安装或系统要求重新确认时，请在本机完成 macOS 授权。" : "未检测到可用显示器。可继续传输文件、备份和使用算力，监看和漫游需要可用的桌面。",icon:"lock.shield")
            HStack {
                Hint(text:"可预先启用网络助手，在本次运行中自动重连指定的网络。",icon:"globe")
                Spacer()
                LinkButton("设置网络共享","arrow.right") { app.section = .internet }
            }
        }.onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }
    private func privacy(_ label:String,_ purpose:String,_ allowed:Bool,_ pane:String)->some View {
        Button {
            guard app.mayGrant else { return }
            if !allowed {
                switch pane {
                case "ScreenCapture": _ = CGRequestScreenCaptureAccess()
                case "Accessibility": QuartzInput.requestPermission(sender:false)
                case "ListenEvent": _ = CGRequestListenEventAccess()
                default:break
                }
                refresh()
            }
            if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_"+pane) {
                NSWorkspace.shared.open(url)
            }
        } label:{
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Image(systemName:allowed ? "checkmark.circle.fill":"circle.dashed").foregroundStyle(allowed ? Color.sea:Color.ochre)
                    Text(label).fontWeight(.medium)
                    Spacer()
                    Image(systemName:"arrow.up.right").font(.caption)
                }
                Text(purpose+" · "+(allowed ? "已允许":"去设置")).font(.caption).foregroundStyle(Color.muted)
            }.padding(12).background(Color.inset,in:RoundedRectangle(cornerRadius:11))
        }.buttonStyle(Tap())
    }
    private func testDirectories() {
        testing = true
        let urls = [app.receiveDirectory,app.desk.storage]
        Task {
            let result = await Task.detached(priority:.utility) { () -> String in
                for url in Set(urls) {
                    do {
                        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
                        let file = url.appendingPathComponent(".MiluAccess-\(UUID().uuidString)")
                        try Data().write(to:file,options:.withoutOverwriting)
                        try FileManager.default.removeItem(at:file)
                    } catch { return url.lastPathComponent+" · "+error.localizedDescription }
                }
                return "检查通过，当前收件箱和备份目录可以写入。"
            }.value
            if urls == [app.receiveDirectory,app.desk.storage] { writeCheck = result }
            testing = false
        }
    }
    private func refresh() {
        #if DEBUG
        if CommandLine.arguments.contains("--ui-check") { hasDisplay = true;return }
        #endif
        app.launchedAtLogin = SMAppService.mainApp.status == .enabled
        screen = CGPreflightScreenCaptureAccess();accessibility = QuartzInput.allowed(false)
        sender = CGPreflightListenEventAccess()
        hasDisplay = !LocalSurface.detect().isEmpty
        app.nextAccessRefresh = .distantPast
    }
}
