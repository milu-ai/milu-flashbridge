import Foundation

private enum CopySignal:Codable {
    case start(UUID,String,String,Int,Int)
    case next(UUID,Int)
    case entries(UUID,[SnapshotEntry])
    case request(UUID,Int,UUID,Int)
    case checking(UUID)
    case done(UUID,Int,Int64)
    case failure(UUID,String)
    case pulse(UUID)
}

final class SnapshotRun:@unchecked Sendable {
    var info:SnapshotInfo
    let remote:String?
    let series:String
    let expectedCount:Int
    let base:URL?
    let flag = CancelFlag()
    var writer:SnapshotWriter?
    var members = [SnapshotEntry]()
    var input:ReadOnlyFolder?
    var missing = [Int]()
    var missingIndex = 0
    var sentPage = 0
    var current:UUID?
    var priorBytes:Int64 = 0
    var lastActivity = Date()
    var lastPulse = Date()
    var lastIndex = -1
    init(_ info:SnapshotInfo,series:String,remote:String?,base:URL?,total:Int = 0) {
        self.info = info; self.series = series; self.remote = remote; self.base = base; expectedCount = total
    }
}

extension MeshNode {
    public func backup(folder:URL, to peerID:String? = nil, local:URL? = nil) {
        queue.async { [self] in
            let source = folder.resolvingSymlinksInPath()
            guard folder.isFileURL, source.path != "/", !source.lastPathComponent.hasPrefix("."),
                  (peerID == nil) != (local == nil), work.copies.count < 5 else { emit(.notice("请选择独立的源目录与备份目标"));return }
            if let local {
                let a = source.standardizedFileURL.pathComponents, b = local.resolvingSymlinksInPath().standardizedFileURL.pathComponents
                guard local.isFileURL,!b.starts(with:a),!a.starts(with:b) else { emit(.notice("备份目录与源目录不能互相包含"));return }
            }
            if let peerID,work.remote[peerID]?.backup != true { emit(.notice("对方还没有允许接收备份"));return }
            let id = UUID(), series = String(Data(source.path.utf8).digest().hex.prefix(20))
            guard !work.copies.values.contains(where:{ $0.series == series && $0.info.origin == identity.deviceID && $0.remote == peerID }) else {
                emit(.notice("此目录已有进行中的备份")); return
            }
            let info = SnapshotInfo(id:id,origin:identity.deviceID,destination:peerID ?? identity.deviceID,
                                    title:TextSafety.label(source.lastPathComponent,limit:95),source:source)
            let run = SnapshotRun(info,series:series,remote:peerID,base:local)
            work.copies[id] = run; workEvent(.snapshot(info))
            work.backupQueue.async {
                do {
                    let folder = try ReadOnlyFolder(url:source)
                    let index = try SnapshotIndex.scan(source,stop:run.flag) { n,bytes in
                        self.queue.async {
                            guard self.work.copies[id] === run else { return }
                            run.info.total = n; run.info.totalBytes = bytes;self.workEvent(.snapshot(run.info))
                        }
                    }
                    self.queue.async {
                        guard self.work.copies[id] === run else { return }
                        run.members = index.entries; run.input = folder
                        run.info.total = index.entries.count; run.info.totalBytes = index.bytes
                        run.info.skipped = index.skipped;run.info.phase = .comparing
                        run.lastActivity = Date();self.workEvent(.snapshot(run.info))
                        if let remote = run.remote {
                            guard let peer = self.peers[remote],self.work.remote[remote]?.backup == true else {
                                self.endCopy(run,error:"备份目标已离线");return
                            }
                            peer.transmit("copy",CopySignal.start(id,series,info.title,index.entries.count,index.skipped))
                        } else { self.prepareCopy(run) }
                    }
                } catch { self.queue.async { self.endCopy(run,error:error.localizedDescription) } }
            }
        }
    }

    public func cancelBackup(_ id:UUID) {
        queue.async { [self] in
            if let run = work.copies[id] { endCopy(run,error:"已取消") }
        }
    }
    private func prepareCopy(_ run:SnapshotRun) {
        guard let base = run.base else { return }
        let index = SnapshotIndex(entries:run.members,skipped:run.info.skipped)
        let info = run.info
        work.backupQueue.async {
            do {
                let writer = try SnapshotWriter(base:base,series:run.series,sourceID:info.origin,manifest:index,stop:run.flag)
                let missing = try writer.prepare()
                self.queue.async {
                    guard self.work.copies[info.id] === run else { return }
                    run.writer = writer;run.missing = missing
                    run.info.totalBytes = index.bytes
                    run.info.reused = index.entries.count - missing.count
                    run.info.completed = run.info.reused
                    run.info.phase = .copying;self.workEvent(.snapshot(run.info))
                    self.advanceCopy(run)
                }
            } catch { self.queue.async { self.endCopy(run,error:error.localizedDescription) } }
        }
    }

