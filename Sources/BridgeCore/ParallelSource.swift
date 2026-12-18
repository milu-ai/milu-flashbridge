import Foundation
import CoreGraphics

/// Held until the final reader/writer has stopped, even if cancelled while
/// preparing a page or merging a movie. Publication is a separate, atomic
/// rename back on the mesh queue, after checking the batch identity.
final class ParallelStorage: @unchecked Sendable {
    let root: URL
    let destination: URL
    init(_ destination: URL) throws {
        guard destination.isFileURL else { throw BridgeError("请选择本机输出文件夹") }
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
        let folder = destination.resolvingSymlinksInPath()
        guard try DiskSpace.available(at:folder) >= 64_000_000 else { throw BridgeError("成品目录所在磁盘可用空间不足") }
        self.destination = folder
        root = try LocalFiles.scratch("Parallel",under:folder)
    }
    deinit { try? FileManager.default.removeItem(at:root) }
}

/// Only one producer reads the PDF or video at a time. Dispatching a prepared
/// unit does not block preparing the next one. At most two extra units are
/// buffered, irrespective of how long the document or video is.
final class ParallelSource: @unchecked Sendable {
    let storage: ParallelStorage
    let files: [URL]
    let kind: ParallelTask
    let count: Int
    private let contents: Contents
    private enum Contents {
        case trial(URL,SourceStamp)
        case pdf(CGPDFDocument,SourceStamp)
        case movie(ParallelVideo,SourceStamp)
        case text([String])
        case batch([SourceStamp?],MediaRecipe)
    }

    static func stamp(_ url:URL) throws -> SourceStamp {
        let (handle,stamp) = try MeshNode.openRegularFile(url)
        try handle.close()
        guard stamp.size > 0, stamp.size <= 536_870_912_000 else { throw BridgeError("源文件为空或过大") }
        return stamp
    }

    static func paragraphs(_ url:URL) throws -> [String] {
        let (handle,stamp) = try MeshNode.openRegularFile(url)
        defer { try? handle.close() }
        guard stamp.size <= 1_048_576, let bytes = try handle.read(upToCount:1_048_577),
              bytes.count == stamp.size, SourceStamp(handle) == stamp, let text = String(data:bytes,encoding:.utf8) else {
            throw BridgeError("请选择不超过 1 MiB 的 UTF-8 文本")
        }
        return try ParallelDocument.split(text)
    }

    init(_ kind: ParallelTask, files: [URL], workers: Int, destination: URL) async throws {
        guard workers > 0, files.count <= kind.inputLimit, kind == .trial || !files.isEmpty,
              files.allSatisfy(kind.accepts), Set(files).count == files.count else {
            throw BridgeError("文件数量或格式与所选任务不符")
        }
        self.files = files
        self.kind = kind
        let storage = try ParallelStorage(kind == .trial ? FileManager.default.temporaryDirectory : destination)
        self.storage = storage
        try Task.checkCancellation()
        switch kind {
        case .trial:
            let sample = storage.root.appendingPathComponent("Milu-4K.jpg")
            try autoreleasepool { try ParallelDocument.trialImage(at:sample) }
            contents = .trial(sample,try Self.stamp(sample))
            count = ParallelTask.trialUnits
        case .pdf:
            let stamp = try Self.stamp(files[0])
            let document = try ParallelDocument.open(files[0])
            contents = .pdf(document,stamp)
            count = document.numberOfPages
        case .video:
            let stamp = try Self.stamp(files[0])
            let video = try await ParallelVideo(url:files[0], workers:workers)
            contents = .movie(video,stamp)
            count = video.ranges.count
        case .summary, .translation:
            let parts = try Self.paragraphs(files[0])
            contents = .text(parts)
            count = parts.count
        case .media(let recipe):
            let stamps = try files.map { url -> SourceStamp? in
                try Task.checkCancellation()
                return try? Self.stamp(url)
            }
            contents = .batch(stamps,recipe)
            count = files.count
        }
    }

    private func checkSource(_ stamp: SourceStamp) throws {
        guard try Self.stamp(files[0]) == stamp else { throw BridgeError("源文件在处理期间有变化，已停止以免混用不同版本") }
    }

