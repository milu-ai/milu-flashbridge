import SwiftUI
import BridgeCore

struct PortsScreen: View {
    @EnvironmentObject var app: AppState
    private var tests: [TransferInfo] { app.transfers.filter(\.test) }
    var body: some View {
        Card {
            SectionHeading(title:"端口与外设",count:app.ports.count) {
                LinkButton(app.loadingPorts ? "读取中…" : "刷新","arrow.clockwise") { app.refreshPorts() }
            }
            if app.ports.isEmpty { Hint(text:app.portError ?? "尚未读到雷雳端口，稍后可刷新系统报告。") }
            ForEach(app.ports) { port in
                if port.id != app.ports.first?.id { Hairline() }
                HStack(spacing:13) {
                    PortGlyph(connected:port.connected)
                    VStack(alignment:.leading,spacing:5) {
                        Text("雷雳端口 \(port.number)").font(.system(size:14,weight:.semibold))
                        Text(port.connected ? (port.devices.isEmpty ? "系统检测到连接" : port.devices.joined(separator:" → ")) : "未检测到雷雳设备")
                            .foregroundStyle(Color.muted).font(.system(size:12.5)).textSelection(.enabled)
                    }
                    Spacer()
                    Text("最高 \(port.capacity)").font(.system(size:13,weight:.medium,design:.rounded))
                    Tag(title:port.connected ? "已连接" : "空闲",color:port.connected ? .sea : .muted)
                }
            }
            Hint(text:"编号与链路上限来自系统报告。普通 USB 设备或充电线可能不会显示在这里。")
        }
        Card(gap:12) {
            SectionHeading(title:"网桥实时流量") {
                Text("过去 60 秒").foregroundStyle(Color.muted).font(.caption)
            }
            HStack(spacing:18) {
                speed("接收",.bridgeBlue,app.currentRate.received)
                speed("发送",.sea,app.currentRate.sent)
                Spacer()
                Text(app.machine.bridge?.name ?? "未连接").font(.system(size:12,design:.monospaced)).foregroundStyle(Color.muted)
            }
            TrafficGraph(samples:app.traffic).frame(height:94)
            HStack { Text("60 秒前"); Spacer(); Text("现在") }.font(.caption).foregroundStyle(Color.muted)
        }
        Card {
            DescriptionRow(icon:"speedometer",color:.iris,title:"端到端测速",caption:"发送 128 MiB 加密测试数据，接收端不保存文件。") {
                HStack {
                    TargetPicker()
                    Action("开始测速","play.fill",.primary) {
                        if let peer = app.selected { app.mesh?.benchmark(peer.id) }
                    }.disabled(app.selected == nil || tests.contains(where:{!$0.status.finished}))
                }
            }
            ForEach(tests.prefix(4)) { item in
                Hairline()
                FileRow(item:item)
            }
            if tests.isEmpty { Hint(text:"结果包含应用层加密和系统开销，实际速率会低于接口上限。") }
        }
        DriveCard()
        Card {
            SectionHeading(title:"网桥详情") {
                LinkButton("网络设置","arrow.up.right") { app.systemSettings("network") }
            }
            KeyValue(key:"网络接口",value:app.machine.bridge?.name ?? "未找到",mono:true)
            KeyValue(key:"网桥成员",value:app.machine.bridge?.members.joined(separator:"  ·  ") ?? "—",mono:true)
            KeyValue(key:"IPv4",value:app.machine.bridge?.ipv4.joined(separator:"  ·  ").nilIfBlank ?? "未分配",mono:true)
            KeyValue(key:"IPv6 链路本地地址",value:app.machine.bridge?.linkLocal.nilIfBlank ?? "未分配",mono:true)
        }
    }
    private func speed(_ title:String,_ color:Color,_ value:Double) -> some View {
        HStack(spacing:6) {
            Dot(color:color)
            Text(title).font(.system(size:12)).foregroundStyle(Color.muted)
            Text(Format.rate(value)).font(.system(size:16,weight:.semibold,design:.rounded)).monospacedDigit()
        }
    }
}
extension String { var nilIfBlank: String? { isEmpty ? nil : self } }

