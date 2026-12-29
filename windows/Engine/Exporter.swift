// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore
import KeelNative

public struct ExportSettings: Sendable {
    public enum Preset: String, Sendable { case original, editing, social }

    public var preset = Preset.original
    /// Zakres klatek; nil = cały klip.
    public var frames: Range<Int>?
    /// Napisy przed i po; ustawione oznaczają film porównawczy.
    public var labels: [String]?

    public init(_ preset: Preset = .original) { self.preset = preset }

    var hevc: Bool { preset != .social }

    func size(of clip: ClipTelemetry) -> (width: Int, height: Int) {
        let wide = (preset == .social ? min(1920, clip.width) : clip.width) & ~3
        let high = wide * clip.height / clip.width
        return (wide, (labels != nil ? high / 2 : high) & ~1)
    }

    /// Przepływność wyniku w bitach na sekundę. Do montażu każda klatka jest kluczowa, stąd większy zapas.
    func bitrate(_ analysis: ClipAnalysis) -> Double {
        let clip = analysis.clip, size = size(of: clip), pixels = Double(size.width * size.height)
        guard hevc else { return pixels * clip.frameRate * 0.15 }
        let source = max(Double(analysis.fileSize) * 8 / max(analysis.duration, 0.1), 20e6)
        return min(source * (preset == .editing ? 3 : 1.2) * pow(pixels / Double(clip.width * clip.height), 0.75), 800e6)
    }
}

public enum Exporter {
    public static func expectedBytes(_ analysis: ClipAnalysis, _ settings: ExportSettings) -> Int64 {
        let count = settings.frames?.count ?? analysis.clip.videoTimes.count
        return Int64(settings.bitrate(analysis) * Double(count) / analysis.clip.frameRate / 8)
    }

    /// Prawda oznacza, że komputer nie ma 10-bitowego kodera HEVC i wynik ma 8 bitów.
    @discardableResult
    public static func export(_ analysis: ClipAnalysis, plan: StabilizationPlan, settings: ExportSettings, to destination: URL,
                              stop: Cancellation = Cancellation(), progress: @escaping (Double) -> Void = { _ in }) throws -> Bool {
        let folder = destination.deletingLastPathComponent()
        guard kn_same_file(analysis.url.path, destination.path) == 0 else { throw EngineError.cannotReplaceSource }
        guard kn_folder_writable(folder.path) != 0 else { throw EngineError.folderNotWritable }
        let work = try WorkDirectory()
        defer { work.remove() }
        let clip = analysis.clip, total = clip.videoTimes.count
        let frames = (settings.frames ?? 0..<total).clamped(to: 0..<total)
        guard !frames.isEmpty else { throw EngineError.exportFailed(.emptyRange) }
        let bytes = expectedBytes(analysis, settings)
        for place in [work.url, folder] {
            let free = kn_free_space(place.path)
            if free >= 0, free < bytes + 500_000_000 { throw EngineError.noSpace(needed: bytes) }
        }

        let device = try Device(), reader = try VideoReader(analysis.url, device: device)
        let file = work.url.appendingPathComponent("result.mp4")
        let reduced = try write(analysis, plan, settings, frames, reader, file, stop, progress)
        try stop.check()
        MovieDate.copy(from: analysis.url, to: file)
        guard kn_deliver(file.path, destination.path) == 0 else { throw EngineError.exportFailed(.writing) }
        progress(1)
        return reduced
    }