    private func commitCopy(_ run:SnapshotRun, writer:SnapshotWriter) {
        let key = run.info.id
        run.info.phase = .checking;workEvent(.snapshot(run.info))
        if let remote = run.remote { peers[remote]?.transmit("copy",CopySignal.checking(key)) }
        work.backupQueue.async {
            do {
                let target = try writer.commit()
                self.queue.async {
                    guard self.work.copies[key] === run else { return }
                    run.info.output = target
                    if let remote = run.remote {
                        self.peers[remote]?.transmit("copy",CopySignal.done(key,run.info.reused,run.info.sentBytes))
                    }
                    self.endCopy(run)
                }
            } catch { self.queue.async { self.endCopy(run,error:error.localizedDescription) } }
        }
    }

    private func advanceCopy(_ run:SnapshotRun) {
        guard let writer = run.writer,work.copies[run.info.id] === run else { return }
        guard run.missingIndex < run.missing.count else { commitCopy(run,writer:writer); return }
        let position = run.missing[run.missingIndex], entry = run.members[position], key = run.info.id
        run.priorBytes = run.info.sentBytes
        do {
            let file = try writer.destination(entry)
            if let id = run.remote {
                guard let peer = peers[id] else { throw BridgeError("来源已离线") }
                let token = UUID(); run.current = token
                try reserve(token,from:peer,name:entry.path.last!,size:entry.size,at:file.deletingLastPathComponent()) { [weak self,weak run] transfer in
                    guard let self,let run,self.work.copies[key] === run else { return }
                    run.lastActivity = Date()
                    run.info.sentBytes = run.priorBytes + transfer.bytes
                    switch transfer.status {
                    case .stopped(let reason): self.endCopy(run,error:reason)
                    case .complete:
                        guard transfer.digest == entry.sha,transfer.url?.path == file.path else {
                            self.endCopy(run,error:"源内容在扫描后发生变化"); return
                        }
                        run.current = nil;run.missingIndex += 1;run.info.completed += 1
                        self.workEvent(.snapshot(run.info))
                        self.queue.asyncAfter(deadline:.now()+0.027) { self.advanceCopy(run) }
                    default: self.workEvent(.snapshot(run.info))
                    }
                }
                peer.transmit("copy",CopySignal.request(key,position,token,run.info.reused))
            } else if let source = run.input,let root = run.info.source {
                work.backupQueue.async {
                    do {
                        try writer.copyVerified(entry,source:source,root:root,to:file)
                        self.queue.async {
                            guard self.work.copies[key] === run else { return }
                            run.info.sentBytes += entry.size;run.missingIndex += 1;run.info.completed += 1
                            self.workEvent(.snapshot(run.info));self.advanceCopy(run)
                        }
                    } catch { self.queue.async { self.endCopy(run,error:error.localizedDescription) } }
                }
            }
        } catch { endCopy(run,error:error.localizedDescription) }
    }

    private func offerEntry(_ run:SnapshotRun,index:Int,token:UUID,to peer:Peer) throws {
        let entry = run.members[index]
        guard let folder = run.input, run.current == nil,flows.count < 30,flows[token] == nil,managed[token] == nil else {
            throw BridgeError("文件传输队列已满")
        }
        let (file,name,size) = try folder.openFile(entry.path)
        guard size == entry.size else { throw BridgeError("源文件大小已改变") }
        let flow = Transfer(info:TransferInfo(id:token,peerID:peer.info.id,name:name,size:size,incoming:false,test:false))
        run.current = token;run.priorBytes = run.info.sentBytes
        flow.handle = file;flow.stamp = SourceStamp(file)
        flow.callback = { [weak self,weak run] transfer in
            guard let self,let run else { return }
            run.lastActivity = Date()
            run.info.sentBytes = run.priorBytes + transfer.bytes
            switch transfer.status {
            case .stopped(let reason): self.endCopy(run,error:reason)
            case .complete:
                run.current = nil;run.info.completed += 1
                self.workEvent(.snapshot(run.info))
            default: self.workEvent(.snapshot(run.info))
            }
        }
        flows[token] = flow
        peer.send(Control(.offer,token,text:name,value:size,details:["managed"]))
    }

