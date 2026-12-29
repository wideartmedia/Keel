// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AVFoundation
import Metal
import KeelCore
import VideoToolbox

public struct ExportSettings: Equatable, Sendable {
    public enum Codec: String, Sendable { case hevc, proRes422HQ, h264 }

    public enum Preset: String, CaseIterable, Sendable {
        case original
        case editing
        case social
    }

    public var codec = Codec.hevc
    /// Przepływność HEVC względem oryginału.
    public var bitrateScale = 1.2
    /// Szerokość wyniku; nil = pełna rozdzielczość źródła.
    public var width: Int?
    /// Zakres klatek; nil = cały klip.
    public var frames: Range<Int>?
    /// Położenie GPS trafia do wyniku tylko po wyraźnej zgodzie.
    public var keepLocation = false
    /// Film z obrazem przed i po obok siebie.
    public var comparison = false
    /// Napisy na filmie porównawczym.
    public var labels = ["BEFORE", "AFTER"]
    public init() {}

    public init(_ preset: Preset) {
        switch preset {
        case .original: break
        case .editing: codec = .proRes422HQ
        case .social: (codec, width) = (.h264, 1920)
        }
    }

    public var fileExtension: String { codec == .proRes422HQ ? "mov" : "mp4" }

    func size(of clip: ClipTelemetry) -> (width: Int, height: Int) {
        let wide = min(width ?? clip.width, clip.width) & ~3
        let high = wide * clip.height / clip.width
        return (wide, (comparison ? high / 2 : high) & ~1)
    }
}

/// Wstrzymywanie trwającego eksportu z innego wątku.
public final class ExportControl: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false
    public init() {}
    public var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue } }
    }

    func waitWhilePaused() async throws {
        while isPaused { try await Task.sleep(nanoseconds: 100_000_000) }
    }
}

