// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AVFoundation
import VideoToolbox
import KeelCore
import KeelEngine

/// Pomiar jakości gotowego obrazu, bez udziału żyroskopu. Długości w pikselach przy szerokości 1280.
struct ImageQuality {
    /// Trzecia różnica położenia tego samego punktu, mediana po kadrze: drżenie. Stała paralaksa się w niej znosi.
    var jerk: [Double] = []
    /// Druga różnica: gładkość toru kamery.
    var acceleration: [Double] = []
    /// Przesunięcie obrazu między klatkami.
    var motion: [SIMD2<Double>] = []
    var sharpness: [Double] = []
    var fidelity: [Double] = []

    static func + (a: ImageQuality, b: ImageQuality) -> ImageQuality {
        ImageQuality(jerk: a.jerk + b.jerk, acceleration: a.acceleration + b.acceleration, motion: a.motion + b.motion,
                     sharpness: a.sharpness + b.sharpness, fidelity: a.fidelity + b.fidelity)
    }

    /// Skuteczna wartość ruchu obrazu w paśmie częstotliwości, z odcinków po 128 klatek z oknem Hanna.
    func band(_ low: Double, _ high: Double, _ frameRate: Double) -> Double {
        let size = 128
        var power = 0.0, blocks = 0.0
        for start in stride(from: 0, through: motion.count - size, by: size) {
            let part = Array(motion[start..<start + size])
            let mean = part.reduce(SIMD2(), +) / Double(size)
            blocks += 1
            for k in 1..<size / 2 where Double(k) * frameRate / Double(size) >= low && Double(k) * frameRate / Double(size) < high {
                var re = SIMD2<Double>(), im = SIMD2<Double>()
                for (n, v) in part.enumerated() {
                    let hann = 0.5 - 0.5 * cos(2 * .pi * Double(n) / Double(size)), angle = 2 * .pi * Double(k * n) / Double(size)
                    re += (v - mean) * hann * cos(angle)
                    im += (v - mean) * hann * sin(angle)
                }
                power += 2 * (re * re + im * im).sum() / (0.375 * Double(size * size))
            }
        }
        return blocks > 0 ? (power / blocks).squareRoot() : 0
    }
}

final class QualityMeter {
    private var chain: [Pyramid] = []
    private var previous: [UInt8] = []
    private(set) var result = ImageQuality()

    func add(_ image: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0)?.assumingMemoryBound(to: UInt8.self) else { return }
        chain.append(Pyramid(luma: base, stride: stride, width: width, height: height, count: 5))
        var sample: [UInt8] = []
        sample.reserveCapacity(width * height / 9)
        for y in Swift.stride(from: 0, to: height, by: 3) { for x in Swift.stride(from: 0, to: width, by: 3) { sample.append(base[y * stride + x]) } }
        if previous.count == sample.count {
            let error = zip(sample, previous).reduce(0) { $0 + (Int($1.0) - Int($1.1)) * (Int($1.0) - Int($1.1)) }
            result.fidelity.append(10 * log10(65025 / max(Double(error) / Double(sample.count), 0.01)))
        }
        previous = sample
        guard chain.count == 4 else { return }
        track()
        chain.removeFirst()
    }

    func addSharpness(_ image: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0) / 2
        guard let p = CVPixelBufferGetBaseAddressOfPlane(image, 0)?.assumingMemoryBound(to: UInt16.self) else { return }
        var sum = 0.0, square = 0.0, count = 0.0
        for y in Swift.stride(from: height / 5, to: height * 4 / 5, by: 2) {
            for x in Swift.stride(from: width / 5, to: width * 4 / 5, by: 2) {
                let i = y * stride + x
                let v = (4 * Double(p[i]) - Double(p[i - 1]) - Double(p[i + 1]) - Double(p[i - stride]) - Double(p[i + stride])) / 256
                (sum, square, count) = (sum + v, square + v * v, count + 1)
            }
        }
        result.sharpness.append(square / count - (sum / count) * (sum / count))
    }

    private func track() {
        let points = FeatureTracker.corners(chain[0], cell: 80), images = chain
        var paths = [[SIMD2<Float>]](repeating: [], count: points.count)
        paths.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: points.count) { n in
                var path = [points[n]]
                for i in 0..<3 {
                    guard let next = FeatureTracker.track(path[i], from: images[i], to: images[i + 1]) else { return }
                    path.append(next)
                }
                slots[n] = path
            }
        }
        let found = paths.filter { $0.count == 4 }
        guard found.count >= 12 else { return }
        func median(_ value: ([SIMD2<Float>]) -> SIMD2<Float>) -> SIMD2<Double> {
            let v = found.map(value)
            return SIMD2(percentile(v.map { Double($0.x) }, 0.5), percentile(v.map { Double($0.y) }, 0.5))
        }
        let third = median { $0[3] - $0[2] * 3 + $0[1] * 3 - $0[0] }, second = median { $0[2] - $0[1] * 2 + $0[0] }
        result.jerk.append(hypot(third.x, third.y))
        result.acceleration.append(hypot(second.x, second.y))
        result.motion.append(median { $0[1] - $0[0] })
    }
}

