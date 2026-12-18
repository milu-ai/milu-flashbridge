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
                Hint(text:app.paired.isEmpty ? "请先用带闪电标志的雷雳线接好两台 Mac，回到连接概览完成配对。" : "选择一台能上网的 Mac 作为共享主机，其他 Mac 在各自的麋鹿闪桥中点击「一键上网」。")
            } else {
                Hairline()
                HStack {
                    if app.state.busy { ProgressView().controlSize(.small) } else { Dot(color:.sea) }
                    Text(app.state.label).font(.system(size:14,weight:.semibold))
                    if let plan = app.plan {
                        Text(plan.address).font(.system(size:13,design:.monospaced)).foregroundStyle(Color.muted).textSelection(.enabled)
                    }
                    Spacer()
                    Action(hostMode ? "停止共享" : app.state.busy ? "取消" : "断开网络","stop.fill",.destructive) { app.endNetwork() }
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
                    Text("让已配对的 Mac 使用本机的 Wi-Fi 或以太网。共享期间请保持本机在线。")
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
                        Action("一键上网","bolt.fill",.primary,wide:true) { app.connectInternet() }.disabled(app.availableHosts.isEmpty)
                    }
                }
            }
            Hint(text:"两端开启时需管理员授权。仅在可信的有线环境使用。共享使用临时 IPv4 转发和 PF 规则，上网流量由各应用自行加密。",icon:"lock.shield")
        }
        if app.state == .sharing {
            Card {
                SectionHeading(title:"允许接入的设备",count:app.guests.count) {
                    Text("只允许已配对的 Mac").font(.caption).foregroundStyle(Color.muted)
                }
                if app.paired.isEmpty { Hint(text:"等待已配对的 Mac 连接") }
                ForEach(app.paired) { peer in
                    let blocked = app.excluded.contains(peer.id)
                    let address = app.grants[peer.id].map { (app.plan?.subnet ?? "") + String($0) } ?? ""
                    DescriptionRow(icon:"laptopcomputer",color:blocked ? .muted : .sea,title:peer.name,
                                   caption:blocked ? "已暂停此设备" : app.guests.contains(peer.id) ? "已接入 · \(address)" : app.grants[peer.id] == nil ? "等待对方申请" : "等待对方授权") {
                        Action(blocked ? "允许接入" : "暂停接入",nil,blocked ? .soft:.normal) {
                            if blocked { app.excluded.remove(peer.id) } else { app.revoke(peer.id) }
                        }
                    }
                }
            }
        }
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
