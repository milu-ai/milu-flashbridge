import AppKit
import CoreImage
import CoreMedia
import ScreenCaptureKit
import BridgeCore

/// Capture starts only after a named, locally approved viewer connects.
/// The serial output queue retains one frame. A slow link never builds a
/// video backlog and no audio, video file or screenshot is written to disk.
final class ScreenPublisher: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let link: WallLink
    private let queue = DispatchQueue(label:"ai.milu.flashbridge.screen-samples",qos:.userInitiated)
    private let context = CIContext(options:[.cacheIntermediates:false])
    private let failed: @MainActor (String) -> Void
    @MainActor private var stream: SCStream?
    @MainActor private var ended = false
    private var source: CVPixelBuffer?
    private var focused = false
    private var dirty = false
    private var lastFrame = 0.0
    private var timer: DispatchSourceTimer?
    private var misses = 0

    init(link: WallLink, failed: @escaping @MainActor (String) -> Void) {
        self.link = link;self.failed = failed
    }
    @MainActor func start() async {
        guard !ended,link.live,!link.viewer,CGPreflightScreenCaptureAccess() else {
            if !ended { failed("没有屏幕录制权限，请在系统设置中允许后重试") }
            return
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
            guard !ended,link.live else { return }
            let target = link.share.display
            guard let display = content.displays.first(where:{ $0.displayID == target.id }),
                  LocalSurface.detect().contains(where:{ $0.descriptor == target }) else {
                failed("显示器已变更，请重新选择要共享的屏幕");return
            }
            // Exclude this app to prevent feeding the monitoring wall back
            // into itself or forwarding the other Macs' incoming pictures.
            let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            guard !own.isEmpty else { failed("无法排除本机应用窗口，请打开麋鹿闪桥主窗口后重试");return }
            let filter = SCContentFilter(display:display,excludingApplications:own,exceptingWindows:[])
            let config = SCStreamConfiguration()
            let dimensions = WallCodec.size(CGSize(width:target.width,height:target.height),maxEdge:1600)
            config.width = Int(dimensions.width);config.height = Int(dimensions.height)
            config.minimumFrameInterval = CMTime(value:1,timescale:20)
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.queueDepth = 4
            config.capturesAudio = false
            config.showsCursor = true
            config.scalesToFit = true
            let channel = SCStream(filter:filter,configuration:config,delegate:self)
            try channel.addStreamOutput(self,type:.screen,sampleHandlerQueue:queue)
            stream = channel
            try await channel.startCapture()
            guard !ended,link.live else {
                try? await channel.stopCapture();return
            }
            queue.async { [weak self] in self?.schedule() }
        } catch {
            if !ended { failed("无法启动屏幕共享，请检查屏幕录制权限和显示器状态") }
        }
    }
    private func schedule() {
        guard link.live else { return }
        let clock = DispatchSource.makeTimerSource(queue:queue)
        clock.schedule(deadline:.now(),repeating:.milliseconds(50),leeway:.milliseconds(3))
        clock.setEventHandler { [weak self] in self?.encodePendingFrame() }
        timer = clock;clock.resume()
    }
    @MainActor func stop() {
        ended = true
        let prior = stream
        stream = nil
        queue.async { [self] in
            timer?.cancel(); timer = nil
            source = nil; dirty = false;context.clearCaches()
        }
        if let prior { Task { try? await prior.stopCapture() } }
    }
    func focus(_ value:Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.focused = value
            self.dirty = true
        }
    }
    func stream(_ stream:SCStream,didStopWithError error:Error) {
        report("系统已中止屏幕共享，请检查权限或重新选择显示器")
    }
    private func report(_ message:String) {
        Task { @MainActor [weak self] in
            if let self,!self.ended { self.failed(message) }
        }
    }
    func stream(_ stream:SCStream,didOutputSampleBuffer sample:CMSampleBuffer,of type:SCStreamOutputType) {
        guard type == .screen,link.live,sample.isValid,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],
              let value = metadata.first?[.status] as? Int, let status = SCFrameStatus(rawValue:value) else { return }
        switch status {
        case .complete:
            guard let buffer = sample.imageBuffer else { return }
            source = buffer;dirty = true
        case .idle,.started:break
        default:
            source = nil;dirty = false
            report("屏幕已不可用，已停止共享")
        }
    }
    private func encodePendingFrame() {
        guard link.live,dirty,let buffer = source else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard focused || now-lastFrame >= 0.19 else { return }
        lastFrame = now
        autoreleasepool {
            let image = CIImage(cvPixelBuffer:buffer)
            let size = WallCodec.size(image.extent.size,maxEdge:focused ? 1600:800)
            let transform = CGAffineTransform(scaleX:size.width/image.extent.width,y:size.height/image.extent.height)
            let resized = image.transformed(by:transform)
            guard let cg = context.createCGImage(resized,from:CGRect(origin:.zero,size:size)),
                  let jpeg = WallCodec.encode(cg,focused:focused), link.picture(jpeg) else {
                misses += 1
                if misses >= 4 { report("无法编码当前屏幕，已停止共享") }
                return
            }
            dirty = false;misses = 0
        }
    }
}
