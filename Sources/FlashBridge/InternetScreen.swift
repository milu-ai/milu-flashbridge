import SwiftUI
import BridgeCore

struct InternetScreen: View {
    @EnvironmentObject var app: AppState
    private var hostMode: Bool { app.state == .sharing || app.state == .starting }
    var body: some View {
        Card(gap:20,padding:22) {
            SectionHeading(title:"网络路径") {
                LinkButton("工作原理","info.circle") { app.panel = .networkInfo }
            }
            HStack(spacing:10) {
                Node(icon:"globe", title:"互联网", subtitle:app.probe?.contains("可") == true ? "已验证" : "IPv4")
                PathLink(active:app.machine.canHost || app.state.hostID != nil,text:app.state.hostID == nil ? app.uplink : "对方出口")
                Node(icon:"desktopcomputer", title:app.state.hostID.map { app.displayName($0) } ?? app.machineName,
                     subtitle:app.state.hostID == nil ? "本机" : "共享主机")
                PathLink(active:!app.paired.isEmpty,text:"雷雳网桥")
                Node(icon:"laptopcomputer", title:app.state.hostID != nil ? app.machineName : (app.paired.isEmpty ? "其他 Mac" : "\(app.paired.count) 台 Mac"),
                     subtitle:app.state.hostID != nil ? "本机" : (hostMode ? "\(app.guests.count) 台已接入" : "接收端"),
                     muted:app.paired.isEmpty)
            }.padding(.horizontal,6)
            if app.state == .off {
                Hint(text:app.paired.isEmpty ? "请先用带闪电标志的雷雳线接好各台 Mac，回到连接概览完成配对。" : "选择一台能上网的 Mac 作为共享主机，其他 Mac 在各自的麋鹿闪桥中点击「一键上网」。")
            } else {
                Hairline()
                HStack {
                    if app.state.busy { ProgressView().controlSize(.small) } else { Dot(color:.sea) }
                    Text(app.state.label).font(.system(size:14,weight:.semibold))
                    if let plan = app.plan {
                        Text(plan.address).font(.system(size:13,design:.monospaced)).foregroundStyle(Color.muted).textSelection(.enabled)
                    }
                    Spacer()
                    Action(hostMode ? "停止共享" : app.state.busy ? "取消" : "断开网络","stop.fill",.destructive) { app.disconnectManually() }
                        .disabled(app.state == .stopping)
                }
            }
        }
        if app.state == .off {
            HStack(alignment:.top,spacing:14) {
                Card(gap:15) {
                    HStack {
                        SmallIcon(symbol:"wifi",color:.bridgeBlue,size:40)
                        Text("共享本机网络").font(.system(size:16,weight:.semibold))
                        Spacer()
                        Tag(title:"主机",color:.accentInk)
                    }
                    Text("首次选择允许上网的设备。共享期间，只有已授权的 Mac 能申请网络。")
                        .foregroundStyle(Color.muted).lineSpacing(4).frame(minHeight:47,alignment:.topLeading).fixedSize(horizontal:false,vertical:true)
                    KeyValue(key:"当前出口",value:app.uplink)
                    Action("共享本机网络","personalhotspot",.primary,wide:true) { app.startHost() }.disabled(!app.canStart)
                }
                Card(gap:15) {
                    HStack {
                        SmallIcon(symbol:"globe",color:.sea,size:40)
                        Text("使用其他 Mac 上网").font(.system(size:16,weight:.semibold))
                        Spacer()
                        Tag(title:"接收端")
                    }
                    Text("使用已配对主机提供的 IPv4 网络。断开后自动移除临时路由和 DNS。")
                        .foregroundStyle(Color.muted).lineSpacing(4).frame(minHeight:47,alignment:.topLeading).fixedSize(horizontal:false,vertical:true)
                    KeyValue(key:"可用主机",value:app.availableHosts.isEmpty ? "等待对方开启共享" : "\(app.availableHosts.count) 台")
                    if app.availableHosts.count > 1 {
                        Menu("选择共享主机") {
                            ForEach(app.availableHosts) { peer in Button(peer.name) { app.connectInternet(peer.id) } }
                        }.controlSize(.large).frame(minHeight:34)
                    } else {
                        Action("一键上网","bolt.fill",.primary,wide:true) { app.connectInternet() }.disabled(app.availableHosts.isEmpty || app.helperStarting || app.access.restricted)
                    }
                }
            }
            Hint(text:"首次联网需管理员授权。只在可信有线环境使用，主机可见未加密的流量。",icon:"lock.shield")
        }
        if app.state == .sharing {
            Card {
                SectionHeading(title:"允许接入的设备",count:app.guests.count) {
                    Text("按设备保存，下次连接仍有效").font(.caption).foregroundStyle(Color.muted)
                }
                if app.paired.isEmpty { Hint(text:"等待已配对的 Mac 连接") }
                ForEach(app.paired) { peer in
                    let blocked = !app.internetPeers.contains(peer.id)
                    let address = app.grants[peer.id].map { (app.plan?.subnet ?? "") + String($0) } ?? ""
                    DescriptionRow(icon:"laptopcomputer",color:blocked ? .muted : .sea,title:peer.name,
                                   caption:blocked ? "未授权" : app.guests.contains(peer.id) ? "已接入 · \(address)" : app.grants[peer.id] == nil ? "等待对方申请" : "等待对方授权") {
                        Action(blocked ? "允许接入" : "撤销接入",nil,blocked ? .soft:.normal) {
                            app.setRight(.internet,enabled:blocked,for:peer.id)
                        }
                    }
                }
            }
        }
        NetworkStandby()
        if let error = app.lastNetworkError, app.state == .off {
            Hint(text:error,icon:"exclamationmark.triangle",color:.ochre)
        }
        Card(gap:16) {
            DescriptionRow(icon:"checkmark.icloud",color:.sea,title:"验证外网连接",
                           caption:app.probe ?? "按需访问 Apple 测试页，检查 IPv4、DNS 和 HTTPS。") {
                Action(app.probing ? "检查中…" : "检查上网","arrow.clockwise",.soft) { app.probeInternet() }.disabled(app.probing || app.state.busy)
            }
            Hairline()
            DescriptionRow(icon:"gearshape.2",color:.muted,title:"macOS 互联网共享",
                           caption:"也可在系统「通用 → 共享」中手动配置。请勿同时开启两套共享。") {
                Action("系统设置","arrow.up.right") { app.systemSettings("sharing") }
            }
        }
    }
}

