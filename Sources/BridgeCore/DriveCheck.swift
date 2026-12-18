import Foundation
import Darwin

public struct DriveResult:Identifiable,Sendable {
    public let id = UUID()
    public let folder:URL
    public let volume:String
    public let read,write:Double
    public let noCache:Bool
    public let when = Date()
}

/// Sequential file I/O in a folder explicitly chosen by the operator.
/// The private file has no directory entry once opened. Closing its sole
/// descriptor also reclaims the space after cancellation or process exit.
public final class DriveCheck: @unchecked Sendable {
    private let stop = CancelFlag()
    public init() {}
    public func cancel() { stop.cancel() }

    public func measure(_ folder:URL,progress:(Double)->Void = { _ in }) throws -> DriveResult {
        try stop.check()
        guard folder.isFileURL else { throw BridgeError("请选择本机或已挂载的磁盘目录") }
        let dir = folder.resolvingSymlinksInPath()
        let attributes = try dir.resourceValues(forKeys:[.isDirectoryKey,.volumeNameKey,.volumeIsReadOnlyKey,.volumeIsLocalKey])
        guard attributes.isDirectory == true,attributes.volumeIsReadOnly != true,attributes.volumeIsLocal != false else {
            throw BridgeError("请选择允许读写的本机或直连磁盘")
        }
        guard try DiskSpace.available(at:dir) > 268_435_456 else { throw BridgeError("可用空间不足 256 MiB，跳过测速") }
        let name = dir.appendingPathComponent(".FlashBridge-IO-\(UUID().uuidString)")
        let fd = open(name.path,O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw BridgeError.system("不能创建测速文件") }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? file.close() }
        guard unlink(name.path) == 0 else { throw BridgeError("这个磁盘不支持临时测速文件，请检查目录权限") }
        let direct = fcntl(fd,F_NOCACHE,1) == 0
        let size = 1_048_576,blocks = 128
        var buffer = Data(count:size)
        buffer.withUnsafeMutableBytes { raw in arc4random_buf(raw.baseAddress!,raw.count) }
        let start = ProcessInfo.processInfo.systemUptime
        for block in 0..<blocks {
            try stop.check()
            buffer[0] = UInt8(block)
            try file.write(contentsOf:buffer)
            if block%8 == 7 { progress(Double(block+1)/Double(2*blocks)) }
        }
        try file.synchronize()
        let written = ProcessInfo.processInfo.systemUptime
        try file.seek(toOffset:0)
        for block in 0..<blocks {
            try stop.check()
            buffer[0] = UInt8(block)
            guard let data = try file.read(upToCount:size), data == buffer else { throw BridgeError("磁盘读回数据校验失败") }
            if block%8 == 7 { progress(0.5+Double(block+1)/Double(2*blocks)) }
        }
        let end = ProcessInfo.processInfo.systemUptime
        return DriveResult(folder:dir,volume:attributes.volumeName ?? dir.lastPathComponent,
                           read:Double(size*blocks)/max(end-written,0.0001),
                           write:Double(size*blocks)/max(written-start,0.0001),noCache:direct)
    }
}