private struct TrafficGraph: View {
    let samples: [Rates]
    var body: some View {
        Canvas { ctx,size in
            for i in 0...4 {
                let y = CGFloat(i) * size.height / 4
                var rule = Path()
                rule.move(to:CGPoint(x:0,y:y)); rule.addLine(to:CGPoint(x:size.width,y:y))
                ctx.stroke(rule,with:.color(Color.muted.opacity(0.23)),style:StrokeStyle(lineWidth:0.7,dash:[3,4]))
            }
            let peak = max(1,samples.map { max($0.received,$0.sent) }.max() ?? 0)
            if samples.isEmpty { return }
            for receive in [true,false] {
                var path = Path()
                for (i,sample) in samples.enumerated() {
                    let point = CGPoint(x:size.width*CGFloat(60-samples.count+i)/59,
                                        y:size.height-1-(size.height-6)*CGFloat((receive ? sample.received : sample.sent)/peak))
                    if i == 0 { path.move(to:point) } else { path.addLine(to:point) }
                }
                let color = receive ? Color.bridgeBlue : Color.sea
                ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:1.8,lineCap:.round,lineJoin:.round))
                path.addLine(to:CGPoint(x:size.width,y:size.height))
                path.addLine(to:CGPoint(x:size.width*CGFloat(60-samples.count)/59,y:size.height))
                path.closeSubpath()
                ctx.fill(path,with:.linearGradient(Gradient(colors:[color.opacity(0.17),color.opacity(0.012)]),
                                                    startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
            }
        }
    }
}

struct Diagnostics: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        Card(gap:16) {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text("本机连接检查").font(.system(size:17,weight:.semibold))
                    if let check = app.lastCheck { Text("检查时间 \(check.formatted(date:.omitted,time:.standard))").foregroundStyle(Color.muted) }
                    else { Text("读取链路和接口状态，无需管理员权限。").foregroundStyle(Color.muted) }
                }
                Spacer()
                Action("复制摘要","doc.on.doc") { app.copyReport() }
                Action(app.diagnosticRunning ? "检查中…" : "重新检查","arrow.clockwise",.primary) {
                    app.diagnosticRunning = true; app.rescan()
                }.disabled(app.diagnosticRunning)
            }
            Hairline()
            check(!app.ports.isEmpty,"雷雳硬件","检测到 \(app.ports.count) 个雷雳端口","未读到系统报告，请前往「系统信息 → 雷雳 / USB4」核对。")
            check(app.machine.bridge != nil,"雷雳网桥",app.machine.bridge?.name ?? "","在「网络」中添加雷雳网桥服务，并将 IPv4 设为 DHCP。")
            check(app.machine.bridge?.active == true,"物理链路","链路已启用","使用雷雳 3、4 或 5 数据线直连两台已解锁的 Mac，两端允许配件连接。")
            check(app.machine.bridge?.ready == true,"链路本地地址","IPv6 链路可用","确保网桥的 IPv6 配置为自动，等待几秒钟后重新检查。")
            check(app.address != nil,"设备发现",app.autoDiscover ? "自动发现已开启" : "已开启手动连接",
                  app.paused ? "请先恢复连接。" : "请允许麋鹿闪桥访问本地网络，并允许防火墙接收入站连接。")
            check(!app.paired.isEmpty,"身份验证","已与 \(app.paired.count) 台 Mac 建立加密会话","两端都打开麋鹿闪桥并确认相同的配对码。未自动发现时试用手动连接。")
            check(app.machine.canHost && !app.machine.dns.isEmpty,"本机共享条件","已检测到 \(app.uplink) 和 IPv4 DNS",
                  app.machine.hasVPN ? "默认出口由 VPN 管理，麋鹿闪桥不会主动覆盖。" : "需要有效的 Wi-Fi 或以太网出口及 IPv4 DNS。仅接收网络或传文件时不需要。")
        }
        HStack {
            Action("网络设置","network") { app.systemSettings("network") }
            Action("本地网络权限","hand.raised") { app.systemSettings("privacy") }
            Action("防火墙","shield") { app.systemSettings("firewall") }
            Spacer()
            LinkButton("手动连接","arrow.right") { app.panel = .manual }
        }
        Card(gap:10) {
            SectionHeading(title:"本次运行记录") {
                LinkButton("清空") { app.events.removeAll() }
            }
            if app.events.isEmpty { Hint(text:"暂无事件") }
            ForEach(app.events) { event in
                HStack(alignment:.firstTextBaseline,spacing:12) {
                    Text(event.time,format:.dateTime.hour().minute().second()).font(.system(size:12,design:.monospaced)).foregroundStyle(Color.muted)
                    Text(event.message).foregroundStyle(event.warning ? Color.ochre : Color.ink).textSelection(.enabled)
                }
            }
        }
    }
    private func check(_ ok:Bool,_ name:String,_ good:String,_ issue:String) -> some View {
        HStack(alignment:.top,spacing:11) {
            Image(systemName:ok ? "checkmark.circle.fill" : "minus.circle").foregroundStyle(ok ? Color.sea : Color.ochre)
                .font(.system(size:16))
            Text(name).fontWeight(.medium).frame(width:110,alignment:.leading)
            Text(ok ? good : issue).foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true).lineSpacing(2)
            Spacer()
        }
    }
}

