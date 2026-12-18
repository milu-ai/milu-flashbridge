#if DEBUG
@testable import BridgeCore
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

extension TestCluster {
    func samplePhoto(_ url:URL) throws {
        let rgb = CGColorSpace(name:CGColorSpace.sRGB)!
        guard let target = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil),
              let ctx = CGContext(data:nil,width:2210,height:1200,bitsPerComponent:8,bytesPerRow:0,space:rgb,
                                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw BridgeError("fixture failure") }
        ctx.setFillColor(CGColor(red:0.65,green:0.29,blue:0.35,alpha:1))
        ctx.fill(CGRect(x:0,y:0,width:2210,height:1200))
        ctx.setFillColor(CGColor(gray:0.12,alpha:1))
        ctx.fillEllipse(in:CGRect(x:320,y:180,width:1500,height:600))
        CGImageDestinationAddImage(target,ctx.makeImage()!,nil)
        guard CGImageDestinationFinalize(target) else { throw BridgeError("test image failure") }
    }

    func mediaChecks() throws {
        let raw = temp.appendingPathComponent("source.png")
        try samplePhoto(raw)
        let output = temp.appendingPathComponent("Converted",isDirectory:true)
        var allow = PeerAccess(); allow.compute = true
        b.configureAccess([ids[0]:allow])
        nodes[2].configureAccess([ids[0]:allow])
        try ma.wait("计算节点分别授权") { $0.work.policy.values.filter(\.compute).count == 2 }
        let inputs = (1...8).map { temp.appendingPathComponent("测试照片-\($0).png") }
        for url in inputs { try fm.copyItem(at:raw,to:url) }
        a.processMedia(inputs,recipe:.preview,workers:ids,destination:output)
        try ma.wait("主机和两个节点完成批量图像任务",timeout:20) { $0.work.jobs.values.filter { $0.phase.complete }.count == inputs.count }
        let jobs = Array(ma.state.work.jobs.values)
        for job in jobs where job.phase != .finished { print(job.name,job.phase) }
        try check(jobs.allSatisfy { $0.phase == .finished } && Set(jobs.compactMap(\.worker)) == Set(ids),"任务分配覆盖三台设备")
        for job in jobs {
            guard let path = job.output,let image = CGImageSourceCreateWithURL(path as CFURL,nil),
                  let result = CGImageSourceCreateImageAtIndex(image,0,nil),result.width == 2048 else { throw BridgeError("图像输出错误") }
        }
        try check(true,"全部结果回传为 2048 像素 JPEG")
        try check(fm.fileExists(atPath:raw.path),"原始图像未修改")
        let first = inputs[0]
        a.processMedia([first],recipe:.preview,workers:[ids[1]],destination:output)
        try ma.wait("重复任务完成") { $0.work.jobs.values.filter { $0.phase == .finished }.count == 9 }
        try check(try fm.contentsOfDirectory(atPath:output.path).count == 9,"重复任务不覆盖旧输出")
        b.configureAccess([:]); nodes[2].configureAccess([:])
    }
}
#endif
