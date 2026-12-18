import Foundation
import Darwin

public struct SharedEntry: Codable, Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let directory: Bool
    public let bytes: Int64
}

public struct FolderPage: Codable, Equatable {
    public let shareID: UUID
    public let title: String
    public let path: [String]
    public let entries: [SharedEntry]
    public let offset: Int
    public let hasMore: Bool
    public static let pageSize = 60
}

/// Keep a handle to the selected directory rather than accepting remote paths.
/// Walk single components with openat(O_NOFOLLOW), including the final file.
final class ReadOnlyFolder {
    let id = UUID()
    let name: String
    private let root: Int32
    private let device: dev_t
    private static let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC

    init(url: URL, allowPrivateRoot: Bool = false, grant:DirectoryGrant? = nil) throws {
        guard url.isFileURL, url.standardizedFileURL.path != "/", allowPrivateRoot || !url.lastPathComponent.hasPrefix(".") else {
            throw BridgeError("请选择一个普通文件夹")
        }
        let descriptor = open(url.path,Self.flags | O_DIRECTORY)
        guard descriptor >= 0 else { throw BridgeError.system("无法打开所选文件夹") }
        var status = stat()
        guard fstat(descriptor,&status) == 0 else {
            Darwin.close(descriptor); throw BridgeError("无法读取所选文件夹")
        }
        if let grant, !grant.matches(status) {
            Darwin.close(descriptor);throw BridgeError("共享目录身份已变化，请重新选择并授权")
        }
        root = descriptor; device = status.st_dev
        name = TextSafety.label(url.lastPathComponent,limit:128)
    }
    deinit { Darwin.close(root) }

    private func walk(_ path: [String]) throws -> Int32 {
        guard path.count <= 32 else { throw BridgeError("文件夹层级过深") }
        var fd = openat(root,".",Self.flags | O_DIRECTORY)
        guard fd >= 0 else { throw BridgeError("共享目录已不可用") }
        do {
            for component in path {
                let name = try TextSafety.fileName(component)
                let next = openat(fd,name,Self.flags | O_DIRECTORY)
                guard next >= 0 else { throw BridgeError("找不到子目录或目录为链接") }
                Darwin.close(fd); fd = next
                var status = stat()
                guard fstat(fd,&status) == 0, status.st_dev == device, status.st_flags & UInt32(UF_HIDDEN) == 0 else { throw BridgeError("不允许跨卷访问") }
            }
            return fd
        } catch { Darwin.close(fd); throw error }
    }

