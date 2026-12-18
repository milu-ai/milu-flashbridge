import Foundation

/// All mutable scheduling state lives on MeshNode.queue. A new attempt has
/// its own job ID and transfer tokens, so stale callbacks cannot count twice.
final class ParallelRun: @unchecked Sendable {
    struct Assignment {
        let lane: Int
        let piece: ParallelPiece
    }
    var info: ParallelBatch
    let files: [URL]
    var source: ParallelSource?
    var producer: Task<Void,Never>?
    var next = 0
    var ready = [ParallelPiece]()
    var running = [UUID:Assignment]()
    var products = [Int:ParallelProduct]()
    var blockedUntil = [String:Date]()
    var pendingTimer = false
    var lastUpdate = Date.distantPast
    init(_ id:UUID, kind:ParallelTask, files:[URL], workers:[String]) {
        self.files = files
        info = ParallelBatch(id:id,kind:kind,workers:workers.map { ParallelWorker(id:$0) })
    }
}

extension MeshNode {
    public func startParallel(_ kind: ParallelTask, files:[URL] = [], workers:[String],
                              destination:URL, id:UUID = UUID()) {
        queue.async { [self] in
            guard work.parallel == nil, !work.isFinishing else { emit(.notice("请等待当前并行任务结束")); return }
            var seen = Set<String>()
            let pool = workers.filter { seen.insert($0).inserted && mayAssign($0,kind:kind) }
            let run = ParallelRun(id,kind:kind,files:files,workers:pool)
            work.parallel = run
            guard !pool.isEmpty, pool.count <= 9 else {
                finishParallel(run,phase:.failed,error:"请选择可用的本机或已授权的工作机")
                return
            }
            publishParallel(run)
            run.producer = Task.detached(priority:.userInitiated) { [weak self,weak run] in
                do {
                    let source = try await ParallelSource(kind,files:files,workers:pool.count,destination:destination)
                    self?.queue.async { [weak self,weak run] in
                        guard let self, let run, self.work.parallel === run else { return }
                        run.producer = nil
                        run.source = source
                        run.info.total = source.count
                        run.info.phase = .running
                        self.publishParallel(run)
                        self.scheduleParallel(run)
                    }
                } catch {
                    self?.queue.async { [weak self,weak run] in
                        if let run { self?.finishParallel(run,phase:.failed,error:error.localizedDescription) }
                    }
                }
            }
        }
    }

    public func pauseParallel(_ id: UUID, paused: Bool) {
        queue.async { [self] in
            guard let run = work.parallel, run.info.id == id, [.running,.paused].contains(run.info.phase) else { return }
            run.info.phase = paused ? .paused : .running
            publishParallel(run)
            scheduleParallel(run)
        }
    }
    public func cancelParallel(_ id: UUID) {
        queue.async { [self] in
            guard let run = work.parallel, run.info.id == id else { return }
            finishParallel(run,phase:.cancelled)
        }
    }

    private func mayAssign(_ worker:String, kind:ParallelTask) -> Bool {
        if worker == identity.deviceID { return !kind.usesAI || work.ai.configured }
        guard let peer = peers[worker], peer.info.ready,peer.info.advanced,!peer.revoking else { return false }
        if kind.usesAI { return work.remote[worker]?.ai == true && work.engines[worker] != nil }
        return work.remote[worker]?.compute == true
    }

    /// Removing a lane is sticky for this batch, even on reconnect or when
    /// the permission is restored. Never implicitly add another device.
    func excludeParallel(_ id:String, reason:String) {
        guard let run = work.parallel, run.info.phase != .assembling,
              let lane = run.info.workers.firstIndex(where: { $0.id == id && !$0.unavailable }) else { return }
        run.info.workers[lane].unavailable = true
        run.info.workers[lane].status = reason
        if let key = run.running.first(where:{ $0.value.lane == lane })?.key {
            stopParallelUnit(key,reason:reason)
        } else {
            publishParallel(run)
            scheduleParallel(run)
        }
    }

    private func stopParallelUnit(_ key:UUID,reason:String) {
        if let job = work.renders[key],job.batch != nil { endJob(job,error:reason) }
        if work.inference[key]?.batch != nil { stopInference(key,reason:reason) }
    }

    private func publishParallel(_ run:ParallelRun,force:Bool = true) {
        guard force || Date().timeIntervalSince(run.lastUpdate) >= 0.09 else { return }
        run.lastUpdate = Date()
        workEvent(.parallel(run.info))
    }

