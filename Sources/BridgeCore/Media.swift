import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision
import CoreImage
@preconcurrency import AVFoundation

public enum MediaRecipe: String, CaseIterable, Codable, Identifiable, Sendable {
    case jpeg, heic, png, preview, ocr, subject, h264, hevc, hevc4k, proxy, prores, audio, cover
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .jpeg: return "转换为 JPEG"
        case .heic: return "压缩为 HEIC"
        case .png: return "转换为 PNG"
        case .preview: return "长边缩至 2048 px"
        case .ocr: return "识别中英文文字"
        case .subject: return "智能抠图"
        case .h264: return "H.264 · 1080p"
        case .hevc: return "HEVC · 1080p"
        case .hevc4k: return "HEVC · 4K"
        case .proxy: return "剪辑代理 · 720p"
        case .prores: return "ProRes 422"
        case .audio: return "提取音频 M4A"
        case .cover: return "截取视频封面"
        }
    }
    public var category:String {
        switch self {
        case .jpeg,.heic,.png,.preview: return "照片"
        case .ocr,.subject: return "视觉 AI"
        default: return "视频"
        }
    }
    public var outputExtension:String {
        switch self {
        case .heic: return "heic"
        case .jpeg,.preview,.cover: return "jpg"
        case .png,.subject: return "png"
        case .ocr: return "txt"
        case .audio: return "m4a"
        case .prores: return "mov"
        default: return "mp4"
        }
    }
    public var detail:String {
        switch self {
        case .jpeg,.heic: return "保留原始尺寸，质量 88%，重新编码并移除位置等原始元数据。"
        case .png: return "保留原始尺寸和透明通道，适合图标与设计素材。"
        case .preview: return "保持宽高比，不放大小图。输出 JPEG，适合批量预览。"
        case .ocr: return "使用 Apple Vision 在本机或获选节点离线识别，输出 UTF-8 文本。"
        case .subject: return "使用 Apple Vision 提取前景主体，保存带透明背景的 PNG。"
        case .audio: return "从带音轨的本机媒体中导出 AAC 音频。"
        case .cover: return "取视频前 10% 位置的画面，输出最长边 2560 像素的 JPEG。"
        case .prores: return "使用系统 ProRes 422 与 PCM 预设，输出 MOV。请预留充足空间。"
        case .proxy: return "生成 1280 × 720 预设 MP4 副本，用于预览或作为代理素材。"
        case .h264: return "兼容性优先的 1920 × 1080 MP4，系统按片源选择编码路径。"
        case .hevc: return "使用系统 HEVC 1920 × 1080 预设，兼顾文件体积与画质。"
        case .hevc4k: return "使用系统 HEVC 3840 × 2160 预设，适合高分辨率素材。"
        }
    }
    public func accepts(_ file:String) -> Bool {
        let ext = (file as NSString).pathExtension.lowercased()
        if category != "视频" { return ["jpg","jpeg","png","heic","heif","webp","tif","tiff","bmp","avif","gif"].contains(ext) }
        return ["mov","mp4","m4v"].contains(ext) || (self == .audio && ["m4a","mp3","wav","aif","aiff"].contains(ext))
    }
    func outputName(_ name:String) -> String {
        var base = (name as NSString).deletingPathExtension
        while base.utf8.count > 175 { base.removeLast() }
        return (base.isEmpty ? "素材" : base) + "-" + rawValue + "." + outputExtension
    }
}

final class ExportCancellation: @unchecked Sendable {
    let session: AVAssetExportSession
    init(_ session:AVAssetExportSession) { self.session = session }
}
public enum MediaEngine {
    /// The caller supplies a fresh private destination. Never mutate the input or
    /// let a remote worker choose the result path on the requesting machine.
    public static func render(_ type:MediaRecipe,input:URL,output:URL,
                              progress:@escaping (Double)->Void = { _ in }) async throws {
        guard input.isFileURL, output.isFileURL, type.accepts(input.lastPathComponent),
              output.pathExtension == type.outputExtension, !FileManager.default.fileExists(atPath:output.path)
        else { throw BridgeError("素材类型不匹配或输出位置已存在") }
        try Task.checkCancellation()
        progress(0.03)
        do {
            if type.category == "视频" { try await video(type,input,output,progress) }
            else { try autoreleasepool { try photo(type,input,output,progress) } }
            try Task.checkCancellation()
            let size = try output.resourceValues(forKeys:[.fileSizeKey]).fileSize
            guard (size ?? 0) > 0 else { throw BridgeError("生成的结果为空") }
            progress(1)
        } catch {
            try? FileManager.default.removeItem(at:output)
            throw error
        }
    }