    private static func write(_ analysis: ClipAnalysis, _ plan: StabilizationPlan, _ settings: ExportSettings, _ frames: Range<Int>,
                              _ reader: VideoReader, _ file: URL, _ stop: Cancellation, _ progress: (Double) -> Void) throws -> Bool {
        let clip = analysis.clip, sourceDeep = reader.info.ten_bit != 0
        let (width, height) = settings.size(of: clip)
        var deep = sourceDeep && settings.hevc
        let writer: OpaquePointer
        do {
            writer = try open(analysis, settings, reader, file, width, height, deep)
        } catch EngineError.noEncoder where deep {
            deep = false
            try? FileManager.default.removeItem(at: file)
            writer = try open(analysis, settings, reader, file, width, height, deep)
        }
        defer { kn_writer_close(writer) }
        var untouched = StabilizationSettings()
        (untouched.intensity, untouched.lensEnabled) = (0, false)
        let original = settings.labels == nil ? nil : analysis.plan(untouched)
        let half = 0.5 / clip.frameRate, start = clip.videoTimes[frames.lowerBound], end = clip.videoTimes[frames.upperBound - 1]
        let outWidth = original == nil ? width : width / 2
        if frames.lowerBound > 0 { try reader.seek(start) }
        var written = 0
        while let time = try reader.next() {
            try stop.waitWhilePaused()
            guard time >= start - half else { continue }
            guard time <= end + half else { break }
            let frame = clip.frameIndex(at: time), image = try reader.frame()
            func parameters(_ plan: StabilizationPlan, _ half: Int) -> WarpParameters {
                WarpParameters(plan, frame: frame, width: outWidth, height: height, sourceTenBit: sourceDeep, tenBit: deep, half: half)
            }
            let status = parameters(plan, original == nil ? 0 : 1).use { after in
                original.map { original in parameters(original, 0).use { kn_writer_add(writer, image.handle, after, $0, time - start) } }
                    ?? kn_writer_add(writer, image.handle, after, nil, time - start)
            }
            try check(Int32(status))
            written += 1
            progress(min(Double(written) / Double(frames.count), 1))
        }
        guard written > 0 else { throw EngineError.exportFailed(.decoding) }
        try check(Int32(kn_writer_finish(writer)))
        return sourceDeep && settings.hevc && !deep
    }

    private static func open(_ analysis: ClipAnalysis, _ settings: ExportSettings, _ reader: VideoReader, _ file: URL,
                             _ width: Int, _ height: Int, _ deep: Bool) throws -> OpaquePointer {
        let labels = settings.labels ?? []
        return try file.path.withCString { file in try analysis.url.path.withCString { sound in
            try (labels.first ?? "").withCString { before in try (labels.last ?? "").withCString { after in
                var options = KNWriterOptions()
                options.destination = file
                options.sound = settings.frames == nil ? sound : nil
                if labels.count == 2 { (options.label_before, options.label_after) = (before, after) }
                (options.width, options.height) = (Int32(width), Int32(height))
                (options.hevc, options.ten_bit) = (settings.hevc ? 1 : 0, deep ? 1 : 0)
                options.keyframe_interval = settings.preset == .editing ? 1 : Int32(analysis.clip.frameRate.rounded())
                (options.frame_rate, options.bitrate) = (analysis.clip.frameRate, settings.bitrate(analysis))
                var writer: OpaquePointer?
                try check(Int32(kn_writer_open(reader.device.handle, reader.handle, &options, &writer)))
                guard let writer else { throw EngineError.exportFailed(.start) }
                return writer
            } }
        } }
    }
}

/// Data nagrania z nagłówka filmu: przepisywana do wyniku i odczytywana bez pełnej analizy pliku.
enum MovieDate {
    static func copy(from source: URL, to target: URL) {
        guard let from = header(source), let to = header(target), from.wide == to.wide,
              let reader = try? FileHandle(forReadingFrom: source), let writer = try? FileHandle(forUpdating: target) else { return }
        defer { try? reader.close(); try? writer.close() }
        let length = from.wide ? 8 : 4
        guard (try? reader.seek(toOffset: from.offset)) != nil, let date = try? reader.read(upToCount: length), date.count == length,
              (try? writer.seek(toOffset: to.offset)) != nil else { return }
        try? writer.write(contentsOf: date)
    }

    /// Położenie daty w ramce mvhd.
    private static func header(_ url: URL) -> (offset: UInt64, wide: Bool)? {
        guard let file = try? FileHandle(forReadingFrom: url), let end = try? file.seekToEnd() else { return nil }
        defer { try? file.close() }
        var position: UInt64 = 0, limit = end
        for _ in 0..<4096 {
            guard position + 16 <= limit, (try? file.seek(toOffset: position)) != nil, let head = try? file.read(upToCount: 16), head.count == 16 else { return nil }
            let bytes = [UInt8](head)
            var size = bytes[0..<4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }, content: UInt64 = 8
            if size == 1 { (size, content) = (bytes[8..<16].reduce(0) { $0 << 8 | UInt64($1) }, 16) }
            if size == 0 { size = limit - position }
            guard size >= content, size <= limit - position else { return nil }
            switch String(decoding: bytes[4..<8], as: UTF8.self) {
            case "moov": (position, limit) = (position + content, position + size)
            case "mvhd": return content == 8 ? (position + 12, bytes[8] == 1) : nil
            default: position += size
            }
        }
        return nil
    }
}
