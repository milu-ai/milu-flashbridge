import BridgeCore
import Foundation

func folderTest(_ temp:URL, _ nodes:[MeshNode], _ monitors:[Monitor], _ inbox:URL, _ source:URL) throws {
    let ids = nodes.map { $0.identity.deviceID }
    let a = nodes[0], b = nodes[1], mb = monitors[1], mc = monitors[2]
    let publicFolder = temp.appendingPathComponent("给设备 B")
    let nested = publicFolder.appendingPathComponent("子目录")
    let fm = FileManager.default
    try fm.createDirectory(at:nested, withIntermediateDirectories:true)
    try Data("private".utf8).write(to:publicFolder.appendingPathComponent(".private"))
    let shared = nested.appendingPathComponent("项目 文件.txt")
    try Data("approved".utf8).write(to:shared)
    try fm.createSymbolicLink(at:publicFolder.appendingPathComponent("外部链接"),withDestinationURL:source)
    try fm.linkItem(at:source,to:publicFolder.appendingPathComponent("外部硬链接"))
    a.shareFolder(publicFolder,with:ids[1])
    try mb.wait("只读文件夹共享") { $0.listings[ids[0]] != nil }
    try check(mb.state.listings[ids[0]]?.entries.map(\.name) == ["子目录"], "隐藏项、软链接和硬链接不可见")
    try check(mc.state.listings.isEmpty, "另一台已配对的 Mac 无权查看")
    let warnings = mb.state.warnings.count
    b.browse(ids[0],path:[".."])
    try mb.wait("拒绝越界浏览") { $0.warnings.count > warnings }
    b.browse(ids[0],path:["子目录"])
    try mb.wait("读取合法子目录") { $0.listings[ids[0]]?.entries.first?.name == "项目 文件.txt" }
    b.download("项目 文件.txt",from:ids[0],directory:inbox)
    try mb.wait("一键保存共享文件") { $0.files.values.contains(where:{ $0.status == .complete && $0.name == "项目 文件.txt" }) }
    try check(try Data(contentsOf:inbox.appendingPathComponent("项目 文件.txt")) == Data("approved".utf8),"共享文件字节校验")
    try fm.removeItem(at:shared)
    try fm.createSymbolicLink(at:shared,withDestinationURL:source)
    let warnings2 = mb.state.warnings.count
    b.download("项目 文件.txt",from:ids[0],directory:inbox)
    try mb.wait("文件被换成软链接后阻止读取") { $0.warnings.count > warnings2 }
    a.endFolderShare(ids[1])
    try mb.wait("主机收回目录访问权") { $0.listings[ids[0]] == nil }
    a.shareFolder(publicFolder,with:ids[1])
    try mb.wait("再次共享后目录可见") { $0.listings[ids[0]] != nil }
}