private struct Node: View {
    let icon: String
    let title: String
    let subtitle: String
    var muted = false
    var body: some View {
        VStack(spacing:6) {
            Image(systemName:icon).font(.system(size:27,weight:.medium)).foregroundStyle(muted ? Color.muted : Color.accentInk)
                .frame(width:58,height:58).background((muted ? Color.muted : Color.bridgeBlue).opacity(0.10),in:Circle()).padding(.bottom,4)
            Text(title).lineLimit(1).font(.system(size:14,weight:.semibold))
            Text(subtitle).font(.system(size:12)).foregroundStyle(Color.muted)
        }.frame(width:126)
    }
}
private struct PathLink: View {
    let active: Bool
    let text: String
    var body: some View {
        VStack(spacing:6) {
            Text(text).foregroundStyle(Color.muted).font(.system(size:12)).lineLimit(1)
            HStack(spacing:0) {
                Dot(color:active ? .sea : .muted)
                GeometryReader { g in
                    Path { p in p.move(to:.zero); p.addLine(to:CGPoint(x:g.size.width,y:0)) }
                        .stroke(active ? Color.sea : Color.muted.opacity(0.5),style:StrokeStyle(lineWidth:1.6,dash:active ? [] : [4,4]))
                }.frame(height:1)
                Dot(color:active ? .sea : .muted)
            }
        }.offset(y:-30).frame(maxWidth:.infinity)
    }
}