    func prepare(_ index: Int) async throws -> ParallelPiece {
        try Task.checkCancellation()
        let number = index + 1
        switch contents {
        case .trial(let image,let stamp):
            return .init(index:index,label:"4K 样图 \(number)",payload:.imageOrVideo(image,.preview,stamp))
        case .pdf(let document,let stamp):
            try checkSource(stamp)
            let url = storage.root.appendingPathComponent("Page-\(number).jpg")
            try autoreleasepool { try ParallelDocument.render(document,page:number,to:url) }
            try checkSource(stamp)
            return .init(index:index,label:"第 \(number) 页",payload:.imageOrVideo(url,.ocr,try Self.stamp(url)))
        case .movie(let video,let stamp):
            try checkSource(stamp)
            let url = storage.root.appendingPathComponent("Clip-\(number).mov")
            try await video.split(index,to:url)
            try checkSource(stamp)
            return .init(index:index,label:"视频第 \(number) 段",payload:.imageOrVideo(url,.h264,try Self.stamp(url)))
        case .text(let parts):
            let question = ParallelDocument.prompt(parts[index],summary:kind == .summary)
            return .init(index:index,label:"正文第 \(number) 段",payload:.prompt(question))
        case .batch(let stamps,let recipe):
            guard let stamp = stamps[index] else { throw BridgeError("文件不可读取或为空") }
            return .init(index:index,label:files[index].lastPathComponent,payload:.imageOrVideo(files[index],recipe,stamp))
        }
    }

    func releaseInput(_ piece: ParallelPiece) {
        if (kind == .pdf || kind == .video), case .imageOrVideo(let url,_,_) = piece.payload,
           url.deletingLastPathComponent().standardizedFileURL.path == storage.root.standardizedFileURL.path {
            try? FileManager.default.removeItem(at:url)
        }
    }

    private var stem: String {
        var value = files.first?.deletingPathExtension().lastPathComponent ?? "任务"
        while value.utf8.count > 164 { value.removeLast() }
        return value.isEmpty ? "任务" : value
    }

    /// Only batch media may have missing units. Documents and movies are
    /// always assembled completely in source order or not published at all.
    func assemble(_ products: [Int:ParallelProduct]) async throws -> ParallelDelivery {
        try Task.checkCancellation()
        guard (kind.isBatch && !products.isEmpty) || products.count == count else { throw BridgeError("仍有分片未回传") }
        let root = storage.root
        switch contents {
        case .trial:
            for i in 0..<count {
                guard case .file(let url) = products[i] else { throw BridgeError("试跑缺少回传图像") }
                try autoreleasepool { try ParallelDocument.validateTrial(url) }
            }
            return .init(file:nil,name:"")
        case .batch(_,let recipe):
            let folder = try LocalFiles.scratch("Results",under:root)
            for i in 0..<count {
                try Task.checkCancellation()
                guard case .file(let url) = products[i] else { continue }
                _ = try LocalFiles.deliver(url,name:recipe.outputName(files[i].lastPathComponent),in:folder)
            }
            return .init(file:folder,name:"麋鹿闪桥-"+recipe.title)
        case .movie(let movie,let stamp):
            try checkSource(stamp)
            let clips = try (0..<count).map { i -> URL in
                guard case .file(let url) = products[i] else { throw BridgeError("视频第 \(i+1) 段未回传") }
                return url
            }
            let output = root.appendingPathComponent("Joined.mov")
            try await movie.join(clips,to:output)
            try checkSource(stamp)
            return .init(file:output,name:stem+"-H264.mov")
        case .pdf, .text:
            let url = root.appendingPathComponent("Result.txt")
            try Data().write(to:url,options:.withoutOverwriting)
            let writer = try FileHandle(forWritingTo:url)
            defer { try? writer.close() }
            for i in 0..<count {
                try Task.checkCancellation()
                let line: String
                switch products[i] {
                case .file(let file):
                    guard try Self.stamp(file).size <= 2_097_152 else { throw BridgeError("第 \(i+1) 页文字量异常") }
                    line = try String(contentsOf:file,encoding:.utf8)
                case .text(let text): line = text
                case nil: throw BridgeError("缺少第 \(i+1) 份结果")
                }
                let header = kind == .pdf ? "第 \(i+1) 页\n" : kind == .summary ? "第 \(i+1) 段\n" : ""
                let text = line.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !text.isEmpty || kind == .pdf else { throw BridgeError("第 \(i+1) 段没有返回有效文字") }
                let value = header + (text.isEmpty ? "（未识别到文字）" : text) + "\n\n"
                try writer.write(contentsOf:Data(value.utf8))
            }
            try writer.synchronize()
            let suffix = kind == .pdf ? "-OCR" : kind == .summary ? "-摘要" : "-中文"
            return .init(file:url,name:stem+suffix+".txt")
        }
    }
}