    private func scheduleParallel(_ run:ParallelRun) {
        guard work.parallel === run, let source = run.source, !work.isFinishing,
              [.running,.paused].contains(run.info.phase) else { return }
        if run.info.completed + run.info.failedInputs.count == source.count {
            if run.products.isEmpty { finishParallel(run,phase:.failed,error:run.info.issue ?? "没有任务完成") }
            else { assembleParallel(run,source:source) }
            return
        }
        let pool = run.info.workers.indices.filter {
            let worker = run.info.workers[$0]
            return !worker.unavailable && mayAssign(worker.id,kind:run.info.kind)
        }
        guard !pool.isEmpty else {
            if run.running.isEmpty {
                let issue = "所选工作机已离线或授权已撤销。请重新选择设备。"
                if run.info.kind.isBatch {
                    run.producer?.cancel()
                    run.info.failedInputs = run.files.indices.filter { run.products[$0] == nil }.map { run.files[$0] }
                    run.info.issue = issue
                    if !run.products.isEmpty { assembleParallel(run,source:source); return }
                }
                finishParallel(run,phase:.failed,error:run.info.issue ?? issue)
            }
            return
        }
        guard run.info.phase == .running else { return }

        // A retry may lose its only alternate while waiting in the queue.
        if let p = run.ready.firstIndex(where:{ piece in
            !pool.contains { !piece.attempted.contains(run.info.workers[$0].id) }
        }) {
            let piece = run.ready.remove(at:p)
            source.releaseInput(piece)
            failUnit(run,index:piece.index,reason:piece.error ?? "可重试的设备已离线")
            return
        }

        // Give every idle node a first turn, then let the next free node
        // pull work. No equal-sized static partitions that wait for a straggler.
        let now = Date()
        let order = pool.sorted { a,b in
            let x = run.info.workers[a], y = run.info.workers[b]
            return x.completed + x.failures < y.completed + y.failures
        }
        for i in order where !run.info.workers[i].busy && !run.ready.isEmpty {
            let worker = run.info.workers[i].id
            guard (run.blockedUntil[worker] ?? .distantPast) <= now,
                  let index = run.ready.firstIndex(where:{ !$0.attempted.contains(worker) }) else { continue }
            if run.info.kind.usesAI {
                guard work.inference.count < 8,
                      !work.inference.values.contains(where:{ $0.peer == worker || (worker == identity.deviceID && $0.item == nil) }) else { continue }
            } else if work.renders.values.contains(where:{ $0.item.worker == worker }) { continue }
            let piece = run.ready.remove(at:index)
            assignParallel(run,source:source,piece:piece,lane:i)
            guard work.parallel === run else { return }
        }

        if run.producer == nil, run.next < source.count, run.ready.count < 2 {
            let index = run.next
            run.next += 1
            run.producer = Task.detached(priority:.userInitiated) { [weak self,weak run] in
                do {
                    let piece = try await source.prepare(index)
                    self?.queue.async { [weak self,weak run] in
                        guard let self,let run,self.work.parallel === run,run.info.phase != .assembling else { return }
                        run.producer = nil
                        run.ready.append(piece)
                        self.scheduleParallel(run)
                    }
                } catch {
                    self?.queue.async { [weak self,weak run] in
                        guard let self,let run,self.work.parallel === run,run.info.phase != .assembling else { return }
                        run.producer = nil
                        self.failUnit(run,index:index,reason:error.localizedDescription)
                    }
                }
            }
        }
        // Other local jobs or the previous result acknowledgement may
        // temporarily occupy the only eligible lane.
        if !run.ready.isEmpty && !run.pendingTimer && pool.contains(where:{ !run.info.workers[$0].busy }) {
            run.pendingTimer = true
            queue.asyncAfter(deadline:.now()+0.10) { [weak self,weak run] in
                guard let self,let run else { return }
                run.pendingTimer = false
                self.scheduleParallel(run)
            }
        }
    }

    private func assignParallel(_ run:ParallelRun,source:ParallelSource,piece:ParallelPiece,lane:Int) {
        let worker = run.info.workers[lane].id
        let key = UUID()
        var next = piece
        if !piece.attempted.isEmpty { run.info.retries += 1 }
        next.attempted.insert(worker)
        run.running[key] = .init(lane:lane,piece:next)
        run.info.workers[lane].current = piece.label
        run.info.workers[lane].status = "处理中"
        switch piece.payload {
        case .prompt(let question):
            requestParallelAI(key,batch:run.info.id,question:question,worker:worker)
        case .imageOrVideo(let url,let recipe,let stamp):
            do {
                let folder = try LocalFiles.scratch("Unit",under:source.storage.root)
                let item = MediaJob(id:key,name:url.lastPathComponent,recipe:recipe,assisting:false,
                                    origin:identity.deviceID,size:stamp.size,file:url)
                let job = RenderWork(item,choices:[worker],folder:folder)
                job.inputStamp = stamp
                job.batch = run.info.id
                if recipe == .ocr { job.resultLimit = 2_097_152 }
                if run.info.kind == .trial { job.resultLimit = 16_777_216 }
                work.renders[key] = job
                work.renderOrder.append(key)
                scheduleMedia()
            } catch { resolveParallel(run,key:key,product:nil,error:error.localizedDescription) }
        }
        if work.parallel === run { publishParallel(run,force:run.info.completed == 0) }
    }