struct NetworkAccessPicker:View {
    @EnvironmentObject var app:AppState
    @Environment(\.dismiss) private var dismiss
    @ViewLocal private var selected = Set<String>()
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Hint(text:"共享时仅向已授权的 Mac 提供网络。记住本次选择，今后可在授权中心单独撤销。")
            ForEach(app.paired) { peer in
                Toggle(peer.name+"  ·  "+peer.fingerprint,isOn:Binding(get:{selected.contains(peer.id)},set:{ value in
                    if value { selected.insert(peer.id) } else { selected.remove(peer.id) }
                })).lineLimit(1)
            }
            HStack {
                LinkButton("选择当前全部") { selected = Set(app.paired.map(\.id)) }
                Spacer()
                Action("取消") { dismiss() }
                Action("允许并共享","wifi",.primary) {
                    for peer in app.paired where selected.contains(peer.id) {
                        app.setRight(.internet,enabled:true,for:peer.id)
                    }
                    dismiss();app.startHost()
                }.disabled(selected.isDisjoint(with:app.paired.map(\.id)) || !app.canStart || !app.mayGrant)
            }
        }.onAppear { if app.paired.count == 1 { selected = Set(app.paired.map(\.id)) } }
    }
}

private struct NetworkStandby:View {
    @EnvironmentObject var app:AppState
    private var current:String { app.access.autoHost ? "host":app.access.gateway ?? "" }
    private var helperText:String {
        if app.helperStarting { return "等待本机管理员确认" }
        if app.helperReady { return app.state == .off ? "助手待命 · 临时网络已清理":"网络助手正在运行" }
        return app.access.reuseHelper ? "首次联网时授权，或提前启用助手":"每次联网单独授权"
    }
    var body:some View {
        Card(gap:15) {
            SectionHeading(title:"网络助手与重连") {
                LinkButton("设备授权","lock.shield") { app.section = .access }
            }
            DescriptionRow(icon:"bolt.shield",color:.sea,title:helperText,caption:"待命只在本次运行有效。断开会恢复网络，关闭助手或退出后需再次获得系统授权。") {
                if app.helperReady || app.helperStarting {
                    Action("关闭助手",nil,.destructive) { app.disableHelper() }
                } else {
                    Action("授权并待命","lock.open",.soft) { app.prepareHelper() }
                        .disabled(!app.mayGrant || app.access.restricted || app.state != .off)
                }
            }
            if app.state == .off && !app.helperReady && !app.helperStarting {
                Toggle("本次运行复用网络授权，断开后助手待命",isOn:Binding(get:{ app.access.reuseHelper },set:{ reuse in
                    if reuse { app.access.reuseHelper = true;app.saveAccess() }
                    else { app.disableHelper() }
                })).disabled(!app.mayGrant || app.access.restricted)
            }
            Hairline()
            HStack {
                Text("接线后自动").fontWeight(.medium)
                Picker("重连方式",selection:Binding(get:{current},set:{ choice in
                    app.setAutoNetwork(host:choice == "host",gateway:choice.isEmpty || choice == "host" ? nil:choice)
                })) {
                    Text("保持手动").tag("")
                    Text("向已授权设备共享本机网络").tag("host").disabled(app.internetPeers.isEmpty)
                    ForEach(app.trusted.keys.sorted(),id:\.self) { id in
                        Text("使用 \(app.displayName(id)) · \(id.prefix(6)) 上网").tag(id)
                    }
                }.labelsHidden().frame(maxWidth:310)
                    .disabled(app.access.restricted || !app.mayGrant || app.state.busy || app.state != .off && !app.helperReady)
                Spacer()
                if app.autoNetworkPaused {
                    LinkButton("恢复自动重连","play.fill") { app.autoNetworkPaused = false;app.resumeNetworkIfNeeded() }
                }
            }
            Hint(text:"自动重连需要助手待命。主机只服务已获网络授权的设备，接收端只连接选定指纹。手动断开会暂停自动重连。",icon:"lock.shield")
        }
    }
}
