#if DEBUG
@testable import BridgeCore
import Foundation
@preconcurrency import AVFoundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

func writeMovie(_ source:URL, long:Bool = false, fractional:Bool = false) throws {
    let writer = try AVAssetWriter(outputURL:source,fileType:.mov)
    let settings:[String:Any] = [AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:640,AVVideoHeightKey:360]
    let track = AVAssetWriterInput(mediaType:.video,outputSettings:settings)
    let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:track,sourcePixelBufferAttributes:[
        kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String:640,kCVPixelBufferHeightKey as String:360])
    writer.add(track)
    guard writer.startWriting() else { throw BridgeError("测试视频写入失败") }
    writer.startSession(atSourceTime:.zero)
    let limit = Date().addingTimeInterval(12)
    let segment = fractional ? 160 : 128
    for i in 0..<(long ? segment*3 : 24) {
        while !track.isReadyForMoreMediaData && Date() < limit { Thread.sleep(forTimeInterval:0.01) }
        var storage:CVPixelBuffer?
        guard let pool = frames.pixelBufferPool,track.isReadyForMoreMediaData,
              CVPixelBufferPoolCreatePixelBuffer(nil,pool,&storage) == kCVReturnSuccess,let buffer = storage else { throw BridgeError("无法写测试帧") }
        CVPixelBufferLockBaseAddress(buffer,[])
        let stride = CVPixelBufferGetBytesPerRow(buffer)/4
        let ptr = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to:UInt32.self)
        if long {
            let colors: [UInt32] = [0xffec2222,0xff2ad625,0xff292ee2]
            let value = colors[i / segment]
            ptr.initialize(repeating:value,count:stride*360)
        } else {
        for y in 0..<360 {
            for x in 0..<640 {
                let swatch = (x+12*i)%640/160
                let color:UInt32 = swatch == 0 ? 0xffd64a24 : swatch == 1 ? 0xff3064ed : swatch == 2 ? 0xff1eaa90:0xfffde49a
                ptr[y*stride+x] = y > 240 ? 0xff22142a:color
            }
        }
        }
        CVPixelBufferUnlockBaseAddress(buffer,[])
        let pts = fractional ? CMTime(value:Int64(i)*1001,timescale:30000):CMTime(value:Int64(i),timescale:24)
        guard frames.append(buffer,withPresentationTime:pts) else { throw BridgeError("测试帧写入失败") }
    }
    track.markAsFinished()
    let finished = DispatchSemaphore(value:0)
    writer.finishWriting { finished.signal() }
    guard finished.wait(timeout:.now()+10) == .success, writer.status == .completed else { throw BridgeError("无法完成视频测试片") }
}

func writeAudio(_ url:URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate:44_100,channels:1)!
    let file = try AVAudioFile(forWriting:url,settings:format.settings)
    let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100)!
    buffer.frameLength = buffer.frameCapacity
    for i in 0..<44100 { buffer.floatChannelData![0][i] = Float(0.1*sin(Double(i)*2*Double.pi*440/44100)) }
    try file.write(from:buffer)
}

private func writeCard(_ url:URL) throws {
    let ctx = CGContext(data:nil,width:1600,height:960,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray:1,alpha:1));ctx.fill(CGRect(x:0,y:0,width:1600,height:960))
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString,95,nil)
    let attrs:[NSAttributedString.Key:Any] = [.init(rawValue:kCTFontAttributeName as String):font]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string:"FlashBridge Studio 2026",attributes:attrs))
    ctx.textPosition = CGPoint(x:200,y:780)
    CTLineDraw(line,ctx)
    ctx.setShadow(offset:CGSize(width:7,height:-13),blur:30,color:CGColor(gray:0,alpha:0.25))
    ctx.setFillColor(CGColor(red:0.22,green:0.25,blue:0.39,alpha:1))
    ctx.fill(CGRect(x:410,y:154,width:780,height:510))
    ctx.setShadow(offset:.zero,blur:0,color:nil)
    ctx.setFillColor(CGColor(red:0.17,green:0.47,blue:0.96,alpha:1))
    ctx.fill(CGRect(x:432,y:175,width:736,height:464))
    ctx.setFillColor(CGColor(gray:1,alpha:1))
    ctx.fillEllipse(in:CGRect(x:670,y:266,width:260,height:260))
    ctx.setFillColor(CGColor(red:0.17,green:0.47,blue:0.96,alpha:1))
    ctx.move(to:CGPoint(x:760,y:320));ctx.addLine(to:CGPoint(x:890,y:396));ctx.addLine(to:CGPoint(x:760,y:475));ctx.fillPath()
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else { throw BridgeError("测试卡写入失败") }
    CGImageDestinationAddImage(dest,ctx.makeImage()!,nil)
    guard CGImageDestinationFinalize(dest) else { throw BridgeError("测试卡写入失败") }
}

extension TestCluster {
    func codecChecks() throws {
        let video = temp.appendingPathComponent("电影.mov"),audio = temp.appendingPathComponent("声音.wav")
        let photo = temp.appendingPathComponent("result.png")
        let dest = temp.appendingPathComponent("导出")
        try writeMovie(video);try writeAudio(audio);try writeCard(photo)
        var flags = PeerAccess();flags.compute = true
        b.configureAccess([ids[0]:flags])
        try ma.wait("启用媒体节点进行编码验证") { $0.work.policy[self.ids[1]]?.compute == true }
        for recipe in MediaRecipe.allCases {
            let source = recipe == .audio ? audio : recipe.category == "视频" ? video : photo
            let before = Set(ma.state.work.jobs.keys)
            a.processMedia([source],recipe:recipe,workers:[ids[1]],destination:dest)
            try ma.wait("跨节点处理 · "+recipe.title,timeout:60) { model in
                model.work.jobs.values.contains { !before.contains($0.id) && $0.phase.complete }
            }
            let item = ma.state.work.jobs.values.first { !before.contains($0.id) }!
            guard let url = item.output,item.phase == .finished else {
                if recipe == .subject,item.phase.title.contains("没有可分离的主体") {
                    print("测试卡无可识别前景，已返回提示");continue
                }
                throw BridgeError(recipe.title+" · "+item.phase.title)
            }
            try check((item.resultSize ?? 0)>0 && fm.fileExists(atPath:url.path) && url.pathExtension == recipe.outputExtension,"输出可读 · "+recipe.title)
            if recipe == .ocr {
                let text = try String(contentsOf:url,encoding:.utf8)
                try check(text.lowercased().contains("studio") && text.contains("2026"),"Vision 识别测试卡内容")
            } else if recipe.category != "视频" || recipe == .cover {
                guard let decoded = CGImageSourceCreateWithURL(url as CFURL,nil),let img = CGImageSourceCreateImageAtIndex(decoded,0,nil)
                    else { throw BridgeError("图像结果解码失败") }
                try check(img.width > 20 && img.height > 20,"可解码 · "+recipe.title)
            } else {
                let asset = AVURLAsset(url:url)
                let ready = DispatchSemaphore(value:0)
                Task.detached {
                    guard let tracks = try? await asset.loadTracks(withMediaType:recipe == .audio ? .audio:.video),!tracks.isEmpty,
                          let duration = try? await asset.load(.duration),duration.seconds > 0.85 else { return }
                    ready.signal()
                }
                try check(ready.wait(timeout:.now()+10) == .success,"有有效轨道和时长 · "+recipe.title)
            }
        }
        b.configureAccess([:])
    }
}
#endif
