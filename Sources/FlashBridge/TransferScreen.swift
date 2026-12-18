import SwiftUI
import BridgeCore

struct TransferScreen: View {
    @EnvironmentObject var app: AppState
    @ViewLocal private var over = false
    @ViewLocal private var group = false
    private var items: [TransferInfo] { app.transfers.filter { !$0.test } }
    var body: some View {
        HStack(spacing:12) {
            Text("发送到").fontWeight(.medium)
            TargetPicker()
            if app.paired.count > 1 {
                LinkButton("多台发送","person.2.fill") { group = true }
                    .sheet(isPresented:$group) { GroupSend().environmentObject(app) }
            }
            Spacer()
            LinkButton("打开收件箱","folder") { app.openInbox() }
        }
        if !app.fileOffers.isEmpty {
            Card {
                SectionHeading(title:"待接收",count:app.fileOffers.count) {
                    if app.fileOffers.count > 1 {
                        Action("全部接收","arrow.down",.soft) {
                            for item in app.fileOffers { app.mesh?.accept(item.id,directory:app.receiveDirectory) }
                        }
                    }
                }
                ForEach(app.fileOffers) { item in FileRow(item:item) }
            }
        }
        HStack(spacing:14) {
            VStack(spacing:10) {
                Image(systemName:"folder.badge.plus").font(.system(size:33,weight:.regular)).foregroundStyle(Color.accentInk)
                Text("拖入文件或文件夹").font(.system(size:15,weight:.semibold))
                Text(app.selected == nil ? "请先在连接概览中配对" : "文件夹会自动打包成 ZIP").foregroundStyle(Color.muted).font(.system(size:12.5))
                Action(app.selected == nil ? "查看设备" : "选择文件",app.selected == nil ? "laptopcomputer" : "plus",.soft) {
                    if app.selected == nil { app.section = .overview } else { app.pickFiles() }
                }.padding(.top,4)
            }.frame(maxWidth:.infinity,minHeight:200)
            .background(Color.bridgeBlue.opacity(over ? 0.14 : 0.046),in:RoundedRectangle(cornerRadius:16))
            .overlay { RoundedRectangle(cornerRadius:16).strokeBorder(Color.bridgeBlue.opacity(over ? 1 : 0.37),style:StrokeStyle(lineWidth:1.45,dash:[6,5])) }
            .dropDestination(for:URL.self) { items,_ in
                guard let target = app.selected else { app.tell("请先选择目标设备",warning:true); return false }
                app.sendFiles(items,to:target.id); return true
            } isTargeted: { over = $0 }
            Card(gap:10,padding:15) {
                HStack {
                    Image(systemName:"doc.on.clipboard").foregroundStyle(Color.iris)
                    Text("文字与剪贴板").font(.system(size:14.5,weight:.semibold))
                    Spacer()
                    LinkButton("粘贴","doc.on.clipboard") { app.paste() }
                }
                ZStack(alignment:.topLeading) {
                    TextEditor(text:$app.draft).font(.system(size:13)).scrollContentBackground(.hidden)
                        .padding(5).background(Color.inset,in:RoundedRectangle(cornerRadius:9))
                    if app.draft.isEmpty { Text("输入文字，或粘贴图片、文件…").foregroundStyle(Color.muted).padding(10).allowsHitTesting(false) }
                }.frame(height:94)
                HStack {
                    Text("\(Format.bytes(Int64(app.draft.utf8.count))) / 32 KB").font(.caption).foregroundStyle(Color.muted)
                    Spacer()
                    Action("发送文字","paperplane.fill",.primary) { app.sendDraft() }
                        .disabled(app.draft.isEmpty || app.selected == nil)
                }
            }
        }
        if app.pendingArchives > 0 {
            HStack { ProgressView().controlSize(.small); Text("正在压缩 \(app.pendingArchives) 个文件夹…") }
        }
        FoldersView()
        if !app.messages.isEmpty {
            Card {
                SectionHeading(title:"文字记录",count:app.messages.count) {
                    LinkButton("清空文字") { app.messages.removeAll() }
                }
                ForEach(app.messages) { message in
                    VStack(alignment:.leading,spacing:6) {
                        HStack {
                            Text((message.incoming ? "来自 " : "发给 ") + app.displayName(message.peer))
                            Text(message.time,style:.time)
                            Spacer()
                            LinkButton("复制","doc.on.doc") { app.copy(message.text) }
                        }.font(.caption).foregroundStyle(Color.muted)
                        ScrollView {
                            Text(message.text).textSelection(.enabled).lineSpacing(3).frame(maxWidth:.infinity,alignment:.leading)
                        }.frame(maxHeight:100)
                    }.padding(11).background(Color.inset,in:RoundedRectangle(cornerRadius:10))
                }
            }
        }
        Card {
            SectionHeading(title:"传输记录") {
                if items.contains(where: { $0.status.finished }) {
                    LinkButton("清除已结束") { app.transfers.removeAll { !$0.test && $0.status.finished } }
                }
            }
            if items.isEmpty {
                Hint(text:"暂无文件传输。接收后会自动校验 SHA-256，同名文件另存为副本。",icon:"checkmark.shield")
            }
            ForEach(items.filter { !($0.incoming && $0.status == .waiting) }) { item in FileRow(item:item) }
        }
        Card {
            DescriptionRow(icon:"rectangle.connected.to.line.below",color:.iris,title:"访问对方的文件夹或屏幕",
                           caption:"需先在对方的「系统设置 → 通用 → 共享」中开启对应服务，并使用对方允许的账户。") {
                if let peer = app.selected {
                    HStack {
                        Action("共享文件夹","folder") { app.openShare(peer,screen:false) }
                        Action("屏幕共享","display") { app.openShare(peer,screen:true) }
                    }
                } else {
                    Action("本机共享设置","arrow.up.right") { app.systemSettings("sharing") }
                }
            }
        }
    }
}