    private static func photo(_ type:MediaRecipe,_ source:URL,_ dest:URL,_ progress:(Double)->Void) throws {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetCount(imageSource) > 0,
              let row = CGImageSourceCopyPropertiesAtIndex(imageSource,0,nil) as? [CFString:Any],
              let w = row[kCGImagePropertyPixelWidth] as? Int, let h = row[kCGImagePropertyPixelHeight] as? Int,
              (1...50_000).contains(w), (1...50_000).contains(h), w * h <= 160_000_000
        else { throw BridgeError("无法解码图片，或单张超过 1.6 亿像素") }
        let limit = type == .preview ? 2048 : (type == .ocr ? 5000 : max(w,h))
        let args:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                   kCGImageSourceCreateThumbnailWithTransform:true,
                                   kCGImageSourceThumbnailMaxPixelSize:min(limit,max(w,h)),
                                   kCGImageSourceShouldCacheImmediately:true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource,0,args as CFDictionary)
        else { throw BridgeError("无法读取图片像素") }
        progress(0.32)
        try Task.checkCancellation()
        switch type {
        case .ocr:
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans","en-US"]
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage:image,options:[:])
            try handler.perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            guard !lines.isEmpty else { throw BridgeError("没有识别到中英文文字") }
            try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:dest,options:.withoutOverwriting)
        case .subject:
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage:image,options:[:])
            try handler.perform([request])
            guard let result = request.results?.first, !result.allInstances.isEmpty else { throw BridgeError("图片中没有可分离的主体") }
            progress(0.71)
            let buffer = try result.generateMaskedImage(ofInstances:result.allInstances,from:handler,croppedToInstancesExtent:false)
            let ci = CIImage(cvPixelBuffer:buffer)
            guard let masked = CIContext().createCGImage(ci,from:ci.extent) else { throw BridgeError("无法合成透明背景") }
            try encode(masked,dest,.png)
        default:
            try encode(image,dest,type == .png ? .png : type == .heic ? .heic : .jpeg)
        }
    }

    private static func encode(_ image:CGImage,_ url:URL,_ type:UTType) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL,type.identifier as CFString,1,nil)
        else { throw BridgeError("此设备不支持目标图片格式") }
        let props: [CFString:Any] = [kCGImageDestinationLossyCompressionQuality:0.88,
                                    kCGImageDestinationBackgroundColor:CGColor(gray:1,alpha:1)]
        CGImageDestinationAddImage(dest,image,type == .png ? nil : props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw BridgeError("图片编码失败，请检查磁盘空间") }
    }

    private static func video(_ type:MediaRecipe,_ source:URL,_ dest:URL,_ progress:@escaping (Double)->Void) async throws {
        let asset = AVURLAsset(url:source,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        if type == .cover {
            let duration = try await asset.load(.duration)
            let generator = AVAssetImageGenerator(asset:asset)
            generator.appliesPreferredTrackTransform = true; generator.maximumSize = CGSize(width:2560,height:2560)
            let frame = try await generator.image(at:CMTimeMultiplyByFloat64(duration,multiplier:0.1))
            try encode(frame.image,dest,.jpeg)
            return
        }
        let preset:String
        switch type {
        case .proxy: preset = AVAssetExportPreset1280x720
        case .hevc: preset = AVAssetExportPresetHEVC1920x1080
        case .hevc4k: preset = AVAssetExportPresetHEVC3840x2160
        case .prores: preset = AVAssetExportPresetAppleProRes422LPCM
        case .audio:
            guard try await !asset.loadTracks(withMediaType:.audio).isEmpty else { throw BridgeError("源媒体没有可导出的音轨") }
            preset = AVAssetExportPresetAppleM4A
        default: preset = AVAssetExportPreset1920x1080
        }
        let format:AVFileType = type == .audio ? .m4a : type == .prores ? .mov : .mp4
        guard let exporter = AVAssetExportSession(asset:asset,presetName:preset),exporter.supportedFileTypes.contains(format) else {
            throw BridgeError("该片源或系统不支持这个转码预设")
        }
        exporter.outputURL = dest; exporter.outputFileType = format
        exporter.shouldOptimizeForNetworkUse = format == .mp4
        try await export(exporter, progress:progress)
    }

    static func export(_ exporter:AVAssetExportSession, progress:@escaping (Double)->Void = { _ in }) async throws {
        let cancellation = ExportCancellation(exporter)
        let observer = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds:350_000_000)
                if !Task.isCancelled { progress(max(0.03,Double(exporter.progress))) }
            }
        }
        defer { observer.cancel() }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (cont:CheckedContinuation<Void,Error>) in
                exporter.exportAsynchronously {
                    switch cancellation.session.status {
                    case .completed: cont.resume()
                    case .cancelled: cont.resume(throwing:CancellationError())
                    default: cont.resume(throwing:cancellation.session.error ?? BridgeError("转码失败"))
                    }
                }
            }
        } onCancel: { cancellation.session.cancelExport() }
    }
}