private struct DriveCard:View {
    @EnvironmentObject var app: AppState
    var reference:TransferInfo? { app.transfers.first { $0.test && $0.status == .complete && $0.bytesPerSecond > 0 } }
    var body:some View {
        Card {
            DescriptionRow(icon:"externaldrive",color:.sea,title:"本机与雷雳硬盘测速",caption:"选一个可写目录，顺序写入并读回 128 MiB，逐块校验。测试完成后自动释放空间。") {
                if let task = app.desk.drive { Action("停止","stop.fill") { task.cancel() } }
                else { Action("选目录测速","folder",.soft) { app.chooseFolder("测量所选目录所在磁盘的速度") { app.measureDrive($0) } } }
            }
            if app.desk.drive != nil {
                HStack {
                    Text(app.desk.driveProgress < 0.5 ? "正在写入" : "读取并校验").font(.caption)
                    ProgressView(value:app.desk.driveProgress).progressViewStyle(.linear)
                }
            }
            ForEach(app.desk.drives.prefix(4)) { result in
                Hairline()
                HStack {
                    Text(result.volume).lineLimit(1).fontWeight(.semibold).help(Format.compact(result.folder))
                    Text(result.when,style:.time).font(.caption).foregroundStyle(Color.muted)
                    Spacer()
                    Tag(title:"写入 "+Format.rate(result.write),color:.sea)
                    Tag(title:"读取 "+Format.rate(result.read),color:.bridgeBlue)
                    if !result.noCache { Tag(title:"含系统缓存",color:.ochre) }
                }
            }
            if let last = app.desk.drives.first {
                if let test = reference {
                    let disk = test.incoming ? last.write : last.read
                    let operation = test.incoming ? "写入" : "读取"
                    Hint(text:"最近与 \(app.displayName(test.peerID)) 的链路实测 \(Format.rate(test.bytesPerSecond))。"
                         + (disk < test.bytesPerSecond ? "所选盘的\(operation)可能限制这个方向的传输。" : "所选盘的\(operation)速度高于这次链路实测值。")
                         + "小文件、缓存和另一端磁盘也会影响实际速度。")
                } else { Hint(text:"读取数据包含校验开销，速度会受缓存和系统负载影响。完成一次链路测速可对比瓶颈。") }
            }
        }
    }
}

extension AppState {
    func measureDrive(_ url:URL) {
        guard desk.drive == nil else { return }
        let task = DriveCheck(); desk.drive = task; desk.driveProgress = 0;updatePower()
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = Result { try task.measure(url) { value in DispatchQueue.main.async { self?.desk.driveProgress = value } } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.desk.drive = nil;self.updatePower()
                switch result {
                case .success(let data):
                    self.desk.drives.insert(data,at:0)
                    self.desk.drives = Array(self.desk.drives.prefix(4))
                    self.tell("读写测速完成，数据校验通过")
                case .failure(let error): self.tell(error.localizedDescription,warning:true)
                }
            }
        }
    }
}