struct TargetPicker: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        if app.paired.isEmpty { Text("暂无配对设备").foregroundStyle(Color.muted) }
        else {
            Picker("目标 Mac",selection:$app.selection) {
                ForEach(app.paired) { peer in Text(peer.name).tag(peer.id) }
            }.labelsHidden().frame(width:195).controlSize(.large)
        }
    }
}

struct FileRow: View {
    let item: TransferInfo
    @EnvironmentObject var app: AppState
    var body: some View {
        HStack(spacing:12) {
            SmallIcon(symbol:item.test ? "speedometer" : (item.incoming ? "arrow.down.doc.fill" : "arrow.up.doc.fill"),
                      color:item.test ? .iris : (item.incoming ? .sea : .bridgeBlue))
            VStack(alignment:.leading,spacing:5) {
                Text(item.name).font(.system(size:13.5,weight:.medium)).lineLimit(1).truncationMode(.middle).help(item.name)
                HStack(spacing:6) {
                    Text(app.displayName(item.peerID)).lineLimit(1)
                    Text("·")
                    Text(Format.bytes(item.size))
                    if item.bytesPerSecond > 0 { Text("·"); Text(item.test ? Format.link(item.bytesPerSecond) : Format.rate(item.bytesPerSecond)).monospacedDigit() }
                    Text("·")
                    Text(item.status.label).foregroundStyle(item.status == .complete ? Color.sea : Color.muted).lineLimit(1).help(item.status.label)
                }.font(.system(size:12)).foregroundStyle(Color.muted)
                if [.active,.paused,.interrupted,.queued].contains(item.status) {
                    HStack {
                        ProgressView(value:item.progress).controlSize(.small)
                        Text("\(Format.bytes(item.bytes)) · \(Int(item.progress*100))%").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
                    }
                    if item.status == .paused || item.status == .interrupted {
                        Text("请保持两端应用运行，退出后进度会丢失。").font(.caption).foregroundStyle(Color.muted)
                    } else if item.resumeOffset > 0 {
                        Text("已从 \(Format.bytes(item.resumeOffset)) 继续").font(.caption).foregroundStyle(Color.sea)
                    }
                }
            }
            Spacer()
            if item.status == .waiting && item.incoming {
                Action("拒绝") { app.mesh?.cancel(item.id) }
                if !app.access.permits(.receive,from:item.peerID) && !app.access.restricted {
                    LinkButton("始终接收") { app.setRight(.receive,enabled:true,for:item.peerID) }
                        .disabled(!app.mayGrant)
                        .help("接收来自此 Mac 的全部待收文件，并记住今后的自动收件授权")
                }
                Action("接收","arrow.down",.primary) { app.mesh?.accept(item.id,directory:app.receiveDirectory) }
            } else if !item.status.finished {
                if item.resumable && [.active,.queued].contains(item.status) {
                    Action("暂停","pause.fill") { app.mesh?.pauseFile(item.id) }
                } else if item.resumable && [.paused,.interrupted].contains(item.status) {
                    Action("继续","play.fill",.soft) { app.mesh?.resumeFile(item.id) }
                        .disabled(!app.paired.contains { $0.id == item.peerID })
                }
                Button { app.mesh?.cancel(item.id) } label:{ Image(systemName:"xmark.circle").font(.title3) }.buttonStyle(.plain).help("取消")
            } else if item.status == .complete && !item.test {
                if let digest = item.digest {
                    Button { app.copy(digest,message:"已复制 SHA-256") } label:{
                        Image(systemName:"checkmark.shield.fill").foregroundStyle(Color.sea)
                    }.buttonStyle(.plain).help("复制 SHA-256")
                }
                if let url = item.url, item.incoming {
                    LinkButton("显示","folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }
    }
}


private struct GroupSend:View {
    @EnvironmentObject var app:AppState
    @Environment(\.dismiss) var dismiss
    @ViewLocal var ids = Set<String>()
    @ViewLocal var files = [URL]()
    @ViewLocal var value = ""
    @ViewLocal var mode = 0
    var valid: Bool {
        guard ids.count >= 2, ids.isSubset(of:Set(app.paired.map(\.id))) else { return false }
        if mode == 0 { return !files.isEmpty && files.count*ids.count + app.activeTransfers.count + app.pendingArchives <= 30 }
        return !value.isEmpty && value.utf8.count <= 32768
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            SectionHeading(title:"多台发送",count:ids.count) {
                LinkButton("选中当前全部") { ids = Set(app.paired.map(\.id)) }
            }
            ForEach(app.paired) { peer in
                HStack {
                    Toggle(peer.name,isOn:Binding(get:{ids.contains(peer.id)},set:{ enabled in
                        if enabled { ids.insert(peer.id) } else { ids.remove(peer.id) }
                    })).lineLimit(1)
                    Spacer()
                    Text(peer.id.prefix(10).uppercased()).font(.caption.monospaced()).foregroundStyle(Color.muted)
                }
            }
            Hairline()
            Picker("内容",selection:$mode) { Text("文件或文件夹").tag(0); Text("文字").tag(1) }.pickerStyle(.segmented).labelsHidden()
            if mode == 0 {
                HStack {
                    Action("添加文件","plus",.soft) {
                        let panel = NSOpenPanel();panel.allowsMultipleSelection = true
                        panel.canChooseDirectories = true;panel.canChooseFiles = true
                        panel.begin { result in if result == .OK { files.append(contentsOf:panel.urls) } }
                    }
                    Text("共 \(files.count) 项").foregroundStyle(Color.muted)
                    Spacer()
                    LinkButton("清空") { files = [] }
                }
                if !files.isEmpty {
                    ScrollView {
                        VStack(alignment:.leading,spacing:4) {
                            ForEach(files.indices,id:\.self) { i in Text(Format.compact(files[i])).lineLimit(1).truncationMode(.middle) }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(maxHeight:108)
                }
                Hint(text:"请至少选择两台设备，任务总数最多 30 项。文件夹只打包一次，各设备可独立确认、暂停和继续。")
            } else {
                TextEditor(text:$value).frame(height:112).padding(6).background(Color.inset,in:RoundedRectangle(cornerRadius:10))
                Hint(text:"请至少选择两台设备。文字将直接送达所选设备，每条最多 32 KB。")
            }
            HStack {
                Spacer()
                Action("取消") { dismiss() }
                Action("发送给 \(ids.count) 台 Mac","paperplane.fill",.primary) {
                    if mode == 0 { app.sendGroup(files,to:Array(ids)) }
                    else {
                        for id in ids {
                            app.mesh?.sendText(value,to:id)
                            app.addMessage(.init(peer:id,text:value,incoming:false))
                        }
                    }
                    dismiss()
                }.disabled(!valid)
            }
        }.padding(26).frame(width:495).onExitCommand { dismiss() }
        .onChange(of:app.paired.map(\.id)) { _,list in ids.formIntersection(list) }
    }
}
