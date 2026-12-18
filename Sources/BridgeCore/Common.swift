import Foundation
import Darwin
import CryptoKit

public struct BridgeError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
    static func system(_ context: String, _ code: Int32 = errno) -> Self {
        BridgeError("\(context)（\(String(cString: strerror(code)))）")
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    func digest() -> Data { Data(SHA256.hash(data: self)) }
    static func number<T: FixedWidthInteger>(_ n: T) -> Data {
        var big = n.bigEndian
        return Swift.withUnsafeBytes(of: &big) { Data($0) }
    }
    var uint32: UInt32 { prefix(4).reduce(0) { ($0 << 8) | UInt32($1) } }
}

public enum TextSafety {
    public static func label(_ input: String, limit: Int = 48) -> String {
        let safe = input.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
            && !(0x202A...0x202E).contains($0.value)
            && !(0x2066...0x2069).contains($0.value)
            && ![0x061C, 0x200E, 0x200F].contains($0.value)
        }
        return String(String(safe).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    public static func fileName(_ input: String) throws -> String {
        let cleaned = label(input, limit: 255)
        guard !cleaned.isEmpty, cleaned == input, !cleaned.hasPrefix("."),
            !cleaned.contains("/"), !cleaned.contains(":"), !cleaned.contains("\\"),
            cleaned.utf8.count <= 240 else { throw BridgeError("文件名含有路径或不可见字符，或长度超出限制") }
        return cleaned
    }

    public static func address(_ input: String, family: Int32) -> Bool {
        var storage = in6_addr()
        return !input.utf8.contains(0) && input.withCString { inet_pton(family, $0, &storage) } == 1
    }
}

public enum ShellTool {
    public struct Result {
        public let status: Int32
        public let output: String
        public init(status: Int32, output: String) { self.status = status; self.output = output }
    }

    /// No shell evaluation. Executables must be absolute system paths.
    @discardableResult
    public static func run(_ path: String, _ arguments: [String], input: Data? = nil,
                           timeout: TimeInterval = 12, includeErrors: Bool = false) throws -> Result {
        guard ["/usr/bin/", "/usr/sbin/", "/sbin/", "/bin/"].contains(where: { path.hasPrefix($0) }),
              !path.contains("..") else { throw BridgeError("工具路径无效") }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        proc.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL":"C", "LANG":"C"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = includeErrors ? out.fileHandleForWriting : FileHandle.nullDevice
        let stdin = Pipe()
        proc.standardInput = input == nil ? FileHandle.nullDevice : stdin.fileHandleForReading
        try proc.run()
        let timeoutWork = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
        defer { timeoutWork.cancel() }
        if let input {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return Result(status: proc.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}

public final class Identity {
    let signingKey: Curve25519.Signing.PrivateKey
    public let deviceID: String
    public init(key: Data? = nil) throws {
        if let key { signingKey = try .init(rawRepresentation: key) }
        else { signingKey = .init() }
        deviceID = signingKey.publicKey.rawRepresentation.digest().hex
    }

    public static func load(directory: URL) throws -> Identity {
        let file = directory.appendingPathComponent("identity.key")
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let attributes = try manager.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              attributes[.ownerAccountID] as? UInt32 == getuid() else {
            throw BridgeError("本机身份目录的权限异常")
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        if manager.fileExists(atPath: file.path) {
            let attrs = try manager.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular, attrs[.ownerAccountID] as? UInt32 == getuid() else {
                throw BridgeError("本机身份文件的权限异常")
            }
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return try Identity(key: Data(contentsOf: file))
        }
        let identity = try Identity()
        try identity.signingKey.rawRepresentation.write(to: file, options: .withoutOverwriting)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return identity
    }
}

public enum DiskSpace {
    public static func available(at folder:URL) throws -> Int64 {
        var info = statfs()
        guard statfs(folder.path, &info) == 0 else { throw BridgeError.system("无法查询空间") }
        return Int64(clamping:info.f_bavail) * Int64(info.f_bsize)
    }
}