    func listing(_ path:[String], offset:Int) throws -> FolderPage {
        guard (0...100_000).contains(offset) else { throw BridgeError("目录请求无效") }
        let fd = try walk(path)
        guard let directory = fdopendir(fd) else { Darwin.close(fd); throw BridgeError("无法读取文件夹") }
        defer { closedir(directory) }
        var entries = [SharedEntry]()
        var skipped = 0
        while let next = readdir(directory) {
            var row = next.pointee
            let length = Int(row.d_namlen)
            guard length > 0, length <= 240 else { continue }
            guard let raw = withUnsafeBytes(of:&row.d_name, { String(bytes:$0.prefix(length),encoding:.utf8) }),
                  let name = try? TextSafety.fileName(raw) else { continue }
            var status = stat()
            guard fstatat(fd,name,&status,AT_SYMLINK_NOFOLLOW) == 0, status.st_dev == device,
                  status.st_flags & UInt32(UF_HIDDEN) == 0 else { continue }
            let type = status.st_mode & S_IFMT
            guard type == S_IFDIR || (type == S_IFREG && status.st_nlink == 1) else { continue }
            if skipped < offset { skipped += 1; continue }
            entries.append(.init(name:name,directory:type==S_IFDIR,bytes:type==S_IFREG ? status.st_size:0))
            if entries.count > FolderPage.pageSize { break }
        }
        let more = entries.count > FolderPage.pageSize
        if more { entries.removeLast() }
        entries.sort { a,b in
            if a.directory != b.directory { return a.directory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return FolderPage(shareID:id,title:name,path:path,entries:entries,offset:offset,hasMore:more)
    }

    func openFile(_ path:[String]) throws -> (FileHandle, String, Int64) {
        guard let raw = path.last else { throw BridgeError("缺少文件名") }
        let file = try TextSafety.fileName(raw)
        let folder = try walk(Array(path.dropLast()))
        defer { Darwin.close(folder) }
        var before = stat()
        guard fstatat(folder,file,&before,AT_SYMLINK_NOFOLLOW) == 0,
              before.st_dev == device, before.st_mode & S_IFMT == S_IFREG,
              before.st_nlink == 1, before.st_flags & UInt32(UF_HIDDEN) == 0 else {
            throw BridgeError("该文件不可共享")
        }
        let fd = openat(folder,file,Self.flags)
        guard fd >= 0 else { throw BridgeError("此文件已移动或无权读取") }
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_dev == device, st.st_ino == before.st_ino,
              st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else {
            Darwin.close(fd); throw BridgeError("文件已更改，请刷新目录")
        }
        return (FileHandle(fileDescriptor:fd,closeOnDealloc:true),file,st.st_size)
    }
}

struct DownloadRequest {
    let peer: String
    let name: String
    let size: Int64
    let folder: URL
    let share: UUID
}

extension MeshNode {
    public func shareFolder(_ url: URL, with id: String, grant:DirectoryGrant? = nil) {
        queue.async { [self] in
            guard let peer = peers[id], peer.info.ready else { emit(.notice("请先完成配对")); return }
            let token = UUID()
            pendingShares[id] = token
            peer.directory.async {
                do {
                    let share = try ReadOnlyFolder(url:url,grant:grant)
                    let first = try share.listing([],offset:0)
                    self.queue.async {
                        guard self.peers[id] === peer, peer.info.ready, self.pendingShares[id] == token else { return }
                        self.closeFolder(id)
                        self.offeredFolders[id] = share
                        peer.send(Control(.folder, share.id,page:first))
                        self.emit(.publishing(id,share.name))
                    }
                } catch { self.queue.async { self.emit(.notice(error.localizedDescription)) } }
            }
        }
    }

    public func endFolderShare(_ id:String) { queue.async { self.closeFolder(id) } }
    func closeFolder(_ id: String) {
        pendingShares[id] = nil
        guard let share = offeredFolders.removeValue(forKey:id) else { return }
        peers[id]?.send(Control(.unshare,share.id))
        for flow in Array(flows.values) where flow.sourceFolder == share.id {
            cancelInternal(flow,reason:"文件夹已取消共享",notify:true)
        }
        emit(.publishing(id,nil))
    }
    func clearFolderState(_ id:String) {
        closeFolder(id)
        if visibleFolders.removeValue(forKey:id) != nil { emit(.listing(id,nil)) }
        downloads = downloads.filter { $0.value.peer != id }
    }
    public func browse(_ id:String, path:[String], offset:Int = 0) {
        queue.async { [self] in
            guard let peer = peers[id], peer.info.ready, let page = visibleFolders[id] else { return }
            peer.send(Control(.list,page.shareID,value:Int64(offset),details:path))
        }
    }

    public func download(_ name:String, from id:String, directory:URL) {
        queue.async { [self] in
            guard let peer = peers[id],peer.info.ready, let page = visibleFolders[id],
                  let item = page.entries.first(where:{ !$0.directory && $0.name == name }) else { return }
            guard downloads.count + flows.count < 30 else { emit(.notice("任务过多，请稍后再试")); return }
            let token = UUID()
            downloads[token] = DownloadRequest(peer:id,name:name,size:item.bytes,folder:directory,share:page.shareID)
            peer.send(Control(.fetch,token,text:page.shareID.uuidString,details:page.path + [name]))
            queue.asyncAfter(deadline:.now()+30) { [weak self] in
                guard let self else { return }
                if self.downloads.removeValue(forKey:token) != nil { self.emit(.notice("文件请求超时，请刷新目录")) }
            }
        }
    }

    func receiveFolder(_ command:Control, peer:Peer) throws {
        let id = peer.info.id
        guard let token = command.token else { throw BridgeError("共享编号无效") }
        switch command.kind {
        case .folder,.page:
            guard let page = command.page, page.shareID == token,
                  command.kind == .folder || visibleFolders[id]?.shareID == token,
                  page.path.count <= 32, page.entries.count <= FolderPage.pageSize, (0...100_000).contains(page.offset),
                  Set(page.entries.map(\.name)).count == page.entries.count,
                  page.entries.allSatisfy({ $0.bytes >= 0 && (try? TextSafety.fileName($0.name)) != nil }),
                  page.path.allSatisfy({ (try? TextSafety.fileName($0)) != nil }) else { return }
            visibleFolders[id] = page; emit(.listing(id,page))
        case .unshare:
            if visibleFolders[id]?.shareID == token {
                visibleFolders[id] = nil
                downloads = downloads.filter { $0.value.peer != id || $0.value.share != token }
                emit(.listing(id,nil))
            }
        case .list,.fetch:
            guard let folder = offeredFolders[id], let path = command.details,
                  command.kind == .list ? folder.id == token : folder.id.uuidString == command.text else {
                peer.send(Control(.folderError,token,text:"共享已结束")); return
            }
            guard peer.directoryWork < 8 else {
                peer.send(Control(.folderError,token,text:"正在处理其他文件请求，请稍后再试")); return
            }
            peer.directoryWork += 1
            let offset = Int(command.value ?? 0)
            peer.directory.async {
                defer { self.queue.async { peer.directoryWork -= 1 } }
                do {
                    if command.kind == .list {
                        let page = try folder.listing(path,offset:offset)
                        self.queue.async {
                            if self.offeredFolders[id] === folder { peer.send(Control(.page,token,page:page)) }
                        }
                    } else {
                        let (file,name,bytes) = try folder.openFile(path)
                        self.queue.async {
                            guard self.offeredFolders[id] === folder, self.flows[token] == nil, self.flows.count < 30 else {
                                peer.send(Control(.folderError,token,text:"无法发起传输")); return
                            }
                            let info = TransferInfo(id:token, peerID:id, name:name, size:bytes, incoming:false, test:false)
                            let flow = Transfer(info:info); flow.handle = file; flow.sourceFolder = folder.id
                            self.flows[token] = flow; self.emit(.transfer(info))
                            peer.send(Control(.offer,token,text:name,value:bytes))
                        }
                    }
                } catch { peer.send(Control(.folderError,token,text:error.localizedDescription)) }
            }
        case .folderError:
            if downloads[token]?.peer == id { downloads[token] = nil }
            emit(.notice(TextSafety.label(command.text ?? "目录读取失败")))
        default: throw BridgeError("未知的共享操作")
        }
    }
}
