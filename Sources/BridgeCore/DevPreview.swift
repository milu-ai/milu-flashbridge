import Foundation
import Darwin

public struct WebPreview:Identifiable,Equatable {
    public let id: UUID
    public let peer: String
    public let name: String
    public let sourcePort: UInt16
    public let publishing: Bool
    public var port: UInt16?
    public var clients = 0
    public var address:String? { port.map { "http://127.0.0.1:\($0)" } }
}

enum WebSignal:Codable {
    case publish(UUID,String,UInt16)
    case withdraw(UUID)
    case open(UUID,UUID)
    case ready(UUID)
    case close(UUID,String)
}

enum LoopHTTP {
    static func addr(_ port:UInt16,_ block:(UnsafePointer<sockaddr>,socklen_t) -> Int32) -> Int32 {
        var ip = sockaddr_in()
        ip.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        ip.sin_family = sa_family_t(AF_INET);ip.sin_addr.s_addr = inet_addr("127.0.0.1")
        ip.sin_port = port.bigEndian
        return withUnsafePointer(to:&ip) { p in
            p.withMemoryRebound(to:sockaddr.self,capacity:1) { block($0,socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }
    static func dial(_ port:UInt16) throws -> SocketHandle {
        guard port >= 1024 else { throw BridgeError("仅支持非特权 HTTP 端口") }
        let sock = try SocketHandle(socket(AF_INET,SOCK_STREAM,0))
        try sock.blocking(false)
        let status = addr(port) { Darwin.connect(sock.fd,$0,$1) }
        if status != 0 {
            guard errno == EINPROGRESS else { throw BridgeError("本地服务未启动") }
            var item = pollfd(fd:sock.fd,events:Int16(POLLOUT),revents:0)
            var error:Int32 = 0, length = socklen_t(MemoryLayout<Int32>.size)
            guard poll(&item,1,1700) == 1, getsockopt(sock.fd,SOL_SOCKET,SO_ERROR,&error,&length) == 0,error == 0
                else { throw BridgeError("本地 HTTP 服务没有响应") }
        }
        try sock.blocking(true)
        return sock
    }

    static func firstRequest(_ data:Data,localPort:UInt16?,target:UInt16?) throws -> Data? {
        let delimiter = Data([13,10,13,10])
        guard let range = data.range(of:delimiter) else {
            if data.count > 32768 { throw BridgeError("HTTP 请求头超过限制") };return nil
        }
        guard range.lowerBound <= 32768, let text = String(data:data[..<range.lowerBound],encoding:.utf8),
              !text.utf8.contains(0) else { throw BridgeError("HTTP 请求头无效") }
        var lines = text.components(separatedBy:"\r\n")
        let tokens = lines[0].split(separator:" ")
        guard tokens.count == 3,["GET","HEAD","POST","PUT","OPTIONS","PATCH","DELETE"].contains(String(tokens[0])),
              tokens[1].hasPrefix("/"),!tokens[1].hasPrefix("//"),["HTTP/1.1","HTTP/1.0"].contains(String(tokens[2])) else {
            throw BridgeError("仅支持本地开发站点的 HTTP 请求")
        }
        var hosts = 0
        for i in lines.indices.dropFirst() {
            let parts = lines[i].split(separator:":",maxSplits:1,omittingEmptySubsequences:false)
            guard parts.count == 2 else { throw BridgeError("无法读取请求头") }
            let value = parts[1].trimmingCharacters(in:.whitespaces).lowercased()
            switch parts[0].lowercased() {
            case "host":
                hosts += 1
                if let localPort, value != "127.0.0.1:\(localPort)", value != "localhost:\(localPort)" {
                    throw BridgeError("请使用麋鹿闪桥显示的本地地址")
                }
                if let target { lines[i] = "Host: 127.0.0.1:\(target)" }
            case "origin":
                if let localPort, value != "http://127.0.0.1:\(localPort)",value != "http://localhost:\(localPort)" {
                    throw BridgeError("已拒绝外部页面的跨域请求")
                }
                if let target { lines[i] = "Origin: http://127.0.0.1:\(target)" }
            case "sec-fetch-site":
                if value == "cross-site" { throw BridgeError("已拒绝跨站请求") }
            default: break
            }
        }
        guard hosts == 1 else { throw BridgeError("缺少唯一的 Host 请求头") }
        return Data(lines.joined(separator:"\r\n").utf8)+delimiter+data[range.upperBound...]
    }
}

final class PreviewListener {
    let source: DispatchSourceRead
    let port:UInt16
    init(queue:DispatchQueue,onClient:@escaping (SocketHandle)->Void) throws {
        let socket = try SocketHandle(Darwin.socket(AF_INET,SOCK_STREAM,0))
        try socket.blocking(false)
        guard LoopHTTP.addr(0,{ Darwin.bind(socket.fd,$0,$1) }) == 0,listen(socket.fd,12) == 0 else {
            throw BridgeError.system("无法创建本机预览端口")
        }
        var ip = sockaddr_in(),len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to:&ip) { p in
            p.withMemoryRebound(to:sockaddr.self,capacity:1){ getsockname(socket.fd,$0,&len) }
        }
        guard status == 0 else { throw BridgeError("无法读取预览端口") }
        port = UInt16(bigEndian:ip.sin_port)
        source = DispatchSource.makeReadSource(fileDescriptor:socket.fd,queue:queue)
        source.setEventHandler {
            let fd = accept(socket.fd,nil,nil)
            if fd >= 0, let client = try? SocketHandle(fd) {
                try? client.blocking(true)
                onClient(client)
            }
        }
        source.setCancelHandler { _ = socket.fd };source.resume()
    }
    deinit { source.cancel() }
}

final class WebStream:@unchecked Sendable {
    let id:UUID
    let resource:WebPreview
    let socket:SocketHandle
    let header:Data
    let writes = DispatchQueue(label:"cn.flashbridge.web.write",qos:.userInitiated)
    let permits = DispatchSemaphore(value:12)
    var started = false
    var closed = false
    var lastActivity = Date()
    var pending = 0
    var initial = Data()
    var checked = false
    var endedRead = false
    var endedWrite = false
    var credit = 0
    init(_ key:UUID,resource:WebPreview,socket:SocketHandle) throws {
        id = key;self.resource = resource;self.socket = socket
        header = withUnsafeBytes(of:key.uuid) { Data([2]) + Data($0) }
        try socket.prepare(timeout:240)
    }
    func stop() { closed = true;socket.stop();permits.signal() }
}

final class PreviewHub {
    var offers = [UUID:WebPreview]()
    var listeners = [UUID:PreviewListener]()
    var streams = [UUID:WebStream]()
}

extension MeshNode {
    public func publishWeb(name:String,port:Int,to id:String) {
        queue.async { [self] in
            guard let peer = peers[id],peer.info.ready,peer.info.advanced,
                  (1024...65535).contains(port),work.web.offers.count < 24 else {
                emit(.notice("请选择已配对的新版设备和有效的本地开发端口"));return
            }
            guard !work.web.offers.values.contains(where:{ $0.publishing && $0.peer == id && Int($0.sourcePort) == port }) else { return }
            let clean = TextSafety.label(name)
            guard !clean.isEmpty else { emit(.notice("请填写服务名称"));return }
            let key = UUID()
            let service = WebPreview(id:key,peer:id,name:clean,sourcePort:UInt16(port),publishing:true)
            work.web.offers[key] = service
            peer.transmit("web",WebSignal.publish(key,clean,UInt16(port)))
            updateWeb()
        }
    }
    public func connectWeb(_ id:UUID) {
        queue.async { [self] in
            guard var offer = work.web.offers[id], !offer.publishing,offer.port == nil,peers[offer.peer]?.info.ready == true else { return }
            do {
                let listener = try PreviewListener(queue:queue) { [weak self] socket in
                    guard let self,let current = self.work.web.offers[id],current.port != nil,
                          let peer = self.peers[current.peer],self.work.web.streams.count < 32 else { socket.stop();return }
                    let streamID = UUID()
                    guard let pipe = try? WebStream(streamID,resource:current,socket:socket) else { return }
                    self.work.web.streams[streamID] = pipe
                    peer.transmit("web",WebSignal.open(id,streamID));self.updateWeb()
                }
                work.web.listeners[id] = listener;offer.port = listener.port;work.web.offers[id] = offer
                updateWeb()
            } catch { emit(.notice(error.localizedDescription)) }
        }
    }

    public func disconnectWeb(_ id:UUID) {
        queue.async { [self] in
            guard let offer = work.web.offers[id] else { return }
            if offer.publishing { peers[offer.peer]?.transmit("web",WebSignal.withdraw(id)) }
            removeWeb(id,keep:!offer.publishing)
        }
    }
    private func updateWeb() {
        let result = work.web.offers.values.map { item -> WebPreview in
            var copy = item;copy.clients = work.web.streams.values.filter{ $0.resource.id == item.id }.count
            return copy
        }
        workEvent(.web(result.sorted { $0.name < $1.name }))
    }

    func removeWeb(_ id:UUID,keep:Bool = false) {
        work.web.listeners[id] = nil
        if keep { work.web.offers[id]?.port = nil } else { work.web.offers[id] = nil }
        for stream in Array(work.web.streams.values) where stream.resource.id == id { stopWeb(stream) }
        updateWeb()
    }
    func stopWeb(_ stream:WebStream,notify:Bool = true) {
        guard work.web.streams[stream.id] === stream else { return }
        stream.stop();work.web.streams[stream.id] = nil
        if notify { peers[stream.resource.peer]?.transmit("web",WebSignal.close(stream.id,"")) }
        updateWeb()
    }

    func receivePreview(_ data:Data,peer:Peer) throws {
        let id = peer.info.id
        switch try JSONDecoder().decode(WebSignal.self,from:data) {
        case .publish(let key,let name,let port):
            guard port >= 1024,work.web.offers.count < 24,work.web.offers[key] == nil else { return }
            work.web.offers[key] = WebPreview(id:key,peer:id,name:TextSafety.label(name),sourcePort:port,publishing:false)
            updateWeb()
        case .withdraw(let key):
            if let entry = work.web.offers[key],!entry.publishing,entry.peer == id { removeWeb(key) }
        case .open(let key,let flow):
            guard let offer = work.web.offers[key],offer.publishing,offer.peer == id,
                  work.web.streams.count < 32,work.web.streams[flow] == nil else {
                peer.transmit("web",WebSignal.close(flow,"开发服务未开放"));return
            }
            do {
                let socket = try LoopHTTP.dial(offer.sourcePort)
                let stream = try WebStream(flow,resource:offer,socket:socket)
                work.web.streams[flow] = stream
                peer.transmit("web",WebSignal.ready(flow))
                beginWeb(stream,peer:peer);updateWeb()
            } catch { peer.transmit("web",WebSignal.close(flow,"请检查对方的 127.0.0.1:\(offer.sourcePort) 服务")) }
        case .ready(let key):
            guard let stream = work.web.streams[key],stream.resource.peer == id,!stream.resource.publishing else { return }
            beginWeb(stream,peer:peer)
        case .close(let key,let error):
            guard let stream = work.web.streams[key],stream.resource.peer == id else { return }
            stopWeb(stream,notify:false)
            if !error.isEmpty { emit(.notice(TextSafety.label(error,limit:100))) }
        }
    }

    private func beginWeb(_ stream:WebStream,peer:Peer) {
        guard !stream.started else { return }
        stream.started = true
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                var firstRequest = Data(), initial = !stream.resource.publishing
                while true {
                    var data = Data(count:65_536)
                    let n = data.withUnsafeMutableBytes { recv(stream.socket.fd,$0.baseAddress,$0.count,0) }
                    if n < 0 && errno == EINTR { continue }
                    guard n >= 0 else { throw BridgeError("HTTP 连接中断") }
                    if n == 0 {
                        try peer.session.write(stream.header + Data([2]))
                        self.queue.async { stream.endedRead = true; if stream.endedWrite { self.stopWeb(stream,notify:false) } }
                        return
                    }
                    data.count = n
                    if initial {
                        firstRequest.append(data)
                        guard let checked = try LoopHTTP.firstRequest(firstRequest,localPort:stream.resource.port,target:nil) else { continue }
                        data = checked;initial = false
                    }
                    guard stream.permits.wait(timeout:.now()+20) == .success else { throw BridgeError("开发服务读取超时") }
                    let valid = self.queue.sync { () -> Bool in
                        guard !stream.closed else { return false }
                        stream.credit += 1;stream.lastActivity = Date();return true
                    }
                    guard valid else { return }
                    try peer.session.write(stream.header + Data([0]) + data)
                }
            } catch { self.queue.async { self.stopWeb(stream) } }
        }
    }

