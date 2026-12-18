#if DEBUG
@testable import BridgeCore
import Foundation

extension TestCluster {
    func snapshotChecks() throws {
        let project = temp.appendingPathComponent("Project")
        let child = project.appendingPathComponent("素材")
        let out = temp.appendingPathComponent("远端备份")
        try fm.createDirectory(at:child,withIntermediateDirectories:true)
        try Data("1".utf8).write(to:project.appendingPathComponent("A"))
        try Data("2".utf8).write(to:child.appendingPathComponent("B"))
        try Data("secret".utf8).write(to:project.appendingPathComponent(".env"))
        try fm.createSymbolicLink(at:project.appendingPathComponent("link"),withDestinationURL:temp)
        var rights = PeerAccess(); rights.backup = true
        b.configureAccess([ids[0]:rights],backupRoot:out)
        try ma.wait("接收备份权限已开") { $0.work.policy[self.ids[1]]?.backup == true }
        func run(_ comment:String, _ index:Int) throws -> SnapshotInfo {
            a.backup(folder:project,to:ids[1])
            try ma.wait(comment,timeout:15) { $0.work.snapshots.values.filter(\.phase.complete).count == index }
            let last = ma.state.work.snapshots.values.sorted { $0.started > $1.started }.first!
            guard last.phase == .finished,let peer = mb.state.work.snapshots[last.id],peer.output != nil else {
                throw BridgeError("备份未完成 \(last.phase) \(mb.state.work.snapshots[last.id]?.phase.title ?? "")")
            }
            return peer
        }
        let first = try run("首次全量项目备份",1)
        try check(first.total == 2 && first.skipped == 2 && first.sentBytes == 2,"忽略隐藏凭据和外部链接")
        let second = try run("相同内容增量验证",2)
        try check(second.reused == 2 && second.sentBytes == 0,"未变文件不重复传输")
        try Data("3".utf8).write(to:project.appendingPathComponent("A"))
        let third = try run("大小相同的内容更改",3)
        try check(third.reused == 1 && third.sentBytes == 1,"只传改变的一个字节文件")
        try check(try Data(contentsOf:first.output!.appendingPathComponent("A")) == Data("1".utf8),"历史版本仍保留原始内容")
        let nested = third.output!.appendingPathComponent("素材/B")
        try check(try Data(contentsOf:nested) == Data("2".utf8),"项目目录保持完整")
        try Data("corruption".utf8).write(to:nested)
        let fourth = try run("检测目标端损坏",4)
        try check(fourth.sentBytes == 1 && fourth.reused == 1,"下次备份按源内容修复损坏副本")
        try fm.removeItem(at:child.appendingPathComponent("B"))
        let fifth = try run("源文件删除后新建独立快照",5)
        try check(fifth.total == 1 && fm.fileExists(atPath:fourth.output!.appendingPathComponent("素材/B").path),"旧版本可恢复已删除文件")
        try expectFailure("拒绝导出损坏的版本") { _ = try SnapshotRecovery().recover(third.output!,to:temp) }
        let saved = try SnapshotRecovery().recover(fourth.output!,to:temp,title:"Project")
        let next = try SnapshotRecovery().recover(fourth.output!,to:temp,title:"Project")
        try check(saved != next && !fm.fileExists(atPath:child.appendingPathComponent("B").path),"恢复为独立目录且不覆盖")
        try check(try Data(contentsOf:saved!.appendingPathComponent("素材/B")) == Data("2".utf8),"恢复内容与删除前一致")
        _ = try SnapshotRecovery().recover(fourth.output!)
        try check(true,"校验完整版本")
        let local = temp.appendingPathComponent("Local")
        a.backup(folder:project,local:local)
        try ma.wait("本机目录也可独立备份") { $0.work.snapshots.values.contains { $0.output != nil && $0.phase == .finished } }
        let bad = SnapshotEntry(path:["..","escape"],size:1,sha:String(repeating:"a",count:64))
        try expectFailure("拒绝备份目录穿越") { try SnapshotIndex(entries:[bad],skipped:0).validate() }
        b.configureAccess([:])
    }
}
#endif
