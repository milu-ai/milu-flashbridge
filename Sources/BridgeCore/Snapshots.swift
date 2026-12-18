import Foundation
import CryptoKit
import Darwin

public enum SnapshotPhase: Equatable {
    case scanning, comparing, copying, checking, finished, failed(String)
    public var complete:Bool {
        switch self { case .finished,.failed: return true; default:return false }
    }
    public var title:String {
        switch self {
        case .scanning:return "扫描并计算校验值"
        case .comparing:return "比对上次备份"
        case .copying:return "传输变更"
        case .checking:return "校验并提交"
        case .finished:return "备份完成"
        case .failed(let text):return text
        }
    }
}
public struct SnapshotInfo:Identifiable,Equatable {
    public let id:UUID
    public let origin:String
    public let destination:String
    public let title:String
    public var source:URL?
    public var output:URL?
    public var phase:SnapshotPhase = .scanning
    public var total = 0
    public var reused = 0
    public var skipped = 0
    public var completed = 0
    public var totalBytes:Int64 = 0
    public var sentBytes:Int64 = 0
    public var started = Date()
}
struct SnapshotEntry:Codable,Equatable {
    let path:[String]
    let size:Int64
    let sha:String
    var key:String { path.joined(separator:"/") }
    var valid:Bool {
        (1...32).contains(path.count) && key.utf8.count <= 1500 && size >= 0 && size <= 1_125_899_906_842_624 &&
        (sha.count == 64 && sha.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }) &&
        path.allSatisfy { (try? TextSafety.fileName($0)) != nil }
    }
}

struct SnapshotIndex:Codable {
    let entries:[SnapshotEntry]
    let skipped:Int
    static let limit = 100_000
    static let indexFile = ".flashbridge-index.json"
    static let ignored:Set<String> = ["node_modules","DerivedData","__pycache__","venv","Pods"]
    var bytes:Int64 { entries.reduce(0){ $0+$1.size } }

    func validate() throws {
        var sum:Int64 = 0, names = Set<String>()
        guard entries.count <= Self.limit,skipped >= 0 else { throw BridgeError("备份项目数超限") }
        for entry in entries {
            guard entry.valid, names.insert(entry.key.precomposedStringWithCanonicalMapping.lowercased()).inserted
                else { throw BridgeError("目录包含不安全路径或重名项目") }
            sum += entry.size
            if sum > 1_125_899_906_842_624 { throw BridgeError("目录容量超限") }
        }
    }

    static func scan(_ url:URL, stop:CancelFlag, progress: (Int,Int64)->Void) throws -> Self {
        let source = try ReadOnlyFolder(url:url)
        var entries = [SnapshotEntry](),skipped = 0,total:Int64 = 0
        let fields:Set<URLResourceKey> = [.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey,.isHiddenKey,.fileSizeKey,.linkCountKey]
        func descend(_ folder:URL, prefix:[String]) throws {
            try stop.check()
            guard prefix.count < 32 else { throw BridgeError("文件夹层级超过 32 层") }
            let items = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(fields),options:[])
            for file in items {
                try stop.check()
                let name = file.lastPathComponent
                let info = try file.resourceValues(forKeys:fields)
                guard info.isSymbolicLink != true,info.isHidden != true,!name.hasPrefix("."),
                      !Self.ignored.contains(name), (try? TextSafety.fileName(name)) != nil else { skipped += 1;continue }
                let path = prefix + [name]
                if info.isDirectory == true {
                    try descend(file,prefix:path)
                } else if info.isRegularFile == true, (info.linkCount ?? 1) == 1 {
                    let record = try hash(file:source,path:path,stop:stop)
                    guard entries.count < limit,record.valid else { throw BridgeError("单个项目过深、过大或文件数量超过 10 万") }
                    entries.append(record);total += record.size
                    if entries.count == 1 || entries.count % 32 == 0 { progress(entries.count,total) }
                } else { skipped += 1 }
            }
        }
        try descend(url,prefix:[])
        let index = SnapshotIndex(entries:entries.sorted { $0.key < $1.key },skipped:skipped)
        try index.validate()
        return index
    }

    static func hash(file:ReadOnlyFolder,path:[String],stop:CancelFlag) throws -> SnapshotEntry {
        let (handle,_,size) = try file.openFile(path)
        defer { try? handle.close() }
        let initial = SourceStamp(handle)
        var hash = SHA256()
        while let block = try handle.read(upToCount:1_048_576), !block.isEmpty {
            try stop.check()
            hash.update(data:block)
        }
        guard SourceStamp(handle) == initial else { throw BridgeError("扫描时文件发生变化，请重试") }
        return SnapshotEntry(path:path,size:size,sha:Data(hash.finalize()).hex)
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true;lock.unlock() }
    func check() throws {
        lock.lock();defer { lock.unlock() }
        if stopped { throw BridgeError("已取消") }
    }
}

