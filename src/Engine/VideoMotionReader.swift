// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AVFoundation
import KeelCore

private final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int
    private let report: (Double) -> Void
    private var done = 0

    init(total: Int, report: @escaping (Double) -> Void) { (self.total, self.report) = (total, report) }

    func advance() {
        lock.lock()
        done += 1
        let value = Double(done) / Double(total)
        lock.unlock()
        report(min(value, 1))
    }
}

/// Śledzenie punktów w wybranych zakresach klatek. Dekodowanie i skalowanie wykonuje sprzętowo VideoToolbox.
public struct VideoMotionReader: @unchecked Sendable {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let clip: ClipTelemetry
    let workWidth: Int

    public init(url: URL, clip: ClipTelemetry, workWidth: Int = 1280) async throws {
        asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ClipError.unreadable }
        self.track = track
        self.clip = clip
        self.workWidth = workWidth
    }

    /// Dopasowania dla każdej pary (i, i+1), gdzie i należy do zakresu.
    public func matches(_ ranges: [Range<Int>], progress: @escaping (Double) -> Void = { _ in }) async throws -> [[FrameMatches]] {
        let total = max(ranges.reduce(0) { $0 + $1.count }, 1)
        let counter = ProgressCounter(total: total, report: progress)
        // Cztery dekodery naraz: sprzęt ma zapas, a budowa piramid jest jednowątkowa.
        return try await withThrowingTaskGroup(of: (Int, [FrameMatches]).self) { group in
            var result = [[FrameMatches]](repeating: [], count: ranges.count)
            var next = 0
            func launch() {
                guard next < ranges.count else { return }
                let index = next
                next += 1
                group.addTask { (index, try read(ranges[index]) { counter.advance() }) }
            }
            for _ in 0..<4 { launch() }
            while let (index, matches) = try await group.next() {
                result[index] = matches
                launch()
            }
            return result
        }
    }

    private func read(_ range: Range<Int>, progress: () -> Void) throws -> [FrameMatches] {
        guard let reader = try? AVAssetReader(asset: asset), clip.videoTimes.indices.contains(range.lowerBound) else {
            throw ClipError.unreadable
        }
        let workHeight = workWidth * clip.height / clip.width
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey as String: workWidth, kCVPixelBufferHeightKey as String: workHeight])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        let last = min(range.upperBound, clip.videoTimes.count - 1)
        let half = 0.5 / clip.frameRate
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(clip.videoTimes[range.lowerBound] - half, 0), preferredTimescale: 600_000),
            end: CMTime(seconds: clip.videoTimes[last] + half, preferredTimescale: 600_000))
        guard reader.startReading() else { throw ClipError.unreadable }
        defer { reader.cancelReading() }

        let scale = Double(workWidth) / Double(clip.width)
        let lens = LensModel(focal: clip.focalLength * scale, width: workWidth, height: workHeight, k: clip.distortion)
        var previous: (frame: Int, image: Pyramid)?
        var result: [FrameMatches] = []
        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { throw CancellationError() }
            guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let frame = clip.frameIndex(at: time)
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { continue }
            let pyramid = Pyramid(luma: base.assumingMemoryBound(to: UInt8.self),
                                  stride: CVPixelBufferGetBytesPerRowOfPlane(image, 0),
                                  width: CVPixelBufferGetWidthOfPlane(image, 0),
                                  height: CVPixelBufferGetHeightOfPlane(image, 0), count: 5)
            if let previous, frame == previous.frame + 1 {
                result.append(track(previous.image, pyramid, previous.frame, lens, Double(workHeight)))
                progress()
            }
            previous = (frame, pyramid)
        }
        guard reader.status != .failed else { throw ClipError.damaged(.decoding) }
        return result
    }

    private func track(_ a: Pyramid, _ b: Pyramid, _ frame: Int, _ lens: LensModel, _ height: Double) -> FrameMatches {
        let points = FeatureTracker.corners(a, cell: 56)
        var moved = [SIMD2<Float>?](repeating: nil, count: points.count)
        moved.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: points.count) { slots[$0] = FeatureTracker.track(points[$0], from: a, to: b) }
        }
        var m = FrameMatches(frame: frame, from: [], to: [], fromRow: [], toRow: [], pixel: 1 / lens.focal)
        for (p, q) in zip(points, moved) {
            guard let q else { continue }
            m.from.append(lens.ray(SIMD2(Double(p.x), Double(p.y))))
            m.to.append(lens.ray(SIMD2(Double(q.x), Double(q.y))))
            m.fromRow.append((Double(p.y) + 0.5) / height)
            m.toRow.append((Double(q.y) + 0.5) / height)
        }
        return m
    }
}