public enum Exporter {
    /// Ile plików naraz obsłuży układ wideo. Pomiar: jeden eksport 4K HEVC zajmuje cały koder układu M4 Pro
    /// (46 kl./s, dwa równoległe po 23), a układy Max i Ultra mają co najmniej dwa kodery.
    public static func parallelLimit(_ codec: ExportSettings.Codec) -> Int {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var name = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0)
        let chip = String(cString: name)
        return codec != .hevc || chip.contains("Max") || chip.contains("Ultra") ? 2 : 1
    }

    /// Przepływność wyniku w bitach na sekundę.
    private static func bitrate(_ analysis: ClipAnalysis, _ settings: ExportSettings) -> Double {
        let clip = analysis.clip, size = settings.size(of: clip)
        let pixels = Double(size.width * size.height), area = pixels / Double(clip.width * clip.height)
        switch settings.codec {
        case .hevc:
            let source = max(Double(analysis.fileSize) * 8 / max(analysis.duration, 0.1), 20e6)
            return source * settings.bitrateScale * pow(area, 0.75)
        case .h264: return pixels * clip.frameRate * 0.15
        // ProRes 422 HQ ma ok. 3,55 bita na piksel, niezależnie od treści obrazu.
        case .proRes422HQ: return pixels * clip.frameRate * 3.55
        }
    }

    public static func expectedBytes(_ analysis: ClipAnalysis, _ settings: ExportSettings) -> Int64 {
        let count = settings.frames?.count ?? analysis.clip.videoTimes.count
        return Int64(bitrate(analysis, settings) * Double(count) / analysis.clip.frameRate / 8)
    }

    /// Czy plik ma w metadanych położenie GPS.
    public static func hasLocation(_ url: URL) async -> Bool {
        ((try? await AVURLAsset(url: url).load(.metadata)) ?? []).contains(where: isLocation)
    }

    public static func export(_ analysis: ClipAnalysis, plan: StabilizationPlan, settings: ExportSettings, to destination: URL,
                              control: ExportControl = ExportControl(), progress: @escaping (Double) -> Void = { _ in }) async throws {
        guard !isSameFile(analysis.url, destination) else { throw EngineError.cannotReplaceSource }
        guard FileManager.default.isWritableFile(atPath: destination.deletingLastPathComponent().path) else { throw EngineError.folderNotWritable }
        let work = try WorkDirectory()
        defer { work.remove() }
        let asset = AVURLAsset(url: analysis.url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let description = try await video.load(.formatDescriptions).first else { throw ClipError.unreadable }
        let clip = analysis.clip
        let frames = (settings.frames ?? 0..<clip.videoTimes.count).clamped(to: 0..<clip.videoTimes.count)
        guard !frames.isEmpty else { throw EngineError.exportFailed(.emptyRange) }
        try checkSpace(expectedBytes(analysis, settings), at: [work.url, destination.deletingLastPathComponent()])

        let extensions = CMFormatDescriptionGetExtensions(description) as? [String: Any] ?? [:]
        let tenBit = (extensions["BitsPerComponent"] as? Int ?? 8) > 8
        let pixelFormat = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        func surface(_ format: OSType) -> [String: Any] {
            [kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferMetalCompatibilityKey as String: true,
             kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: surface(pixelFormat))
        output.alwaysCopiesSampleData = false
        reader.add(output)
        let half = 0.5 / clip.frameRate
        let start = clip.videoTimes[frames.lowerBound]
        if settings.frames != nil {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: max(start - half, 0), preferredTimescale: 600_000),
                                           end: CMTime(seconds: clip.videoTimes[frames.upperBound - 1] + half, preferredTimescale: 600_000))
        }

        let (width, height) = settings.size(of: clip)
        let file = work.url.appendingPathComponent("wynik").appendingPathExtension(settings.fileExtension)
        let writer = try AVAssetWriter(outputURL: file, fileType: settings.codec == .proRes422HQ ? .mov : .mp4)
        writer.metadata = try await metadata(asset, keepLocation: settings.keepLocation)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: compression(
            settings.codec, width, height, bitrate(analysis, settings), clip.frameRate, tenBit, extensions))
        input.expectsMediaDataInRealTime = false
        input.transform = try await video.load(.preferredTransform)
        input.mediaTimeScale = try await video.load(.naturalTimeScale)
        var target = surface(settings.codec == .h264 ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : pixelFormat)
        target[kCVPixelBufferWidthKey as String] = width
        target[kCVPixelBufferHeightKey as String] = height
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: target)
        writer.add(input)
        let sounds = settings.frames == nil ? try await copySound(asset, reader, writer) : []

        let renderer = try WarpRenderer()
        var untouched = StabilizationSettings()
        (untouched.intensity, untouched.lensEnabled) = (0, false)
        let original = settings.comparison ? analysis.plan(untouched) : nil
        guard reader.startReading(), writer.startWriting() else {
            throw EngineError.exportFailed((reader.error ?? writer.error).map { .system($0.localizedDescription) } ?? .start)
        }
        let origin = settings.frames == nil ? CMTime.zero : CMTime(seconds: start, preferredTimescale: 600_000)
        writer.startSession(atSourceTime: origin)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await writeVideo(output, input, adaptor, renderer, clip, plan, original, original.map { _ in ComparisonLabels(settings.labels) }, frames.count, control, progress)
                }
                for (from, to) in sounds { group.addTask { try await pump(from, to) } }
                try await group.waitForAll()
            }
            guard reader.status != .failed else { throw EngineError.exportFailed(.decoding) }
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw EngineError.exportFailed(writer.error.map { .system($0.localizedDescription) } ?? .writing)
            }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
        try Task.checkCancellation()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: file)
        } else {
            try FileManager.default.moveItem(at: file, to: destination)
        }
        progress(1)
    }

    private static func writeVideo(_ output: AVAssetReaderTrackOutput, _ input: AVAssetWriterInput,
                                   _ adaptor: AVAssetWriterInputPixelBufferAdaptor, _ renderer: WarpRenderer, _ clip: ClipTelemetry,
                                   _ plan: StabilizationPlan, _ original: StabilizationPlan?, _ labels: ComparisonLabels?, _ total: Int,
                                   _ control: ExportControl, _ progress: (Double) -> Void) async throws {
        var pending: [(commands: MTLCommandBuffer, image: CVPixelBuffer, time: CMTime)] = []
        var written = 0
        func finishOldest() async throws {
            let item = pending.removeFirst()
            await item.commands.completed()
            guard item.commands.status == .completed else { throw EngineError.renderFailed }
            labels?.draw(on: item.image)
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            guard adaptor.append(item.image, withPresentationTime: item.time) else {
                throw EngineError.exportFailed(.frame)
            }
            written += 1
            progress(min(Double(written) / Double(max(total, 1)), 1))
        }
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            try await control.waitWhilePaused()
            guard let source = CMSampleBufferGetImageBuffer(sample), let pool = adaptor.pixelBufferPool else { continue }
            var target: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target) == kCVReturnSuccess, let target else {
                throw EngineError.renderFailed
            }
            CVBufferPropagateAttachments(source, target)
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            let frame = clip.frameIndex(at: time.seconds)
            // Kolejka GPU wykonuje polecenia po kolei, więc wystarczy czekać na ostatnie z nich.
            if let original { _ = try renderer.render(source, to: target, warp: original.warp(frame), plan: original, half: 0) }
            pending.append((try renderer.render(source, to: target, warp: plan.warp(frame), plan: plan, half: original == nil ? nil : 1), target, time))
            if pending.count >= 4 { try await finishOldest() }
        }
        while !pending.isEmpty { try await finishOldest() }
        renderer.flush()
        input.markAsFinished()
    }

    private static func pump(_ from: AVAssetReaderTrackOutput, _ to: AVAssetWriterInput) async throws {
        while let sample = from.copyNextSampleBuffer() {
            while !to.isReadyForMoreMediaData {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard to.append(sample) else { throw EngineError.exportFailed(.audio) }
        }
        to.markAsFinished()
    }

    private static func copySound(_ asset: AVAsset, _ reader: AVAssetReader, _ writer: AVAssetWriter) async throws
        -> [(AVAssetReaderTrackOutput, AVAssetWriterInput)] {
        var result: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil,
                                           sourceFormatHint: try await track.load(.formatDescriptions).first)
            guard reader.canAdd(output), writer.canAdd(input) else { continue }
            reader.add(output)
            writer.add(input)
            result.append((output, input))
        }
        return result
    }

    private static func compression(_ codec: ExportSettings.Codec, _ width: Int, _ height: Int, _ bitrate: Double,
                                    _ frameRate: Double, _ tenBit: Bool, _ source: [String: Any]) -> [String: Any] {
        var settings: [String: Any] = [AVVideoWidthKey: width, AVVideoHeightKey: height,
                                       AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : codec == .h264 ? .h264 : .proRes422HQ]
        // Oznaczenie kolorów przechodzi ze źródła bez zmian, bo piksele nie zmieniają przestrzeni barw.
        if let primaries = source["CVImageBufferColorPrimaries"], let transfer = source["CVImageBufferTransferFunction"],
           let matrix = source["CVImageBufferYCbCrMatrix"] {
            settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer,
                                                   AVVideoYCbCrMatrixKey: matrix]
        }
        if codec != .proRes422HQ {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: Int(bitrate),
                AVVideoProfileLevelKey: codec == .h264 ? AVVideoProfileLevelH264HighAutoLevel : (tenBit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String,
                AVVideoExpectedSourceFrameRateKey: Int(frameRate.rounded()),
                AVVideoMaxKeyFrameIntervalDurationKey: 1.0
            ] as [String: Any]
        }
        return settings
    }

    private static func metadata(_ asset: AVAsset, keepLocation: Bool) async throws -> [AVMetadataItem] {
        var items = try await asset.load(.metadata).filter { keepLocation || !isLocation($0) }
        if let date = try await asset.load(.creationDate), let copy = date.mutableCopy() as? AVMutableMetadataItem,
           !items.contains(where: { $0.commonKey == .commonKeyCreationDate }) {
            copy.identifier = .commonIdentifierCreationDate
            items.append(copy)
        }
        return items
    }

    private static func isLocation(_ item: AVMetadataItem) -> Bool {
        let name = item.identifier?.rawValue.lowercased() ?? ""
        return item.commonKey == .commonKeyLocation || ["location", "xyz", "loci"].contains(where: name.contains)
    }

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let ids = [a, b].map { try? $0.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier }
        if let first = ids[0], let second = ids[1] { return first.isEqual(second) }
        return a.resolvingSymlinksInPath().standardizedFileURL == b.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func checkSpace(_ bytes: Int64, at places: [URL]) throws {
        for place in places {
            let free = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            if let free, free > 0, free < bytes + 500_000_000 { throw EngineError.noSpace(needed: bytes) }
        }
    }
}
