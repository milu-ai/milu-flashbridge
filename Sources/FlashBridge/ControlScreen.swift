import SwiftUI
import AppKit
import BridgeCore

struct AccessControls: View {
    @EnvironmentObject var app:AppState
    let peer:String
    private var policy:DeviceAccess { app.access.policy(peer) }
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text(app.displayName(peer)).font(.system(size:16,weight:.semibold)).lineLimit(1)
                    Text("指纹  \(peer.prefix(20).uppercased())").font(.system(size:11,design:.monospaced)).foregroundStyle(Color.muted)
                }
                Spacer()
                if policy.rights.isSuperset(of:DeviceRight.workstation) { Tag(title:"主控 · \(policy.count) 项") }
                else { Action("设为主控","checkmark.shield",.soft) { app.enableWorkstation(peer) } }
            }
            Hint(text:"主控可查看并操作本机屏幕、漫游键鼠、查看状态、响铃与保持唤醒、自动收件、备份、处理媒体和使用 AI。只授予你信任的 Mac。",icon:"lock.shield")
            if app.access.restricted { Hint(text:"授权已暂停，修改将在恢复后生效。",color:.ochre) }
            if !app.mayGrant { Hint(text:"远程操作期间无法增加本机授权。",color:.ochre) }
            Hairline()
            row(.view,"display","主控接入时才开始录屏，包含通知和整个桌面。")
            if policy.allows(.view) { displayPicker }
            row(.control,"cursorarrow.click.2","允许操作当前账户。开启时会一并允许查看屏幕。")
            row(.roaming,"computermouse","允许从屏幕边缘进入本机并操作键鼠。")
            Hairline()
            row(.monitor,"chart.bar","共享硬件、系统、负载及唤醒信息。")
            row(.manage,"power","允许响铃、保持唤醒一小时及解除自己的保持请求。")
            row(.receive,"tray.and.arrow.down","保存到本机收件箱，不自动打开。")
            row(.compute,"film.stack","处理图片、PDF 页面或视频片段，回传成品。")
            row(.backup,"externaldrive","允许写入专用版本目录，可在增量备份页更改位置。")
            row(.ai,"sparkles","允许向本机选定的模型发送提示词。")
            Hairline()
            row(.internet,"globe","仅在本机开启网络共享时允许对方申请上网。")
            row(.mediaDelivery,"paperplane","分发媒体、PDF 页图或视频片段时跳过发送确认。")
            row(.textDelivery,"doc.text","主动分发长文给该设备的 AI 时跳过发送确认。")
            if let folder = policy.folder {
                DescriptionRow(icon:"folder",title:"长期只读目录",caption:Format.compact(folder.url)) {
                    LinkButton("撤销") { app.rememberFolder(nil,for:peer) }
                }
            }
            if let site = policy.website {
                DescriptionRow(icon:"globe",title:"开发预览",caption:site.name+" · 127.0.0.1:\(site.port)") {
                    LinkButton("撤销") { app.rememberSite(nil,for:peer) }
                }
            }
            Hint(text:"修改立即保存，离线设备也可调整。可在传输中心和开发预览中记住所选目录与端口。")
        }.padding(.trailing,10)
    }
    private var displayPicker:some View {
        let screens = LocalSurface.detect().filter { $0.stableID != nil }
        return Picker("允许查看",selection:Binding(get:{ policy.fixedDisplay ?? "" },set:{ value in
            var next = policy;next.fixedDisplay = value.isEmpty ? nil:value;app.editPolicy(next,for:peer)
        })) {
            Text("跟随主显示器").tag("")
            if let selected = policy.fixedDisplay,!screens.contains(where:{ $0.stableID == selected }) {
                Text("指定屏幕未连接").tag(selected)
            }
            ForEach(screens) { screen in Text("固定 · "+screen.caption).tag(screen.stableID ?? "") }
        }.disabled(!app.mayGrant)
    }
    private func row(_ right:DeviceRight,_ icon:String,_ detail:String) -> some View {
        DescriptionRow(icon:icon,title:right.label,caption:detail) {
            Toggle(right.label,isOn:Binding(get:{ policy.allows(right) },set:{ value in
                app.setRight(right,enabled:value,for:peer)
            })).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!app.mayGrant)
        }
    }
}

