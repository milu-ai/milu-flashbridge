#if DEBUG
@testable import BridgeCore
import Foundation
@preconcurrency import AVFoundation
import CryptoKit

private final class CheckOperation: @unchecked Sendable {
    let done = DispatchSemaphore(value:0)
    var issue: Error?
    func run(_ operation:@escaping () async throws -> Void) throws {
        Task.detached {
            do { try await operation() } catch { self.issue = error }
            self.done.signal()
        }
        guard done.wait(timeout:.now()+60) == .success else { throw BridgeError("视频检查超时") }
        if let issue { throw issue }
    }
}

private func compose(_ clip:URL,_ wav:URL,portrait:Bool,destination:URL) async throws {
    let video = AVURLAsset(url:clip)
    let audio = AVURLAsset(url:wav)
    let movie = AVMutableComposition()
    let picture = movie.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid)!
    let sound = movie.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid)!
    let track = try await video.loadTracks(withMediaType:.video)[0]
    let music = try await audio.loadTracks(withMediaType:.audio)[0]
    try picture.insertTimeRange(try await track.load(.timeRange),of:track,at:.zero)
    if portrait { picture.preferredTransform = .init(a:0,b:1,c:-1,d:0,tx:360,ty:0) }
    for i in 0..<16 {
        try sound.insertTimeRange(CMTimeRange(start:.zero,duration:CMTime(value:1,timescale:1)),of:music,at:CMTime(value:Int64(i),timescale:1))
    }
    let session = AVAssetExportSession(asset:movie,presetName:AVAssetExportPresetPassthrough)!
    session.outputURL = destination
    session.outputFileType = .mov
    try await MediaEngine.export(session)
}

private func audioDigest(_ asset:AVAsset) async throws -> Data {
    let tracks = try await asset.loadTracks(withMediaType:.audio)
    guard tracks.count == 1 else { throw BridgeError("音轨数不匹配") }
    let reader = try AVAssetReader(asset:asset)
    let output = AVAssetReaderTrackOutput(track:tracks[0],outputSettings:nil)
    reader.add(output)
    guard reader.startReading() else { throw BridgeError("读音轨失败") }
    var audio = Data()
    while let sample = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        let length = CMBlockBufferGetDataLength(block)
        if length == 0 { continue }
        var data = Data(count:length)
        guard data.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:length,destination:$0.baseAddress!) }) == 0 else {
            throw BridgeError("音轨数据损坏")
        }
        audio.append(data)
    }
    guard reader.status == .completed,!audio.isEmpty else { throw BridgeError("音轨不完整 · \(audio.count) · \(reader.status.rawValue) · \(reader.error?.localizedDescription ?? "")") }
    return Data(SHA256.hash(data:audio))
}

private func verifyMovie(_ url:URL, original:URL, portrait:Bool, fractional:Bool) async throws {
    let asset = AVURLAsset(url:url)
    let audio = try await audioDigest(asset)
    guard try await audioDigest(AVURLAsset(url:original)) == audio else { throw BridgeError("音频内容不同") }
    let tracks = try await asset.loadTracks(withMediaType:.video)
    guard let track = tracks.first else { throw BridgeError("视频轨缺失") }
    let originalVideo = AVURLAsset(url:original)
    let sourceTrack = try await originalVideo.loadTracks(withMediaType:.video)[0]
    let originalReader = try AVAssetReader(asset:originalVideo)
    let packets = AVAssetReaderTrackOutput(track:sourceTrack,outputSettings:nil)
    originalReader.add(packets)
    guard originalReader.startReading() else { throw BridgeError("无法读取原始视频时间轴") }
    var schedule = [Double]()
    while let sample = packets.copyNextSampleBuffer() {
        if CMSampleBufferGetNumSamples(sample) > 0 { schedule.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds) }
    }
    schedule.sort()
    guard originalReader.status == .completed else { throw BridgeError("原始时间轴不完整") }
    let transform = try await track.load(.preferredTransform)
    let size = try await track.load(.naturalSize).applying(transform)
    guard (abs(size.height) > abs(size.width)) == portrait, abs(try await asset.load(.duration).seconds - 16) < 0.02 else {
        throw BridgeError("成片方向或时间轴错误")
    }
    let reader = try AVAssetReader(asset:asset)
    let out = AVAssetReaderTrackOutput(track:track,outputSettings:[
        kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String:160,kCVPixelBufferHeightKey as String:90])
    reader.add(out)
    guard reader.startReading() else { throw BridgeError("解码成片失败") }
    let segment = fractional ? 160 : 128
    let fps = fractional ? (30000.0/1001):24
    var largest = 0.0
    var frame = 0
    while let sample = out.copyNextSampleBuffer() {
        guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        guard schedule.indices.contains(frame) else { throw BridgeError("成片多出重复帧") }
        largest = max(largest,abs(time-schedule[frame]),abs(time-Double(frame)/fps))
        CVPixelBufferLockBaseAddress(image,.readOnly)
        let offset = CVPixelBufferGetBytesPerRow(image) * (CVPixelBufferGetHeight(image)/2) + (CVPixelBufferGetWidth(image)/2)*4
        let pixel = CVPixelBufferGetBaseAddress(image)!.advanced(by:offset).assumingMemoryBound(to:UInt8.self)
        let valid = frame < segment*3 && pixel[2-frame/segment] > 155
        CVPixelBufferUnlockBaseAddress(image,.readOnly)
        guard valid else { throw BridgeError("第 \(frame) 帧颜色错误或拼接顺序异常") }
        frame += 1
    }
    print("最大时间戳偏差（毫秒）",largest*1000)
    guard largest < 0.002 else { throw BridgeError("时间戳异常") }
    guard reader.status == .completed,frame == schedule.count,frame == segment*3 else { throw BridgeError("解码结束异常，\(frame) 帧") }
}

extension TestCluster {
    func parallelMovies(_ output:URL) throws {
        let audio = temp.appendingPathComponent("test-tone.wav")
        try writeAudio(audio)
        for (portrait,fractional) in [(false,false),(true,false),(false,true)] {
            let name = fractional ? "29.97 fps" : portrait ? "竖屏" : "横屏"
            let clip = temp.appendingPathComponent("test-colors-"+name+".mov")
            try writeMovie(clip,long:true,fractional:fractional)
            let url = temp.appendingPathComponent(name+".mov")
            try CheckOperation().run { try await compose(clip,audio,portrait:portrait,destination:url) }
            let id = UUID()
            a.startParallel(.video,files:[url],workers:ids,destination:output,id:id)
            let result = try batchResult(id,"单条视频多机分段转码 · "+name,timeout:100)
            guard result.phase == .finished,let file = result.output else { throw BridgeError(result.issue ?? "合并失败") }
            try check(result.total == 3 && result.participating > 1 && result.transferred > 0,"不同身份实际参与转码 · "+name)
            try CheckOperation().run { try await verifyMovie(file,original:url,portrait:portrait,fractional:fractional) }
            try check(true,"逐帧校验方向、时间戳、三个色段和音频摘要 · "+name)
        }
    }
}
#endif