    func parallelMedia(_ batch:UUID,item:MediaJob) {
        guard let run = work.parallel,run.info.id == batch,let lane = run.running[item.id]?.lane else { return }
        switch item.phase {
        case .finished:
            if item.worker != identity.deviceID {
                run.info.workers[lane].sent += item.size
                run.info.workers[lane].received += item.resultSize ?? 0
            }
            resolveParallel(run,key:item.id,product:item.output.map(ParallelProduct.file),error:nil)
        case .failed(let message):
            if run.info.kind == .pdf && message == "没有识别到中英文文字" {
                run.info.blanks += 1
                resolveParallel(run,key:item.id,product:.text(""),error:nil)
            } else { resolveParallel(run,key:item.id,product:nil,error:message) }
        default:
            run.info.workers[lane].status = item.phase.title
            run.info.workers[lane].progress = item.progress
            publishParallel(run,force:false)
        }
    }

    func parallelAnswer(_ batch:UUID,item:Answer) {
        guard let run = work.parallel,run.info.id == batch,let assignment = run.running[item.id] else { return }
        let output = item.output?.trimmingCharacters(in:.whitespacesAndNewlines)
        if let output,!output.isEmpty,case .prompt(let text) = assignment.piece.payload,item.peerID != identity.deviceID {
            run.info.workers[assignment.lane].sent += Int64(text.utf8.count)
            run.info.workers[assignment.lane].received += Int64(output.utf8.count)
        }
        resolveParallel(run,key:item.id,product:output.flatMap { $0.isEmpty ? nil : .text($0) },error:item.error)
    }

    private func resolveParallel(_ run:ParallelRun,key:UUID,product:ParallelProduct?,error:String?) {
        guard let assignment = run.running.removeValue(forKey:key) else { return }
        let lane = assignment.lane
        var piece = assignment.piece
        run.info.workers[lane].current = nil
        run.info.workers[lane].progress = 0
        if !run.info.workers[lane].unavailable { run.info.workers[lane].status = "等待分配" }
        // Always reschedule asynchronously, after receiveTransfer has
        // enqueued the acknowledgement on this peer's FIFO control sender.
        if let product {
            run.products[piece.index] = product
            run.info.workers[lane].completed += 1
            run.info.completed += 1
            run.source?.releaseInput(piece)
        } else {
            let reason = error ?? "没有收到有效结果"
            let worker = run.info.workers[lane].id
            run.blockedUntil[worker] = Date().addingTimeInterval(0.25)
            run.info.workers[lane].failures += 1
            run.info.workers[lane].lastError = reason
            piece.error = reason
            if piece.attempted.count < 3 && run.info.workers.contains(where:{
                !$0.unavailable && !piece.attempted.contains($0.id) && mayAssign($0.id,kind:run.info.kind)
            }) {
                run.ready.insert(piece,at:0)
            } else {
                run.source?.releaseInput(piece)
                failUnit(run,index:piece.index,reason:reason)
                return
            }
        }
        publishParallel(run,force:product == nil || run.info.completed == 1 || run.info.phase == .paused || run.running.isEmpty)
        queue.async { [weak self,weak run] in if let run { self?.scheduleParallel(run) } }
    }

    private func failUnit(_ run:ParallelRun,index:Int,reason:String) {
        if run.info.kind.isBatch {
            run.info.failedInputs.append(run.files[index])
            run.info.issue = TextSafety.label(run.files[index].lastPathComponent+" · "+reason,limit:180)
            publishParallel(run,force:false)
            queue.async { [weak self,weak run] in if let run { self?.scheduleParallel(run) } }
        } else {
            finishParallel(run,phase:.failed,error:"第 \(index+1) \(run.info.kind.unit) · "+reason)
        }
    }

    private func assembleParallel(_ run:ParallelRun,source:ParallelSource) {
        run.info.phase = .assembling
        publishParallel(run)
        let products = run.products
        run.producer = Task.detached(priority:.userInitiated) { [weak self,weak run] in
            do {
                let result = try await source.assemble(products)
                self?.queue.async { [weak self,weak run] in
                    guard let self,let run,self.work.parallel === run else { return }
                    do {
                        if let file = result.file {
                            run.info.output = try LocalFiles.deliver(file,name:result.name,in:source.storage.destination)
                        }
                        self.finishParallel(run,phase:run.info.failedInputs.isEmpty ? .finished:.partial)
                    } catch { self.finishParallel(run,phase:.failed,error:error.localizedDescription) }
                }
            } catch {
                self?.queue.async { [weak self,weak run] in
                    if let run { self?.finishParallel(run,phase:.failed,error:error.localizedDescription) }
                }
            }
        }
    }

    func finishParallel(_ run:ParallelRun,phase:ParallelPhase,error:String? = nil) {
        guard work.parallel === run else { return }
        work.parallel = nil
        run.producer?.cancel()
        for key in run.running.keys { stopParallelUnit(key,reason:"任务已停止") }
        for i in run.info.workers.indices {
            run.info.workers[i].progress = 0
            run.info.workers[i].current = nil
            if !run.info.workers[i].unavailable {
                run.info.workers[i].status = run.info.workers[i].completed > 0 ? "已结束" : "未完成分片"
            }
        }
        run.info.phase = phase
        run.info.finalSeconds = run.info.elapsed
        run.info.ended = Date()
        if let error { run.info.issue = TextSafety.label(error,limit:200) }
        run.source = nil
        publishParallel(run)
    }
}