struct ControlScreen: View {
    @EnvironmentObject var app: AppState
    var offline:[String] { app.trusted.keys.filter { id in !app.paired.contains { $0.id == id } }.sorted() }
    var managed:[NearbyMac] { app.studioPeers.filter { app.desk.permitted[$0.id]?.manage == true } }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            SectionHeading(title:"设备与负载",count:app.paired.count+1) {
                if !managed.isEmpty {
                    Menu {
                        ForEach([MiniAction.stayAwake,.allowSleep],id:\.rawValue) { action in
                            Button(action.rawValue) { for peer in managed { app.mesh?.requestAction(action,on:peer.id) } }
                        }
                    } label:{ Label("管理 \(managed.count) 台远端",systemImage:"power") }.fixedSize()
                } else { LinkButton("授权中心","lock.shield") { app.section = .access } }
            }
            MachineCard(id:app.localID,peer:nil)
            ForEach(app.paired) { peer in MachineCard(id:peer.id,peer:peer) }
            if app.paired.isEmpty {
                Card {
                    DescriptionRow(icon:"macmini",color:.iris,title:"让主机看见其他 Mac 的状态",caption:"连接并配对后，在工作机的「授权中心」将你常用的 Mac 设为主控。建议一并检查登录启动和系统权限。") {
                        Action("去连接","arrow.right",.soft) { app.section = .overview }
                    }
                }
            }
        }.onAppear { app.nextReport = .distantPast; if !app.localID.isEmpty { app.refreshDesk() } }
        if !offline.isEmpty {
            Card {
                SectionHeading(title:"已配对 · 当前离线",count:offline.count) { EmptyView() }
                ForEach(offline,id:\.self) { id in
                    DescriptionRow(icon:"desktopcomputer",color:.muted,title:app.displayName(id),
                                   caption:app.access.policy(id).enabled ? "本机授权将在重连时生效":"尚未开放本机权限") {
                        Action("本机授权","lock.shield") { app.panel = .grant(id) }
                    }
                }
            }
        }
        Hint(text:"CPU 为采样间隔内的平均占用，内存为活跃、有线和压缩页面的估算值。保持唤醒仅阻止闲置睡眠，合盖或主动睡眠仍可能断线。")
    }
}