    func receiveServicePacket(_ packet:Data,peer:Peer) throws {
        guard peer.info.ready,peer.info.advanced,packet.count >= 18,packet.count <= 100_000 else { throw BridgeError("开发数据包无效") }
        let key = packet.withUnsafeBytes { UUID(uuid:$0.loadUnaligned(fromByteOffset:1,as:uuid_t.self)) }
        guard let stream = work.web.streams[key], stream.resource.peer == peer.info.id else { return }
        stream.lastActivity = Date()
        if packet[17] == 1 {
            if stream.credit > 0 { stream.credit -= 1;stream.permits.signal() }
            return
        }
        guard stream.pending < 16,!stream.endedWrite else { stopWeb(stream);return }
        stream.pending += 1
        stream.writes.async { [weak self] in
            guard let self else { return }
            do {
                if packet[17] == 2 {
                    _ = Darwin.shutdown(stream.socket.fd,SHUT_WR)
                    self.queue.async {
                        stream.endedWrite = true
                        if stream.endedRead { self.stopWeb(stream,notify:false) }
                    }
                    return
                }
                guard packet[17] == 0 else { throw BridgeError("开发数据包无效") }
                var body = Data(packet.dropFirst(18))
                if stream.resource.publishing && !stream.checked {
                    stream.initial.append(body)
                    if let valid = try LoopHTTP.firstRequest(stream.initial,localPort:nil,target:stream.resource.sourcePort) {
                        stream.checked = true;stream.initial = Data();body = valid
                    } else { body = Data() }
                }
                if !body.isEmpty { try stream.socket.write(body) }
                self.queue.async { stream.pending -= 1 }
                try peer.session.write(stream.header+Data([1]))
            } catch { self.queue.async { self.stopWeb(stream) } }
        }
    }
}
