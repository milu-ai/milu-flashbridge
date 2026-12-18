import Foundation
import dnssd

/// Supplemental discovery via mDNSResponder. Both registration and browsing are
/// pinned to the Thunderbolt bridge index and the local domain. The TXT record
/// contains the link-local IPv6 destination so a multihomed Mac can never be
/// resolved to its Wi-Fi address. A claim still has to pass mutual authentication.
final class BonjourDiscovery {
    static let type = "_flashbridge._tcp"
    let queue: DispatchQueue
    private let local: Endpoint
    private let id: String
    private var registration: DNSServiceRef?
    private var browser: DNSServiceRef?
    private var resolves = [String: DNSServiceRef]()
    private var devices = [String: (String,Endpoint)]()
    var receive: ((String, Endpoint) -> Void)?
    var error: ((String) -> Void)?
    init(local:Endpoint, id:String, queue:DispatchQueue) {
        self.local = local; self.id = id; self.queue = queue
    }

    func start() {
        guard local.isLocal else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let name = "FB-" + id.prefix(18) + "-" + String(local.port)
        let txt = Data("link=1|\(id)|\(local.host)".utf8)
        let record = Data([UInt8(txt.count)]) + txt
        let status = record.withUnsafeBytes { raw in
            DNSServiceRegister(&registration, 0, local.index, name, Self.type, "local.", nil,
                               local.port.bigEndian, UInt16(raw.count), raw.baseAddress,
                               { _,_,status,_,_,_,context in
                guard status != 0, let context else { return }
                Unmanaged<BonjourDiscovery>.fromOpaque(context).takeUnretainedValue().report(status)
            }, context)
        }
        if status == 0, let registration { report(DNSServiceSetDispatchQueue(registration, queue)) }
        else { report(status) }
        let browseStatus = DNSServiceBrowse(&browser, 0, local.index, Self.type, "local.", {
            _,flags,index,status,name,_,_,context in
            guard let context else { return }
            let selfRef = Unmanaged<BonjourDiscovery>.fromOpaque(context).takeUnretainedValue()
            if status != 0 { selfRef.report(status); return }
            guard let name, index == selfRef.local.index else { return }
            let label = String(cString:name)
            guard label.hasPrefix("FB-"), !label.hasPrefix("FB-" + selfRef.id.prefix(18)) else { return }
            selfRef.found(label,add:(flags & UInt32(kDNSServiceFlagsAdd)) != 0)
        },context)
        if browseStatus == 0, let browser { report(DNSServiceSetDispatchQueue(browser, queue)) }
        else { report(browseStatus) }
    }

    private func report(_ status: DNSServiceErrorType) {
        guard status != 0 else { return }
        if status == kDNSServiceErr_PolicyDenied || status == kDNSServiceErr_NotPermitted {
            error?("请在「系统设置 → 隐私与安全性 → 本地网络」允许麋鹿闪桥访问")
        } else { error?("Bonjour 暂不可用（\(status)），仍可通过雷雳地址连接") }
    }

    private func found(_ label:String, add:Bool) {
        if !add {
            if let ref = resolves.removeValue(forKey:label) { DNSServiceRefDeallocate(ref) }
            devices.removeValue(forKey:label); return
        }
        guard resolves[label] == nil && resolves.count < 12 else { return }
        var query: DNSServiceRef?
        let result = DNSServiceResolve(&query, 0, local.index, label, Self.type, "local.", {
            ref,_,index,status,_,_,port,length,bytes,context in
            guard status == 0, let context, let ref, let bytes, length >= 4, length <= 256 else { return }
            let owner = Unmanaged<BonjourDiscovery>.fromOpaque(context).takeUnretainedValue()
            guard index == owner.local.index, let name = owner.resolves.first(where: { $0.value == ref })?.key else { return }
            let txt = Data(bytes:bytes,count:Int(length))
            guard Int(txt[0]) == Int(length)-1 else { return }
            let fields = String(decoding:txt.dropFirst(),as:UTF8.self).split(separator:"|")
            guard fields.count == 3, fields[0] == "link=1", fields[1].count == 64,
                  fields[1].allSatisfy({ $0.isHexDigit }) else { return }
            let peer = String(fields[1])
            let endpoint = Endpoint(String(fields[2]),index,UInt16(bigEndian:port))
            guard peer > owner.id, name.hasPrefix("FB-" + peer.prefix(18)), endpoint.isLocal,
                  endpoint.host != owner.local.host, endpoint.port > 1023 else { return }
            owner.devices[name] = (peer,endpoint)
            owner.receive?(peer,endpoint)
        }, Unmanaged.passUnretained(self).toOpaque())
        if result == 0, let query {
            resolves[label] = query
            report(DNSServiceSetDispatchQueue(query,queue))
        }
    }
    func retryKnown() { for (peer,endpoint) in devices.values { receive?(peer,endpoint) } }
    func stop() {
        dispatchPrecondition(condition:.onQueue(queue))
        for ref in resolves.values { DNSServiceRefDeallocate(ref) }
        resolves.removeAll(); devices.removeAll()
        if let ref = browser { DNSServiceRefDeallocate(ref); browser = nil }
        if let ref = registration { DNSServiceRefDeallocate(ref); registration = nil }
    }
}