private struct MachineCard: View {
    @EnvironmentObject var app: AppState
    let id:String
    let peer:NearbyMac?
    var local:Bool { peer == nil }
    var report:MachineReport? { app.desk.reports[id] }
    var allowed:PeerAccess { app.desk.permitted[id] ?? .init() }
    var descriptor:String {
        if let report {
            let cpu = "\(report.cores) 核 CPU"
            let gpu = report.gpuCores.map { " · \($0) 核 GPU" } ?? ""
            return report.chip+"  ·  "+cpu+gpu+"  ·  "+report.system
        }
        if local { return app.model+"  ·  正在采集硬件状态" }
        return peer?.advanced == true ? (allowed.monitor ? "等待设备上报" : "对方尚未共享运行状态") : "请将对方升级至麋鹿闪桥 2"
    }
    var body:some View {
        Card(gap:13) {
            HStack(spacing:11) {
                SmallIcon(symbol:local ? "desktopcomputer":"macmini",color:local ? .bridgeBlue:.iris,size:42)
                VStack(alignment:.leading,spacing:5) {
                    HStack {
                        Text(local ? app.machineName : app.displayName(id)).font(.system(size:16,weight:.semibold)).lineLimit(1)
                        Tag(title:local ? "本机" : "在线",color:local ? .bridgeBlue:.sea)
                        if report?.awake == true { Tag(title:"保持唤醒",color:.ochre) }
                    }
                    Text(descriptor).font(.system(size:12.5)).foregroundStyle(Color.muted).lineLimit(1)
                }
                Spacer(minLength:4)
                if !local && peer?.advanced == true {
                    Action("本机授权",app.access.policy(id).enabled ? "lock.open":"lock.shield",.soft) { app.panel = .grant(id) }
                }
                if local || allowed.manage {
                    Menu {
                        ForEach(MiniAction.allCases,id:\.rawValue) { action in
                            Button(action.rawValue) {
                                if local { app.performManagement(action,requester:id) }
                                else { app.mesh?.requestAction(action,on:id) }
                            }
                        }
                    } label: { Label("操作",systemImage:"power") }.fixedSize()
                }
            }
            if let report {
                HStack(spacing:16) {
                    ResourceMeter(label:"CPU",value:report.cpu,caption:report.cpu.map { String(format:"%.1f%%",$0*100) } ?? "采样中",color:.bridgeBlue,
                                  history:app.desk.cpuHistory[id] ?? [])
                    ResourceMeter(label:"内存",value:report.memoryUsed.map { Double($0)/Double(max(1,report.memory)) },
                                  caption:memoryLabel(report),color:.iris)
                    ResourceMeter(label:"磁盘",value:diskRatio(report),caption:report.diskFree.map { "可用 "+Format.bytes($0) } ?? "未知",color:.sea)
                }
                HStack(spacing:11) {
                    Dot(color:report.thermal == "正常" ? .sea:.ochre)
                    Text("温度状态 · "+report.thermal)
                    if report.lowPower { Text("低电量模式") }
                    Text("运行 "+uptime(report.uptime))
                    Text("\(report.runningJobs) 项计算任务")
                    Spacer()
                    if let updated = app.desk.updated[id] {
                        Text(updated.timeIntervalSinceNow < -22 ? "状态待刷新" : "更新于 "+updated.formatted(date:.omitted,time:.standard))
                    }
                }.font(.system(size:12)).foregroundStyle(Color.muted)
            }
            if let peer {
                Hairline()
                HStack(spacing:9) {
                    LinkButton("屏幕共享","arrow.up.right") { app.openShare(peer,screen:true) }
                    LinkButton("访达","arrow.up.right") { app.openShare(peer,screen:false) }
                    LinkButton("远程登录","arrow.up.right") { app.openTerminal(peer) }
                    Spacer(minLength:4)
                    if allowed.monitor { Tag(title:"监控") }
                    if allowed.manage { Tag(title:"管理") }
                    if allowed.compute { Tag(title:"媒体",color:.iris) }
                    if allowed.ai { Tag(title:"AI",color:.iris) }
                    if allowed.backup { Tag(title:"备份",color:.bridgeBlue) }
                }
            } else if !app.desk.awakeUntil.isEmpty {
                ForEach(app.desk.awakeUntil.keys.sorted(),id:\.self) { key in
                    if let date = app.desk.awakeUntil[key] {
                        HStack {
                            Text("\(app.nameFor(key)) 请求保持唤醒至 \(date.formatted(date:.omitted,time:.shortened))")
                            Spacer()
                            LinkButton("立即解除") { app.performManagement(.allowSleep,requester:key) }
                        }
                    }
                }
            }
        }
    }
    private func uptime(_ seconds:Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes >= 1440 { return "\(minutes / 1440) 天 \(minutes % 1440 / 60) 小时" }
        return minutes > 59 ? "\(minutes/60) 小时 \(minutes%60) 分" : "\(minutes) 分钟"
    }
    private func memoryLabel(_ item:MachineReport) -> String {
        let total = Double(item.memory)/1073741824
        if let used = item.memoryUsed { return String(format:"%.1f / %.0f GB",Double(used)/1073741824,total) }
        return String(format:"共 %.0f GB",total)
    }
    private func diskRatio(_ item:MachineReport) -> Double? {
        guard let total = item.diskTotal,let free = item.diskFree,total > 0 else { return nil }
        return 1-Double(free)/Double(total)
    }
}

private struct ResourceMeter:View {
    let label:String
    let value:Double?
    let caption:String
    let color:Color
    var history:[Double] = []
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(label).fontWeight(.medium)
                Spacer()
                Text(caption).monospacedDigit().foregroundStyle(Color.muted)
            }.font(.system(size:12))
            GeometryReader { proxy in
                Capsule().fill(color.opacity(0.13))
                Capsule().fill(color).frame(width:proxy.size.width*min(1,max(0,value ?? 0)))
            }.frame(height:5)
        }.padding(12).background(Color.inset,in:RoundedRectangle(cornerRadius:11))
        .help(history.isEmpty ? caption : "最近 \(history.count) 次采样均值 "+String(format:"%.1f%%",history.reduce(0,+)*100/Double(history.count)))
    }
}

extension AppState {
    func openTerminal(_ peer:NearbyMac) {
        guard let bridge = machine.bridge,peer.ready,TextSafety.address(peer.address,family:AF_INET6),
              Hardware.isBridgeName(bridge.name),let url = URL(string:"ssh://[\(peer.address)%25\(bridge.name)]") else {
            tell("无法生成远程登录地址",warning:true);return
        }
        if !NSWorkspace.shared.open(url) { tell("请在对方的系统设置中开启远程登录，并指定 SSH 客户端",warning:true) }
    }
}
