import SwiftUI
import AppKit
import BridgeCore

struct DeveloperScreen:View {
    @EnvironmentObject var app: AppState
    @ViewLocal private var name = ""
    @ViewLocal private var port = "5173"
    @ViewLocal private var peerID = ""
    var valid:Bool {
        app.mayGrant && !app.access.restricted && !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        (1024...65535).contains(Int(port) ?? 0) && app.studioPeers.contains { $0.id == peerID }
    }
    var available:[WebPreview] { app.desk.web.filter { !$0.publishing } }
    var published:[WebPreview] { app.desk.web.filter(\.publishing) }
    var body:some View {
        Card(gap:16) {
            HStack {
                SmallIcon(symbol:"chevron.left.forwardslash.chevron.right",color:.iris)
                VStack(alignment:.leading,spacing:4) {
                    Text("把本机的开发网页交给另一台 Mac 预览").font(.system(size:16,weight:.semibold))
                    Text("只需在本机启动 HTTP 开发服务器，例如 Vite 或 Next.js。").foregroundStyle(Color.muted)
                }
                Spacer()
                Tag(title:"指定设备 · 加密连接",color:.iris)
            }
            HStack(spacing:14) {
                TextField("服务名称，如「官网预览」",text:$name).textFieldStyle(.roundedBorder).controlSize(.large)
                HStack(spacing:6) {
                    Text("http://127.0.0.1").font(.system(size:13,design:.monospaced)).foregroundStyle(Color.muted)
                    TextField("端口",text:$port).textFieldStyle(.roundedBorder).controlSize(.large).frame(width:85)
                }
                Menu("常用端口") {
                    ForEach([3000,4173,5173,8000,8080,8888],id:\.self) { n in
                        Button(String(n)) { port = String(n) }
                    }
                }.fixedSize()
            }
            HStack {
                Picker("发布给",selection:$peerID) {
                    Text(app.studioPeers.isEmpty ? "等待已配对的 Mac" : "选择设备").tag("")
                    ForEach(app.studioPeers) { peer in Text(peer.name).tag(peer.id) }
                }.frame(maxWidth:310)
                Spacer()
                Action("发布预览","paperplane.fill",.primary) { present() }.disabled(!valid)
            }
            Hint(text:"对方将能访问这个端口上的网页和 API，包括写操作。只分享可信的开发站点，避免开放敏感管理页面。",icon:"lock.shield")
        }.onChange(of:app.studioPeers.map(\.id)) { _,ids in if !ids.contains(peerID) { peerID = "" } }
        if !published.isEmpty {
            Card {
                SectionHeading(title:"本机已发布",count:published.count) { EmptyView() }
                ForEach(published) { preview in ServiceRow(offer:preview) }
            }
        }
        Card {
            SectionHeading(title:"来自其他设备",count:available.count) { EmptyView() }
            if available.isEmpty {
                DescriptionRow(icon:"safari",color:.bridgeBlue,title:"在这台 Mac 上查看网页",
                    caption:"另一台 Mac 发布后，在这里开启本机入口。通过浏览器就能预览，也可以复制地址给本机的开发工具。") {
                    if app.studioPeers.isEmpty { Action("去连接","arrow.right",.soft) { app.section = .overview } }
                }
            } else { ForEach(available) { preview in ServiceRow(offer:preview) } }
        }
        Hint(text:"仅支持 HTTP 本地服务和同连接 WebSocket 升级。使用固定地址、HTTPS 或严格来源策略的站点可能不兼容。断开会关闭连接。若记住端口，重连后会重新开放该端口上的服务。",icon:"info.circle")
    }
    func present() {
        guard valid,let number = Int(port) else { return }
        guard !published.contains(where:{ $0.peer == peerID && Int($0.sourcePort) == number }) else {
            app.tell("已经向该设备发布了这个端口");return
        }
        let alert = NSAlert()
        alert.messageText = "向 \(app.displayName(peerID)) 开放端口 \(number)？"
        alert.informativeText = "来自该设备的请求会以本机身份访问 http://127.0.0.1:\(number)，可以调用此服务的全部功能。记住端口后，今后占用该端口的其他服务也会对这台设备开放。"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "记住此端口，重连后自动开放（替换此设备的上个端口）"
        let generation = app.accessGeneration,id = peerID
        alert.addButton(withTitle:"确认发布");alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn,generation == app.accessGeneration,valid,id == peerID else { return }
        if alert.suppressionButton?.state == .on {
            app.rememberSite(.init(name:name,port:number),for:id)
        } else { app.mesh?.publishWeb(name:name,port:number,to:id) }
    }
}

private struct ServiceRow:View {
    @EnvironmentObject var app:AppState
    let offer:WebPreview
    var body:some View {
        HStack(spacing:12) {
            SmallIcon(symbol:offer.publishing ? "arrow.up.right.square":"globe",color:.iris)
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Text(offer.name).lineLimit(1).fontWeight(.semibold)
                    Tag(title:"\(offer.clients) 条连接",color:offer.clients > 0 ? .sea:.muted)
                }
                Text((offer.publishing ? "发布给 " : "来自 ")+app.displayName(offer.peer)+" · 端口 \(offer.sourcePort)").font(.caption).lineLimit(1).foregroundStyle(Color.muted)
                if let text = offer.address { Text(text).font(.system(size:12,design:.monospaced)).textSelection(.enabled) }
            }
            Spacer()
            if offer.publishing {
                if app.access.policy(offer.peer).website?.port == Int(offer.sourcePort) {
                    Action("停止并撤销","stop.fill",.destructive) { app.rememberSite(nil,for:offer.peer) }
                } else { Action("停止发布","stop.fill",.destructive) { app.mesh?.disconnectWeb(offer.id) } }
            }
            else if let text = offer.address,let url = URL(string:text) {
                LinkButton("复制地址") { app.copy(text) }
                Action("浏览器打开","safari",.soft) { NSWorkspace.shared.open(url) }
                Action("关闭") { app.mesh?.disconnectWeb(offer.id) }
            } else { Action("开启入口","link",.soft) { app.mesh?.connectWeb(offer.id) } }
        }
    }
}
