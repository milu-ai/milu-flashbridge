import Foundation
import CryptoKit

/// A short authentication string (SAS) is shown before the first authorization.
/// Both peers commit to fresh ephemeral keys first. Signatures cover both halves.
final class SecureSession {
    private static let domain = Data("FlashBridge v1\0".utf8)
    let channel: SocketHandle
    let peerID: String
    let code: String
    let sessionTag: String
    private let writeKey: SymmetricKey
    private let readKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private let output = NSLock()
    private var closed = false
    static let maxFrame = 524_352

    init(_ channel: SocketHandle, identity: Identity, expected: String?) throws {
        self.channel = channel
        try channel.prepare(timeout: 7)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let offer = identity.signingKey.publicKey.rawRepresentation + ephemeral.publicKey.rawRepresentation
        let commit = (Self.domain + offer).digest()
        try channel.write(commit)
        let otherCommit = try channel.read(32)
        guard otherCommit != commit else { throw BridgeError("对方与本机身份重复") }
        try channel.write(offer)
        let other = try channel.read(64)
        guard (Self.domain + other).digest() == otherCommit else { throw BridgeError("配对信息发生变化") }
        let verifyKey = try Curve25519.Signing.PublicKey(rawRepresentation: other.prefix(32))
        let remoteKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: other.suffix(32))
        peerID = verifyKey.rawRepresentation.digest().hex
        guard peerID != identity.deviceID, expected == nil || expected == peerID else { throw BridgeError("设备身份验证失败") }
        let first = identity.deviceID < peerID
        let transcript = (Self.domain + (first ? offer + other : other + offer)).digest()
        try channel.write(try identity.signingKey.signature(for: transcript))
        guard verifyKey.isValidSignature(try channel.read(64), for: transcript) else { throw BridgeError("签名验证失败") }
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: remoteKey)
        func derive(_ purpose: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data(purpose.utf8), outputByteCount: 32)
        }
        writeKey = derive(first ? "A to B" : "B to A")
        readKey = derive(first ? "B to A" : "A to B")
        let value = derive("pair code").withUnsafeBytes { Data($0).uint32 }
        code = String(format: "%06u", value % 1_000_000)
        sessionTag = transcript.hex
        try channel.prepare(timeout: 16)
    }

    private func nonce(_ n: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) + Data.number(n))
    }

    func write(_ data: Data) throws {
        output.lock()
        defer { output.unlock() }
        guard !closed, !data.isEmpty, data.count <= Self.maxFrame, sent < UInt64.max else {
            throw BridgeError("发送数据超出限制或连接已关闭")
        }
        let size = Data.number(UInt32(data.count + 16))
        let box = try AES.GCM.seal(data, using: writeKey, nonce: nonce(sent), authenticating: size)
        sent += 1
        do {
            try channel.write(size)
            try channel.write(box.ciphertext)
            try channel.write(box.tag)
        } catch { closed = true; channel.stop(); throw error }
    }

    func read() throws -> Data {
        let size = try channel.read(4)
        let length = Int(size.uint32)
        guard (17...Self.maxFrame+16).contains(length), received < UInt64.max else { throw BridgeError("收到无效数据帧") }
        let bytes = try channel.read(length)
        let box = try AES.GCM.SealedBox(nonce: nonce(received), ciphertext: bytes.dropLast(16), tag: bytes.suffix(16))
        received += 1
        return try AES.GCM.open(box, using: readKey, authenticating: size)
    }

    func close() { channel.stop() }
}

enum Verb: String, Codable {
    case intro, paired, unpair, ping, pong, hold, proceed, relink, workspace
    case folder, list, page, fetch, unshare, folderError
    case hosting, requestLease, lease, release, denied, joined
    case text, offer, accept, begin, cancel, end, done, test, testDone
}

struct Control: Codable {
    let kind: Verb
    var token: UUID?
    var text: String?
    var value: Int64?
    var details: [String]?
    var lease: InternetLease?
    var page: FolderPage?
    var payload: Data?

    init(_ kind: Verb, _ token: UUID? = nil, text: String? = nil, value: Int64? = nil,
         details: [String]? = nil, lease: InternetLease? = nil, page: FolderPage? = nil, payload: Data? = nil) {
        self.kind = kind; self.token = token; self.text = text; self.value = value
        self.details = details; self.lease = lease; self.page = page; self.payload = payload
    }

    func packet() throws -> Data {
        let payload = try JSONEncoder().encode(self)
        guard payload.count <= 262144 else { throw BridgeError("内容过长") }
        return Data([0]) + payload
    }
    static func decode(_ data: Data) throws -> Control {
        guard data.first == 0, data.count <= 262145 else { throw BridgeError("指令过长") }
        return try JSONDecoder().decode(Control.self, from: data.dropFirst())
    }
}

public struct InternetLease: Codable, Equatable {
    public let network: Int
    public let slot: Int
    public let dns: [String]
    public var gateway: String { "10.239.\(network).1" }
    public var local: String { "10.239.\(network).\(slot)" }

    public init(network: Int, slot: Int, dns: [String]) {
        self.network = network; self.slot = slot; self.dns = dns
    }

    public var valid: Bool {
        (1...254).contains(network) && (2...6).contains(slot) && (1...3).contains(dns.count)
            && dns.allSatisfy { address in
                guard TextSafety.address(address, family: AF_INET), !address.hasPrefix("10.239.\(network)."),
                      let first = Int(address.prefix { $0 != "." }) else { return false }
                return (1...223).contains(first) && first != 127 && !address.hasPrefix("169.254.")
            }
    }
}