enum Measure {
    static func pixelBuffer(_ width: Int, _ height: Int, _ format: OSType) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, format, [kCVPixelBufferMetalCompatibilityKey: true,
                                                         kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &buffer)
        guard let buffer else { throw EngineError.renderFailed }
        return buffer
    }

    /// Mierzy film z pliku, a z planem to, co silnik z niego zrobi. Zakres jest dzielony na równoległe części.
    static func video(_ url: URL, from: Double, to: Double, plan: (StabilizationPlan, ClipTelemetry)? = nil) async throws
        -> (quality: ImageQuality, frameRate: Double) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ClipError.unreadable }
        let size = try await track.load(.naturalSize), rate = Double(try await track.load(.nominalFrameRate))
        let end = min(to, try await asset.load(.duration).seconds), parts = 4
        let pieces = try await withThrowingTaskGroup(of: (Int, ImageQuality).self) { group in
            for n in 0..<parts {
                let a = from + (end - from) * Double(n) / Double(parts), b = from + (end - from) * Double(n + 1) / Double(parts)
                group.addTask { (n, try read(asset, track, size, a, b, rate, plan)) }
            }
            return try await group.reduce(into: [Int: ImageQuality]()) { $0[$1.0] = $1.1 }
        }
        return ((0..<parts).compactMap { pieces[$0] }.reduce(ImageQuality(), +), rate)
    }

    private static func read(_ asset: AVAsset, _ track: AVAssetTrack, _ size: CGSize, _ from: Double, _ to: Double, _ rate: Double,
                             _ plan: (StabilizationPlan, ClipTelemetry)?) throws -> ImageQuality {
        let ten = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, eight = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: ten, kCVPixelBufferMetalCompatibilityKey as String: true])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600_000), end: CMTime(seconds: to, preferredTimescale: 600_000))
        guard reader.startReading() else { throw ClipError.unreadable }
        let small = try pixelBuffer(1280, Int(1280 * size.height / size.width) & ~1, eight)
        let half = try pixelBuffer(1280, Int(1280 * size.height / size.width) & ~1, ten), full = try pixelBuffer(Int(size.width), Int(size.height), ten)
        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        guard let session else { throw EngineError.renderFailed }
        let renderer = try plan.map { _ in try WarpRenderer() }, meter = QualityMeter()
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
            let sharp = count % Int(rate.rounded()) == 0
            var source = image
            if let (plan, clip) = plan, let renderer {
                let warp = plan.warp(clip.frameIndex(at: CMSampleBufferGetPresentationTimeStamp(sample).seconds))
                try renderer.render(image, to: half, warp: warp, plan: plan).waitUntilCompleted()
                source = half
                if sharp { try renderer.render(image, to: full, warp: warp, plan: plan).waitUntilCompleted() }
            }
            if sharp { meter.addSharpness(plan == nil ? image : full) }
            guard VTPixelTransferSessionTransferImage(session, from: source, to: small) == noErr else { throw EngineError.renderFailed }
            meter.add(small)
            count += 1
        }
        return meter.result
    }

    /// Dopasowuje rzut gotowego filmu do obiektywu znanego z innego klipu tej samej kamery. Przy złym rzucie punkty
    /// nie poruszają się jak na obracającej się kamerze, więc najmniejsza reszta wskazuje korekcję obiektywu i zoom.
    static func projection(_ url: URL, lens clip: ClipTelemetry, times: [Double]) async throws -> [(correction: Double, zoom: Double, residual: Double)] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ClipError.unreadable }
        let size = try await track.load(.naturalSize)
        let width = 1920, height = Int(1920 * size.height / size.width) & ~1
        var pairs: [[(SIMD2<Double>, SIMD2<Double>)]] = []
        for time in times {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: time, preferredTimescale: 600_000), duration: CMTime(seconds: 0.25, preferredTimescale: 600_000))
            guard reader.startReading() else { continue }
            var images: [Pyramid] = []
            while let sample = output.copyNextSampleBuffer(), let image = CMSampleBufferGetImageBuffer(sample) {
                CVPixelBufferLockBaseAddress(image, .readOnly)
                images.append(Pyramid(luma: CVPixelBufferGetBaseAddressOfPlane(image, 0)!.assumingMemoryBound(to: UInt8.self),
                                      stride: CVPixelBufferGetBytesPerRowOfPlane(image, 0), width: width, height: height, count: 5))
                CVPixelBufferUnlockBaseAddress(image, .readOnly)
            }
            guard images.count > 6 else { continue }
            var matches: [(SIMD2<Double>, SIMD2<Double>)] = []
            for start in FeatureTracker.corners(images[0], cell: 60) {
                var p: SIMD2<Float>? = start
                for i in 0..<6 { p = p.flatMap { FeatureTracker.track($0, from: images[i], to: images[i + 1]) } }
                let center = SIMD2(Double(width - 1) / 2, Double(height - 1) / 2)
                if let p { matches.append((SIMD2(Double(start.x), Double(start.y)) - center, SIMD2(Double(p.x), Double(p.y)) - center)) }
            }
            if matches.count > 80 { pairs.append(matches) }
        }
        let scale = Double(width) / Double(clip.width)
        let lens = LensModel(focal: clip.focalLength * scale, width: width, height: height, k: clip.distortion)
        var found: [(Double, Double, Double)] = []
        for correction in stride(from: 0.0, through: 1, by: 0.1) {
            let map = OutputProjection(lens: lens, correction: correction)
            for zoom in stride(from: 0.4, through: 1.5, by: 0.05) {
                func ray(_ p: SIMD2<Double>) -> Vector3 {
                    let d = p / (lens.focal * zoom), r = (d * d).sum().squareRoot()
                    let theta = map.angle(at: r)
                    return r < 1e-9 ? Vector3(0, 0, 1) : Vector3(d.x / r * sin(theta), d.y / r * sin(theta), cos(theta))
                }
                let residuals = pairs.compactMap { pair in
                    RotationSolver.solve(pair.map { ray($0.0) }, pair.map { ray($0.1) }, pixel: 1 / (lens.focal * zoom)).map {
                        $0.residual * Double(pair.count) / Double(max($0.inliers, 1)) }
                }
                if residuals.count > pairs.count / 2 { found.append((correction, zoom, percentile(residuals, 0.5))) }
            }
        }
        return found.sorted { $0.2 < $1.2 }
    }
}
