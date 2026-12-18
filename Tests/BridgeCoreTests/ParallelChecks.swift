#if DEBUG
@testable import BridgeCore
import Foundation
import CoreText
import CoreGraphics

extension TestCluster {
    func batchResult(_ id:UUID,_ label:String, timeout:TimeInterval = 50) throws -> ParallelBatch {
        try ma.wait(label,timeout:timeout) { $0.work.batches[id]?.phase.ended == true }
        let batch = ma.state.work.batches[id]!
        print("  \(batch.kind.title) · \(batch.phase.rawValue) · \(batch.workers.map(\.completed)) · 重派 \(batch.retries) · \(batch.issue ?? "")")
        return batch
    }

    func parallelChecks() throws {
        let output = temp.appendingPathComponent("并行成品",isDirectory:true)
        try fm.createDirectory(at:output,withIntermediateDirectories:true)
        let one = temp.appendingPathComponent("照片.png")
        try samplePhoto(one)
        let other = temp.appendingPathComponent("second",isDirectory:true)
        try fm.createDirectory(at:other,withIntermediateDirectories:true)
        let two = other.appendingPathComponent("照片.png")
        try fm.copyItem(at:one,to:two)
        let invalid = temp.appendingPathComponent("无效.png")
        try Data("not an image".utf8).write(to:invalid)
        let unchanged = try Data(contentsOf:one)

        let text = String(repeating:"这是一个分段测试 🌏🦌⚡️\nMixed English, 日本語. ",count:330)
        let parts = try ParallelDocument.split(text)
        try check(parts.count > 3 && parts.allSatisfy { $0.utf8.count <= 3200 } && parts.joined() == text,"长文分段保留多语言、组合字符和原始顺序")
        try expectFailure("拒绝单个异常长组合字符") { _ = try ParallelDocument.split("e"+String(repeating:"\u{301}",count:4000)) }
        try expectFailure("阻止二进制内容进入文字任务") { _ = try ParallelDocument.split("a\0b") }
        try expectFailure("空白文稿不发给模型") { _ = try ParallelDocument.split(" \n ") }
        try check(!ParallelTask.pdf.accepts(one) && !ParallelTask.video.accepts(one),"按类型筛选文档和视频")
        let start = UUID()
        a.startParallel(.trial,workers:[ids[1]],destination:output,id:start)
        let denied = try batchResult(start,"只选未授权工作机，立即停止")
        try check(denied.phase == .failed && denied.workers.isEmpty,"不自动加入本机或其它未选设备")

        var allowed = PeerAccess()
        allowed.compute = true
        b.configureAccess([ids[0]:allowed])
        nodes[2].configureAccess([ids[0]:allowed])
        try ma.wait("两台工作机授予并行处理权限") { $0.work.policy.values.filter(\.compute).count == 2 }
        let priorJobs = ma.state.work.jobs.count
        let trial = UUID()
        a.startParallel(.trial,workers:ids+[ids[0]],destination:output,id:trial)
        try ma.wait("试跑进入实际处理状态") { $0.work.batches[trial]?.completed ?? 0 > 0 }
        a.pauseParallel(trial,paused:true)
        try ma.wait("暂停后仅完成在途分片") {
            guard let run = $0.work.batches[trial] else { return false }
            return run.phase == .paused && !run.workers.contains(where:\.busy)
        }
        let paused = ma.state.work.batches[trial]!.completed
        a.pauseParallel(UUID(),paused:false)
        try check(paused < ParallelTask.trialUnits,"暂停没有继续派新任务")
        a.pauseParallel(trial,paused:false)
        let score = try batchResult(trial,"恢复试跑，完整回传所有样图")
        try check(score.phase == .finished && score.workers.count == 3 && score.workers.allSatisfy { $0.completed > 0 }
                    && score.total == score.completed && score.total == ParallelTask.trialUnits && score.output == nil && score.transferred > 0,
                  "三台独立身份均完成实际缩图，去重并统计传输量")
        try check(score.elapsed > 0 && score.throughput > 0 && abs(score.throughput * score.elapsed - Double(score.total)) < 0.001,"以整批实测耗时计算吞吐量")
        try check(ma.state.work.jobs.count == priorJobs && ma.state.work.answers.isEmpty,"分片不混入主机的媒体工坊和对话")
        try check(try fm.contentsOfDirectory(atPath:output.path).isEmpty,"试跑未在成品目录写入私人素材")

        let media = UUID()
        a.startParallel(.media(.preview),files:[one,two,invalid],workers:[ids[1],ids[2]],destination:output,id:media)
        let result = try batchResult(media,"异地同名和损坏素材混合处理")
        try check(result.phase == .partial && result.failedInputs == [invalid] && result.completed == 2 &&
                  result.retries == 1 && result.workers.count == 2 && !result.workers.contains { $0.id == self.ids[0] },
                  "失败项仅在所选工作机间重派一次，可单独重试")
        guard let folder = result.output else { throw BridgeError("批次成品缺失") }
        try check(try fm.contentsOfDirectory(atPath:folder.path).sorted() == ["照片-preview (2).jpg","照片-preview.jpg"],"同名成品各自交付")
        try check(try Data(contentsOf:one) == unchanged,"批次不修改原文件")
        let broken = UUID()
        a.startParallel(.pdf,files:[one],workers:ids,destination:output,id:broken)
        try check(try batchResult(broken,"格式检查").phase == .failed,"错误输入不会产生空白成品")

        let incomplete = UUID()
        let originals = try (1...12).map { n -> URL in
            let url = temp.appendingPathComponent("媒体\(n).png")
            try fm.copyItem(at:one,to:url)
            return url
        }
        a.startParallel(.media(.preview),files:originals,workers:[ids[1]],destination:output,id:incomplete)
        try ma.wait("仅选一台节点，已收到一部分成品") { $0.work.batches[incomplete]?.completed ?? 0 > 0 }
        a.stopAccess(to:ids[1],files:false,folder:false,website:false,media:true)
        let partial = try batchResult(incomplete,"所有候选离开后保存已完成的独立成品")
        try check(partial.phase == .partial && partial.completed > 0 &&
                  partial.failedInputs.count+partial.completed == originals.count && partial.output != nil,
                  "中途撤权只保留完成项，未完成项可再次提交")
        let revoke = UUID()
        a.startParallel(.trial,workers:[ids[1],ids[0]],destination:output,id:revoke)
        try ma.wait("检测到已分配给工作机的分片") { $0.work.batches[revoke]?.workers.first?.busy == true }
        a.stopAccess(to:ids[1],files:false,folder:false,website:false,media:true)
        let reassigned = try batchResult(revoke,"主控撤回分发许可，其他设备接手")
        try check(reassigned.phase == .finished && reassigned.workers.first?.unavailable == true &&
                  reassigned.retries > 0 && reassigned.completed == reassigned.total,"重派不会遗漏或重复计数")
        let cancel = UUID()
        a.startParallel(.trial,workers:[ids[2]],destination:output,id:cancel)
        try ma.wait("仅工作机处理试跑") { $0.work.batches[cancel]?.workers.first?.busy == true }
        nodes[2].configureAccess([:])
        let stopped = try batchResult(cancel,"工作机中途收回算力授权")
        try check(stopped.phase == .failed && stopped.output == nil,"没有其它工作机时不绕过授权")
        nodes[2].configureAccess([ids[0]:allowed])
        try ma.wait("再次授予算力") { $0.work.policy.values.filter(\.compute).count == 2 }

        let end = UUID()
        a.startParallel(.trial,workers:ids,destination:output,id:end)
        try ma.wait("有在途任务可停止") { $0.work.batches[end]?.workers.contains(where:\.busy) == true }
        a.cancelParallel(end)
        let ended = try batchResult(end,"停止整批任务")
        try check(ended.phase == .cancelled && ended.output == nil && a.queue.sync {
            a.work.parallel == nil && a.work.renders.isEmpty && a.managed.isEmpty
        },"停止后没有在途请求或成品")
        let drop = UUID()
        a.startParallel(.trial,workers:[ids[1],ids[2]],destination:output,id:drop)
        try ma.wait("断线测试开始") { $0.work.batches[drop]?.workers.first?.busy == true }
        b.stop()
        let survivor = try batchResult(drop,"工作机断线后另一台处理未完成的分片")
        try check(survivor.phase == .finished && survivor.workers[0].unavailable && survivor.workers[1].completed > 0,"单台离线不影响其余设备")
        try pair()
        try ma.wait("重连恢复算力授权") { $0.work.policy.values.filter(\.compute).count == 2 }

        if CommandLine.arguments.contains("--loopback") {
            try parallelPDF(output)
            try parallelMovies(output)
            try parallelAI(output)
        }
        try check(try fm.contentsOfDirectory(atPath:output.path).allSatisfy { !$0.hasPrefix(".FlashBridge-") },"并行工作区清理完成")
        b.configureAccess([:]);nodes[2].configureAccess([:])
    }