/// Each run builds a private new directory and makes it visible by a single
/// exclusive rename. Old versions are never pruned or mutated.
final class SnapshotWriter: @unchecked Sendable {
    let manifest:SnapshotIndex
    let staging:URL
    private let collection:URL
    let previous:URL?
    private let sourceID:String
    private var committed = false
    let stop:CancelFlag
    private let manager = FileManager.default
    init(base:URL,series:String,sourceID:String,manifest:SnapshotIndex,stop:CancelFlag) throws {
        try manifest.validate()
        guard series.count == 20,series.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              base.isFileURL,sourceID.count == 64,sourceID.allSatisfy(\.isHexDigit) else { throw BridgeError("备份编号无效") }
        try manager.createDirectory(at:base,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let root = base.resolvingSymlinksInPath()
        let collection = root.appendingPathComponent("FlashBridge-\(sourceID.prefix(10))-\(series)",isDirectory:true)
        if !manager.fileExists(atPath:collection.path) {
            try manager.createDirectory(at:collection,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }
        let attrs = try manager.attributesOfItem(atPath:collection.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,collection.resolvingSymlinksInPath().path == collection.path else {
            throw BridgeError("备份目录不能是链接")
        }
        self.collection = collection;self.manifest = manifest;self.stop = stop;self.sourceID = sourceID
        self.previous = try manager.contentsOfDirectory(at:collection,includingPropertiesForKeys:nil)
            .filter { item in
                guard item.lastPathComponent.hasPrefix("版本 "),
                      let attributes = try? FileManager.default.attributesOfItem(atPath:item.path) else { return false }
                return attributes[.type] as? FileAttributeType == .typeDirectory
            }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }.first
        staging = try LocalFiles.scratch("Snapshot",under:collection)
    }
    init(restoring manifest:SnapshotIndex,under root:URL,stop:CancelFlag) throws {
        try manifest.validate()
        self.manifest = manifest;self.collection = root;self.stop = stop
        self.sourceID = ""; self.previous = nil
        self.staging = try LocalFiles.scratch("Restore",under:root)
    }
    func finishRestore(_ title:String) throws -> URL {
        try stop.check()
        let visible = try LocalFiles.deliver(staging,name:try TextSafety.fileName(title),in:collection)
        committed = true
        return visible
    }
    deinit { if !committed { try? manager.removeItem(at:staging) } }
    func destination(_ entry:SnapshotEntry) throws -> URL {
        try stop.check()
        guard entry.valid else { throw BridgeError("文件条目无效") }
        var parent = staging
        for part in entry.path.dropLast() {
            parent = parent.appendingPathComponent(part,isDirectory:true)
            if !manager.fileExists(atPath:parent.path) {
                try manager.createDirectory(at:parent,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            }
            guard try manager.attributesOfItem(atPath:parent.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw BridgeError("文件与目录冲突或检测到链接")
            }
        }
        return parent.appendingPathComponent(entry.path.last!)
    }

    func prepare() throws -> [Int] {
        var missing = [Int]()
        let old = previous.flatMap { try? ReadOnlyFolder(url:$0) }
        var bytes:Int64 = 0
        for (i,entry) in manifest.entries.enumerated() {
            let dest = try destination(entry)
            if let old,let prior = try? SnapshotIndex.hash(file:old,path:entry.path,stop:stop),prior == entry {
                try copyVerified(entry,source:old,root:previous!,to:dest)
            } else {
                missing.append(i);bytes += entry.size
            }
        }
        let available = try DiskSpace.available(at:staging)
        guard bytes <= available else { throw BridgeError("增量备份空间不足") }
        return missing
    }

    func copyVerified(_ entry:SnapshotEntry,source:ReadOnlyFolder,root:URL,to target:URL) throws {
        try stop.check()
        let (input,_,size) = try source.openFile(entry.path)
        defer { try? input.close() }
        guard size == entry.size else { throw BridgeError("源文件大小已变化") }
        // fclonefileat clones the already verified descriptor on APFS. Falling
        // back to a streamed copy also works for a different destination disk.
        let parent = open(target.deletingLastPathComponent().path,O_RDONLY|O_NOFOLLOW|O_DIRECTORY|O_CLOEXEC)
        if parent >= 0 {
            defer { Darwin.close(parent) }
            if fclonefileat(input.fileDescriptor,parent,target.lastPathComponent,0) == 0 { return }
        }
        let fd = open(target.path,O_CREAT|O_WRONLY|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd >= 0 else { throw BridgeError.system("无法复制到备份目录") }
        let output = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? output.close() }
        while let chunk = try input.read(upToCount:1_048_576),!chunk.isEmpty {
            try stop.check()
            try output.write(contentsOf:chunk)
        }
        try output.synchronize()
    }

    func commit() throws -> URL {
        try stop.check()
        let folder = try ReadOnlyFolder(url:staging,allowPrivateRoot:true)
        for entry in manifest.entries {
            guard try SnapshotIndex.hash(file:folder,path:entry.path,stop:stop) == entry else { throw BridgeError("校验失败，未提交新版本") }
        }
        let data = try JSONEncoder().encode(manifest)
        try data.write(to:staging.appendingPathComponent(SnapshotIndex.indexFile),options:.withoutOverwriting)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX");formatter.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        let name = "版本 " + formatter.string(from:Date()) + " " + UUID().uuidString.prefix(6)
        let target = collection.appendingPathComponent(name,isDirectory:true)
        try stop.check()
        guard renamex_np(staging.path,target.path,UInt32(RENAME_EXCL)) == 0 else { throw BridgeError.system("无法提交新版本") }
        committed = true
        return target
    }
}

/// Manual verification and non-destructive restore are local to the device
/// holding the snapshot. The manifest never selects the destination folder.
public final class SnapshotRecovery: @unchecked Sendable {
    let flag = CancelFlag()
    public init() {}
    public func cancel() { flag.cancel() }

    private func index(_ url:URL) throws -> SnapshotIndex {
        guard url.isFileURL,try FileManager.default.attributesOfItem(atPath:url.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw BridgeError("请选择本机的备份版本目录") }
        let path = url.appendingPathComponent(SnapshotIndex.indexFile)
        let fd = open(path.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd >= 0 else { throw BridgeError("没有找到麋鹿闪桥备份清单") }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var values = stat()
        guard fstat(fd,&values) == 0,(values.st_mode & S_IFMT) == S_IFREG,values.st_size > 0,
              values.st_size < 192*1_048_576,let bytes = try handle.read(upToCount:Int(values.st_size)),bytes.count == values.st_size else {
            throw BridgeError("备份清单大小异常")
        }
        let manifest = try JSONDecoder().decode(SnapshotIndex.self,from:bytes)
        try manifest.validate()
        return manifest
    }
    public func recover(_ version:URL,to destination:URL? = nil, title:String = "导出的项目",
                        progress:(Int,Int)->Void = { _,_ in }) throws -> URL? {
        let manifest = try index(version)
        let root = version.resolvingSymlinksInPath()
        let input = try ReadOnlyFolder(url:root)
        let writer:SnapshotWriter?
        if let output = destination?.resolvingSymlinksInPath() {
            guard output.isFileURL, !output.pathComponents.starts(with:root.pathComponents) else {
                throw BridgeError("请选择版本目录以外的位置")
            }
            writer = try SnapshotWriter(restoring:manifest,under:output,stop:flag)
        } else { writer = nil }
        let target = try writer.map { try ReadOnlyFolder(url:$0.staging,allowPrivateRoot:true) }
        for (i,entry) in manifest.entries.enumerated() {
            try flag.check()
            if let writer {
                let file = try writer.destination(entry)
                try writer.copyVerified(entry,source:input,root:root,to:file)
            }
            guard try SnapshotIndex.hash(file:target ?? input,path:entry.path,stop:flag) == entry else {
                throw BridgeError("文件内容和备份清单不一致 · \(entry.key)")
            }
            if i % 16 == 0 || i+1 == manifest.entries.count { progress(i+1,manifest.entries.count) }
        }
        return try writer?.finishRestore("已恢复 - "+TextSafety.label(title,limit:45))
    }
}
