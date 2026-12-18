import Foundation

/// These are local recipes. The wire only carries existing typed media jobs
/// and isolated model requests, never a script or a path chosen by a worker.
public enum ParallelTask: Equatable, Hashable, Sendable {
    case trial, pdf, video, summary, translation, media(MediaRecipe)

    public static let trialUnits = 72
    public var title: String {
        switch self {
        case .trial: return "算力试跑"
        case .pdf: return "扫描 PDF 转文字"
        case .video: return "长视频分段转码"
        case .summary: return "长文分段摘要"
        case .translation: return "长文译成中文"
        case .media(let recipe): return recipe.title
        }
    }
    public var unit: String {
        switch self {
        case .pdf: return "页"
        case .video, .summary, .translation: return "段"
        case .trial: return "张"
        case .media: return "份"
        }
    }
    public var usesAI: Bool { self == .summary || self == .translation }
    public var isBatch: Bool { if case .media = self { return true }; return false }
    public var inputLimit: Int { self == .trial ? 0 : isBatch ? 500 : 1 }
    /// Local preview only. Revalidate and rescan on submission, since a
    /// document or worker list may change while the chooser is open.
    public func units(_ files:[URL], workers:Int) async throws -> Int {
        guard !files.isEmpty, files.count <= inputLimit,files.allSatisfy(accepts) else { return 0 }
        if isBatch { return files.count }
        let url = files[0]
        _ = try ParallelSource.stamp(url)
        switch self {
        case .pdf: return try ParallelDocument.open(url).numberOfPages
        case .video: return try await ParallelVideo(url:url,workers:max(1,workers)).ranges.count
        case .summary, .translation: return try ParallelSource.paragraphs(url).count
        default: return 0
        }
    }
    public func accepts(_ url: URL) -> Bool {
        guard url.isFileURL, (try? TextSafety.fileName(url.lastPathComponent)) != nil else { return false }
        switch self {
        case .pdf: return url.pathExtension.lowercased() == "pdf"
        case .video: return MediaRecipe.h264.accepts(url.lastPathComponent)
        case .summary, .translation: return ["txt","md","markdown"].contains(url.pathExtension.lowercased())
        case .trial: return false
        case .media(let recipe): return recipe.accepts(url.lastPathComponent)
        }
    }
}

public enum ParallelPhase: String, Sendable {
    case preparing = "准备中", running = "处理中", paused = "暂停分配", assembling = "整理成品"
    case finished = "已完成", partial = "部分完成", failed = "未完成", cancelled = "已停止"
    public var ended: Bool { [.finished,.partial,.failed,.cancelled].contains(self) }
}

public struct ParallelWorker: Identifiable, Sendable {
    public let id: String
    public internal(set) var current: String?
    public internal(set) var status = "等待分配"
    public internal(set) var progress = 0.0
    public internal(set) var completed = 0
    public internal(set) var failures = 0
    public internal(set) var unavailable = false
    public internal(set) var lastError: String?
    public internal(set) var sent: Int64 = 0
    public internal(set) var received: Int64 = 0
    public var busy: Bool { current != nil }
}

public struct ParallelBatch: Identifiable, Sendable {
    public let id: UUID
    public let kind: ParallelTask
    public internal(set) var phase = ParallelPhase.preparing
    public internal(set) var workers: [ParallelWorker]
    public internal(set) var total = 0
    public internal(set) var completed = 0
    public internal(set) var retries = 0
    public internal(set) var blanks = 0
    public internal(set) var failedInputs = [URL]()
    public internal(set) var issue: String?
    public internal(set) var output: URL?
    public let started = Date()
    let startedUptime = ProcessInfo.processInfo.systemUptime
    var finalSeconds: Double?
    public internal(set) var ended: Date?
    public var participating: Int { workers.filter { $0.busy || $0.completed > 0 || $0.failures > 0 }.count }
    public var progress: Double {
        if phase == .finished || phase == .partial { return 1 }
        guard total > 0 else { return 0 }
        let active = workers.reduce(0.0) { $0 + $1.progress }
        return min(0.99, (Double(completed + failedInputs.count) + active) / Double(total))
    }
    public var transferred: Int64 { workers.reduce(0) { $0 + $1.sent + $1.received } }
    public var elapsed: Double { finalSeconds ?? max(0,ProcessInfo.processInfo.systemUptime - startedUptime) }
    public var throughput: Double { Double(completed) / max(0.001,elapsed) }
}

struct ParallelPiece {
    enum Payload {
        case imageOrVideo(URL, MediaRecipe, SourceStamp)
        case prompt(String)
    }
    let index: Int
    let label: String
    let payload: Payload
    var attempted = Set<String>()
    var error: String?
}

enum ParallelProduct {
    case file(URL), text(String)
}

struct ParallelDelivery {
    let file: URL?
    let name: String
}