    func parallelPDF(_ output:URL) throws {
        let url = temp.appendingPathComponent("Studio.pdf")
        var bounds = CGRect(x:0,y:0,width:640,height:400)
        guard let context = CGContext(url as CFURL,mediaBox:&bounds,nil) else { throw BridgeError("创建 PDF 失败") }
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString,44,nil)
        let attrs: [NSAttributedString.Key:Any] = [.init(rawValue:kCTFontAttributeName as String):font]
        for line in ["Milu Studio","Apple Bridge","","Orange Juice","Mountain Lake","Final Result"] {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x:110,y:220)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string:line,attributes:attrs)),context)
            context.endPDFPage()
        }
        context.closePDF()
        let id = UUID()
        let existing = output.appendingPathComponent("Studio-OCR.txt")
        try Data("keep".utf8).write(to:existing)
        a.startParallel(.pdf,files:[url],workers:ids,destination:output,id:id)
        let done = try batchResult(id,"单个 PDF 多机分片识别",timeout:90)
        guard let result = done.output, done.phase == .finished else { throw BridgeError(done.issue ?? "PDF 处理失败") }
        let content = try String(contentsOf:result,encoding:.utf8)
        try check(done.completed == 6 && done.participating >= 2 && done.blanks == 1,"多机并行处理同一 PDF 并保留空白页")
        let parts = content.lowercased().components(separatedBy:"\n\n")
        try check(parts[0].contains("studio") && parts[1].contains("apple") && parts[2].contains("未识别") &&
                  parts[3].contains("orange") && parts[4].contains("lake") && parts[5].contains("final"),"异步回传仍按原页号合并文字")
        try check(try String(contentsOf:existing,encoding:.utf8) == "keep" && result != existing,"OCR 成品保护同名文档")
    }
}
#endif