    func receiveCopy(_ data:Data,peer:Peer) throws {
        let id = peer.info.id
        let message = try JSONDecoder().decode(CopySignal.self,from:data)
        func find(_ key:UUID) -> SnapshotRun? {
            guard let run = work.copies[key],run.remote == id else { return nil }
            run.lastActivity = Date()
            return run
        }
        func next(_ run:SnapshotRun) {
            if run.members.count == run.expectedCount { prepareCopy(run) }
            else { peer.transmit("copy",CopySignal.next(run.info.id,run.members.count)) }
        }
        switch message {
        case .start(let key,let series,let name,let count,let skipped):
            guard work.access[id]?.backup == true,let base = work.backupRoot,
                  work.copies[key] == nil,work.copies.count < 5,
                  !work.copies.values.contains(where:{ $0.series == series && $0.info.origin == id }),
                  (0...SnapshotIndex.limit).contains(count),(0...1_000_000).contains(skipped),series.count == 20 else {
                peer.transmit("copy",CopySignal.failure(key,"备份未授权或正在进行中"));return
            }
            let info = SnapshotInfo(id:key,origin:id,destination:identity.deviceID,title:TextSafety.label(name,limit:95),
                                    phase:.comparing,total:count,skipped:skipped)
            let run = SnapshotRun(info,series:series,remote:id,base:base,total:count)
            work.copies[key] = run;workEvent(.snapshot(info));next(run)
        case .next(let key,let offset):
            guard let run = find(key),run.info.origin == identity.deviceID,run.sentPage == offset,
                  run.members.indices.contains(offset) else { return }
            let group = Array(run.members.dropFirst(offset).prefix(32))
            run.sentPage += group.count
            peer.transmit("copy",CopySignal.entries(key,group))
        case .entries(let key,let members):
            guard let run = find(key),run.info.origin == id,run.members.count < run.expectedCount,
                  (1...32).contains(members.count),run.members.count+members.count <= run.expectedCount,
                  members.allSatisfy(\.valid) else { throw BridgeError("无效的备份清单") }
            run.members.append(contentsOf:members)
            if run.members.count % 320 == 0 { queue.asyncAfter(deadline:.now()+0.1){ if self.work.copies[key] === run { next(run) } } }
            else { next(run) }
        case .request(let key,let index,let token,let reused):
            guard let run = find(key),run.info.origin == identity.deviceID,
                  run.members.indices.contains(index),index > run.lastIndex,(0...run.info.total).contains(reused) else { return }
            run.lastIndex = index;run.info.phase = .copying
            if run.info.reused == 0 { run.info.reused = reused;run.info.completed = reused }
            do { try offerEntry(run,index:index,token:token,to:peer) }
            catch { endCopy(run,error:error.localizedDescription) }
        case .checking(let key):
            if let run = find(key),run.info.origin == identity.deviceID {
                run.info.phase = .checking;workEvent(.snapshot(run.info))
            }
        case .done(let key,let reused,let bytes):
            guard let run = find(key),run.info.origin == identity.deviceID,(0...run.info.total).contains(reused),
                  bytes >= 0,bytes <= run.info.totalBytes else { return }
            run.info.reused = reused;run.info.sentBytes = bytes;endCopy(run)
        case .failure(let key,let message):
            if let run = find(key) { endCopy(run,error:TextSafety.label(message,limit:110),notify:false) }
        case .pulse(let key): _ = find(key)
        }
    }

    func tickCopies() {
        for run in Array(work.copies.values) {
            guard let id = run.remote,run.info.phase != .scanning else { continue }
            if Date().timeIntervalSince(run.lastActivity) > 120 { endCopy(run,error:"备份连接超时");continue }
            if Date().timeIntervalSince(run.lastPulse) > 12 {
                run.lastPulse = Date()
                peers[id]?.transmit("copy",CopySignal.pulse(run.info.id))
            }
        }
    }
    func endCopy(_ run:SnapshotRun,error:String? = nil,notify:Bool = true) {
        let key = run.info.id
        guard work.copies.removeValue(forKey:key) != nil else { return }
        if let error {
            run.flag.cancel();run.info.phase = .failed(TextSafety.label(error,limit:110))
            if let remote = run.remote,notify { peers[remote]?.transmit("copy",CopySignal.failure(key,"对端已停止备份")) }
        } else { run.info.phase = .finished;run.info.completed = run.info.total }
        if let current = run.current { cancelManaged(current) }
        workEvent(.snapshot(run.info))
    }
}
