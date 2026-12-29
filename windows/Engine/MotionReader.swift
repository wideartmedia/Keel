// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Dispatch
import Foundation
import KeelCore

/// Wykonuje zadania na kilku wątkach i oddaje wyniki w kolejności; pierwszy błąd przerywa resztę.
func parallel<T>(_ count: Int, workers: Int, _ work: @escaping (Int) throws -> T) throws -> [T] {
    let lock = NSLock()
    var results = [T?](repeating: nil, count: count), next = 0, failure: Error?
    DispatchQueue.concurrentPerform(iterations: min(workers, max(count, 1))) { _ in
        while true {
            let index: Int? = lock.withLock {
                guard failure == nil, next < count else { return nil }
                next += 1
                return next - 1
            }
            guard let index else { return }
            do {
                let value = try work(index)
                lock.withLock { results[index] = value }
            } catch {
                lock.withLock { failure = failure ?? error }
            }
        }
    }
    if let failure { throw failure }
    return results.compactMap { $0 }
}

/// Śledzenie punktów w wybranych zakresach klatek. Dekodowanie i pomniejszanie wykonuje karta graficzna.
struct MotionReader {
    let url: URL
    let clip: ClipTelemetry
    let stop: Cancellation
    var workWidth = 1280

    /// Dopasowania dla każdej pary (i, i+1), gdzie i należy do zakresu.
    func matches(_ ranges: [Range<Int>], progress: @escaping (Double) -> Void) throws -> [[FrameMatches]] {
        let total = Double(max(ranges.reduce(0) { $0 + $1.count }, 1)), lock = NSLock()
        var done = 0.0
        return try parallel(ranges.count, workers: 4) { index in
            try read(ranges[index]) {
                let value: Double = lock.withLock { done += 1; return done / total }
                progress(min(value, 1))
            }
        }
    }

    private func read(_ range: Range<Int>, step: () -> Void) throws -> [FrameMatches] {
        guard clip.videoTimes.indices.contains(range.lowerBound) else { throw ClipError.unreadable }
        // Osobne urządzenie na dekoder, bo wspólny kontekst GPU ustawiałby je w kolejkę.
        let reader = try VideoReader(url, device: Device())
        let height = workWidth * clip.height / clip.width
        let last = min(range.upperBound, clip.videoTimes.count - 1), half = 0.5 / clip.frameRate
        let lens = LensModel(focal: clip.focalLength * Double(workWidth) / Double(clip.width), width: workWidth, height: height, k: clip.distortion)
        try reader.seek(clip.videoTimes[range.lowerBound])
        var previous: (frame: Int, image: Pyramid)?
        var result: [FrameMatches] = []
        while let time = try reader.next() {
            try stop.check()
            guard time >= clip.videoTimes[range.lowerBound] - half else { continue }
            guard time <= clip.videoTimes[last] + half else { break }
            let frame = clip.frameIndex(at: time)
            let luma = try reader.frame().luma(workWidth, height)
            let pyramid = luma.withUnsafeBufferPointer { Pyramid(luma: $0.baseAddress!, stride: workWidth, width: workWidth, height: height, count: 5) }
            if let previous, frame == previous.frame + 1 {
                result.append(track(previous.image, pyramid, previous.frame, lens, Double(height)))
                step()
            }
            previous = (frame, pyramid)
            if frame >= last { break }
        }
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

/// Mierzy przechył na klatkach kluczowych, bo tylko one dekodują się bez sąsiadów.
enum HorizonReader {
    static func sightings(url: URL, clip: ClipTelemetry, track: AttitudeTrack, sync: SyncResult, stop: Cancellation) throws -> [HorizonSighting] {
        let duration = Double(clip.videoTimes.count) / clip.frameRate
        let times = Array(stride(from: 0.0, to: duration, by: max(0.5, duration / 200)))
        let finder = HorizonFinder(clip)
        let recorded = HorizonTrack(clip: clip, track: track, sync: sync).up(at: 0)
        let (width, height) = (4 * HorizonFinder.width, 4 * HorizonFinder.height)
        let part = max((times.count + 1) / 2, 1)
        let found = try parallel((times.count + part - 1) / part, workers: 2) { n -> [HorizonSighting] in
            let reader = try VideoReader(url, device: Device())
            return try times[n * part..<min((n + 1) * part, times.count)].compactMap { time in
                try stop.check()
                try reader.seek(time)
                guard let actual = try reader.next() else { return nil }
                let frame = clip.frameIndex(at: actual)
                let camera = HorizonTrack.camera(frame, clip, track, sync)
                return finder.find(features(try reader.frame().color(width, height)), expected: camera.inverse.rotate(recorded), frame: frame)
            }
        }
        // Rzadkie klatki kluczowe potrafią trafić do dwóch chwil naraz.
        let unique = Dictionary(found.flatMap { $0 }.map { ($0.frame, $0) }) { first, _ in first }
        return unique.values.sorted { $0.frame < $1.frame }
    }

    /// Średnie z bloków 4×4 oraz faktura, czyli średnia różnica sąsiednich pikseli.
    private static func features(_ bgra: [UInt8]) -> [HorizonFinder.Pixel] {
        let (columns, rows) = (HorizonFinder.width, HorizonFinder.height), width = 4 * columns, height = 4 * rows
        return bgra.withUnsafeBufferPointer { p in
            func luma(_ n: Int) -> Double { 0.299 * Double(p[n + 2]) + 0.587 * Double(p[n + 1]) + 0.114 * Double(p[n]) }
            return (0..<columns * rows).map { cell in
                var color = SIMD3<Double>(), texture = 0.0
                for dy in 0..<4 { for dx in 0..<4 {
                    let x = cell % columns * 4 + dx, y = cell / columns * 4 + dy, n = (y * width + x) * 4
                    color += SIMD3(Double(p[n + 2]), Double(p[n + 1]), Double(p[n]))
                    if x + 1 < width { texture += abs(luma(n + 4) - luma(n)) }
                    if y + 1 < height { texture += abs(luma(n + width * 4) - luma(n)) }
                } }
                color /= 16
                let light = 0.299 * color.x + 0.587 * color.y + 0.114 * color.z
                return HorizonFinder.Pixel(light, color.z - light, color.x - light, 20 * log(1 + texture / 32))
            }
        }
    }
}
