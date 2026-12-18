import SwiftUI
import BridgeCore

struct FoldersView: View {
    @EnvironmentObject var app: AppState
    @ViewLocal private var filter = ""
    var body: some View {
        Card(gap:13) {
            if let peer = app.selected {
                let name = app.publishedFolders[peer.id]
                DescriptionRow(icon:"folder.badge.person.crop",color:.sea,title:name == nil ? "只读共享文件夹" : "正在共享「\(name!)」",
                               caption:name == nil ? "仅向 \(peer.name) 开放所选目录，可选仅本次或重连后自动恢复。" : app.access.policy(peer.id).folder == nil ? "仅本次共享，断线自动关闭。" : "已记住此目录。重连时只向 \(peer.name) 开放只读访问。") {
                    if name == nil {
                        Action("选择文件夹","folder.badge.plus",.soft) { offer(to:peer) }.disabled(app.access.restricted || !app.mayGrant)
                    } else {
                        Action(app.access.policy(peer.id).folder == nil ? "停止共享":"停止并撤销","stop.fill",.destructive) {
                            if app.access.policy(peer.id).folder != nil { app.rememberFolder(nil,for:peer.id) }
                            else { app.mesh?.endFolderShare(peer.id) }
                        }
                    }
                }
            } else {
                DescriptionRow(icon:"folder.badge.person.crop",color:.sea,title:"只读共享文件夹",
                               caption:"与另一台 Mac 配对后，可选一个文件夹供对方只读浏览、按需下载。断线自动关闭。") {
                    LinkButton("去配对","chevron.right") { app.section = .overview }
                }
            }
            if let peer = app.selected, let page = app.sharedWithMe[peer.id] {
                Hairline()
                HStack {
                    Text("来自 \(peer.name)").font(.system(size:14,weight:.semibold))
                    Tag(title:"只读")
                    Spacer()
                    TextField("搜索本页",text:$filter).textFieldStyle(.roundedBorder).frame(width:150)
                    LinkButton("刷新","arrow.clockwise") { app.mesh?.browse(peer.id,path:page.path,offset:page.offset) }
                }
                HStack {
                    if !page.path.isEmpty {
                        LinkButton("上一级","arrow.up") { app.mesh?.browse(peer.id,path:Array(page.path.dropLast())) }
                    }
                    Text(([page.title]+page.path).joined(separator:"  /  ")).font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.middle)
                }
                let entries = page.entries.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
                if entries.isEmpty {
                    Hint(text:filter.isEmpty ? "此目录没有可共享的文件" : "本页没有匹配的文件")
                }
                LazyVStack(alignment:.leading,spacing:3) {
                    ForEach(entries) { entry in
                        HStack(spacing:10) {
                            Image(systemName:entry.directory ? "folder.fill" : "doc").foregroundStyle(entry.directory ? Color.accentInk : Color.muted)
                                .frame(width:22)
                            Text(entry.name).lineLimit(1).truncationMode(.middle).help(entry.name)
                            Spacer()
                            if entry.directory {
                                LinkButton("打开","chevron.right") { app.mesh?.browse(peer.id,path:page.path+[entry.name]) }
                            } else {
                                Text(Format.bytes(entry.bytes)).foregroundStyle(Color.muted).font(.caption)
                                LinkButton("存入收件箱","arrow.down") {
                                    app.mesh?.download(entry.name,from:peer.id,directory:app.receiveDirectory)
                                }
                            }
                        }.padding(.horizontal,10).frame(height:34).background(Color.inset,in:RoundedRectangle(cornerRadius:7))
                    }
                }
                if page.offset > 0 || page.hasMore {
                    HStack {
                        LinkButton("上一页") { app.mesh?.browse(peer.id,path:page.path,offset:max(0,page.offset-FolderPage.pageSize)) }
                            .disabled(page.offset == 0)
                        Text("第 \(page.offset/FolderPage.pageSize + 1) 页").font(.caption)
                        LinkButton("下一页") { app.mesh?.browse(peer.id,path:page.path,offset:page.offset+FolderPage.pageSize) }
                            .disabled(!page.hasMore)
                    }
                }
            }
            ForEach(app.paired.filter { $0.id != app.selected?.id && (app.sharedWithMe[$0.id] != nil || app.publishedFolders[$0.id] != nil) }) { peer in
                LinkButton("查看与 \(peer.name) 共享的文件夹","arrow.right") { app.selection = peer.id }
            }
        }
        .onChange(of:app.selected?.id) { filter = "" }
        .onChange(of:app.selected.flatMap { app.sharedWithMe[$0.id]?.path }) { filter = "" }
    }

    private func offer(to peer: NearbyMac) {
        let panel = NSOpenPanel()
        panel.title = "只读共享给 \(peer.name)"
        panel.message = "对方将可以浏览和下载这个文件夹内的普通文件，包括子目录。请选择专用的共享文件夹。"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        let remember = NSButton(checkboxWithTitle:"记住此目录，每次重连自动恢复只读共享",target:nil,action:nil)
        remember.sizeToFit();panel.accessoryView = remember
        let generation = app.accessGeneration
        panel.prompt = "开始只读共享"
        panel.begin { response in
            guard response == .OK, let url = panel.url,generation == app.accessGeneration,
                  !app.access.restricted,app.mayGrant else { return }
            if remember.state == .on { app.rememberFolder(url,for:peer.id) }
            else {
                if app.access.policy(peer.id).folder != nil { app.rememberFolder(nil,for:peer.id) }
                app.mesh?.shareFolder(url,with:peer.id)
            }
        }
    }
}
