// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AVFoundation
import KeelCore

/// Mierzy przechył na klatkach kluczowych, bo tylko one dekodują się bez sąsiadów.
public enum HorizonReader {
    public static func sightings(url: URL, clip: ClipTelemetry, track: AttitudeTrack, sync: SyncResult) async throws -> [HorizonSighting] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 4 * HorizonFinder.width, height: 4 * HorizonFinder.height)
        let duration = Double(clip.videoTimes.count) / clip.frameRate
        let spacing = max(0.5, duration / 200)
        let times = stride(from: 0.0, to: duration, by: spacing).map { CMTime(seconds: $0, preferredTimescale: 600) }
        let finder = HorizonFinder(clip)
        let recorded = HorizonTrack(clip: clip, track: track, sync: sync).up(at: 0)
        return try await withThrowingTaskGroup(of: HorizonSighting?.self) { group in
            var result: [Int: HorizonSighting] = [:], waiting = 0
            for await item in generator.images(for: times) {
                try Task.checkCancellation()
                guard let image = try? item.image, let time = try? item.actualTime else { continue }
                let frame = clip.frameIndex(at: time.seconds)
                if waiting >= 6, let found = try await group.next() {
                    waiting -= 1
                    if let found { result[found.frame] = found }
                }
                waiting += 1
                group.addTask {
                    guard let pixels = features(image) else { return nil }
                    let camera = HorizonTrack.camera(frame, clip, track, sync)
                    return finder.find(pixels, expected: camera.inverse.rotate(recorded), frame: frame)
                }
            }
            for try await found in group { if let found { result[found.frame] = found } }
            return result.values.sorted { $0.frame < $1.frame }
        }
    }

    /// Średnie z bloków 4×4 oraz faktura, czyli średnia różnica sąsiednich pikseli.
    private static func features(_ image: CGImage) -> [HorizonFinder.Pixel]? {
        let (columns, rows) = (HorizonFinder.width, HorizonFinder.height), width = 4 * columns, height = 4 * rows
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return bytes.withUnsafeBufferPointer { p in
            func luma(_ n: Int) -> Double { 0.299 * Double(p[n]) + 0.587 * Double(p[n + 1]) + 0.114 * Double(p[n + 2]) }
            return (0..<columns * rows).map { cell in
                var color = SIMD3<Double>(), texture = 0.0
                for dy in 0..<4 { for dx in 0..<4 {
                    let x = cell % columns * 4 + dx, y = cell / columns * 4 + dy, n = (y * width + x) * 4
                    color += SIMD3(Double(p[n]), Double(p[n + 1]), Double(p[n + 2]))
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
