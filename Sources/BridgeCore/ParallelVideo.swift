import Foundation
@preconcurrency import AVFoundation

/// Slice by presentation time, without re-encoding on the coordinator.
/// Worker inputs only contain the video track. Audio is copied exactly once
/// from the original asset into the final local QuickTime movie.
final class ParallelVideo {
    let ranges: [CMTimeRange]
    private let source: AVURLAsset
    private let picture: AVAssetTrack
    private let rotation: CGAffineTransform
    private let duration: CMTime
    private let frame: Double
    private let aspect: Double
    private let audio: [AVAssetTrack]

    init(url: URL, workers: Int) async throws {
        let asset = Self.asset(url)
        let tracks = try await asset.loadTracks(withMediaType:.video)
        guard tracks.count == 1, let main = tracks.first,
              try await !asset.load(.hasProtectedContent), try await asset.load(.isComposable) else {
            throw BridgeError("分段转码需要不受保护的单视频轨文件。多机位素材可用「批量处理」。")
        }
        let time = try await main.load(.timeRange)
        let rate = Double(try await main.load(.nominalFrameRate))
        let seconds = time.duration.seconds
        guard rate.isFinite, (1...240).contains(rate), time.start == .zero, (0.2...86_400).contains(seconds) else {
            throw BridgeError("不支持该视频的时间轴，请用「批量处理」整片转码")
        }
        let transform = try await main.load(.preferredTransform)
        let size = try await main.load(.naturalSize).applying(transform)
        guard abs(size.width) >= 16, abs(size.height) >= 16, abs(size.width) <= 16384, abs(size.height) <= 16384 else {
            throw BridgeError("视频尺寸超出范围")
        }
        let count = workers == 1 ? 1 : max(1, min(720, Int(seconds / 5), max(2 * workers, Int(ceil(seconds / 30)))))
        var parts = [CMTimeRange]()
        var start = CMTime.zero
        for i in 1...count {
            try Task.checkCancellation()
            // Nominal fps is an average. Snap cuts to actual sample PTS,
            // including fractional rates, variable spacing and edit lists.
            let end:CMTime
            if i == count { end = time.duration }
            else {
                let target = CMTimeMultiplyByRatio(time.duration,multiplier:Int32(i),divisor:Int32(count))
                guard let cursor = main.makeSampleCursor(presentationTimeStamp:target),
                      cursor.presentationTimeStamp > start, cursor.presentationTimeStamp < time.duration else {
                    throw BridgeError("无法找到可靠的分段位置，请用「批量处理」整片转码")
                }
                end = cursor.presentationTimeStamp
            }
            parts.append(CMTimeRange(start:start,end:end))
            start = end
        }
        ranges = parts
        source = asset
        picture = main
        rotation = transform
        duration = time.duration
        aspect = abs(size.width / size.height)
        frame = 1.0 / rate
        audio = try await asset.loadTracks(withMediaType:.audio)
    }

    private static func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url:url,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
    }

    private static func export(_ movie: AVMutableComposition, to url: URL) async throws {
        guard let session = AVAssetExportSession(asset:movie,presetName:AVAssetExportPresetPassthrough),
              session.supportedFileTypes.contains(.mov) else { throw BridgeError("系统无法无损封装该视频") }
        session.outputURL = url
        session.outputFileType = .mov
        session.metadata = []
        try await MediaEngine.export(session)
    }

    func split(_ index: Int, to url: URL) async throws {
        let movie = AVMutableComposition()
        guard let video = movie.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid) else {
            throw BridgeError("无法创建视频片段")
        }
        video.naturalTimeScale = 60_000
        try video.insertTimeRange(ranges[index],of:picture,at:.zero)
        video.preferredTransform = rotation
        try await Self.export(movie,to:url)
    }

    func join(_ clips: [URL], to url: URL) async throws {
        let movie = AVMutableComposition()
        guard clips.count == ranges.count,
              let video = movie.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid) else {
            throw BridgeError("视频片段不完整")
        }
        video.naturalTimeScale = 60_000
        var dimensions: CGSize?
        for (i,clip) in clips.enumerated() {
            try Task.checkCancellation()
            let encoded = Self.asset(clip)
            guard let track = try await encoded.loadTracks(withMediaType:.video).first,
                  let format = try await track.load(.formatDescriptions).first,
                  CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264 else {
                throw BridgeError("第 \(i+1) 段没有返回 H.264 画面，请换用整片转码")
            }
            let size = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let oriented = size.applying(transform)
            let time = try await track.load(.timeRange)
            let expected = ranges[i]
            guard (dimensions == nil || (dimensions == size && transform == video.preferredTransform)),
                  abs(abs(oriented.width / oriented.height) / aspect - 1) < 0.025,
                  abs(time.duration.seconds - expected.duration.seconds) <= frame * 1.1 + 0.002 else {
                throw BridgeError("第 \(i+1) 段尺寸、方向或时长不一致，已阻止错误合并。可改用整片转码。")
            }
            if dimensions == nil { video.preferredTransform = transform; dimensions = size }
            // Anchor every splice to the original timeline so fractional frame
            // rounding never accumulates into progressive audio drift.
            let span = CMTimeRange(start:time.start,duration:CMTimeMinimum(time.duration,expected.duration))
            try video.insertTimeRange(span,of:track,at:expected.start)
        }
        for track in audio {
            try Task.checkCancellation()
            let time = try await track.load(.timeRange)
            guard let target = movie.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid),
                  time.start >= .zero, time.duration > .zero else { throw BridgeError("无法保留原音轨，请用整片转码") }
            try target.insertTimeRange(time,of:track,at:time.start)
        }
        try await Self.export(movie,to:url)
        let result = Self.asset(url)
        guard let joined = try await result.loadTracks(withMediaType:.video).first,
              abs(try await joined.load(.timeRange).duration.seconds - duration.seconds) <= frame * 1.1 + 0.002,
              try await result.loadTracks(withMediaType:.audio).count == audio.count else {
            throw BridgeError("成片时长或音轨检查失败，请用「批量处理」整片转码")
        }
    }
}
