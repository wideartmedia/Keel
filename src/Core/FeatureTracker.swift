// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

public struct Pyramid {
    var widths: [Int] = [], heights: [Int] = []
    var levels: [[Float]] = []

    public init(luma: UnsafePointer<UInt8>, stride: Int, width: Int, height: Int, count: Int) {
        var base = [Float](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { base[y * width + x] = Float(luma[y * stride + x]) } }
        widths = [width]; heights = [height]; levels = [base]
        for _ in 1..<count {
            let (w, h, source) = (widths.last! / 2, heights.last! / 2, levels.last!)
            let sw = widths.last!
            var next = [Float](repeating: 0, count: w * h)
            source.withUnsafeBufferPointer { s in
                for y in 0..<h {
                    for x in 0..<w {
                        let i = 2 * y * sw + 2 * x
                        next[y * w + x] = 0.25 * (s[i] + s[i + 1] + s[i + sw] + s[i + sw + 1])
                    }
                }
            }
            widths.append(w); heights.append(h); levels.append(next)
        }
    }
}

public enum FeatureTracker {
    private static let radius = 7

    public static func corners(_ image: Pyramid, cell: Int) -> [SIMD2<Float>] {
        let level = 1
        let (w, h) = (image.widths[level], image.heights[level])
        let size = cell / 2
        var result: [SIMD2<Float>] = []
        image.levels[level].withUnsafeBufferPointer { p in
            for cy in Swift.stride(from: 12, to: h - size - 12, by: size) {
                for cx in Swift.stride(from: 12, to: w - size - 12, by: size) {
                    var best: Float = 60
                    var spot: SIMD2<Float>?
                    for y in Swift.stride(from: cy, to: cy + size, by: 3) {
                        for x in Swift.stride(from: cx, to: cx + size, by: 3) {
                            var xx: Float = 0, xy: Float = 0, yy: Float = 0
                            for j in -3...3 {
                                for i in -3...3 {
                                    let o = (y + j) * w + x + i
                                    let gx = p[o + 1] - p[o - 1], gy = p[o + w] - p[o - w]
                                    xx += gx * gx; xy += gx * gy; yy += gy * gy
                                }
                            }
                            let score = (xx + yy - ((xx - yy) * (xx - yy) + 4 * xy * xy).squareRoot()) / 98
                            if score > best { best = score; spot = SIMD2(Float(x), Float(y)) }
                        }
                    }
                    if let spot { result.append(spot * 2 + 0.5) }
                }
            }
        }
        return result
    }

    public static func track(_ start: SIMD2<Float>, from a: Pyramid, to b: Pyramid) -> SIMD2<Float>? {
        guard let forward = flow(start, from: a, to: b), let back = flow(forward, from: b, to: a) else { return nil }
        let d = back - start
        return (d * d).sum() < 0.16 ? forward : nil
    }

    private static func flow(_ start: SIMD2<Float>, from a: Pyramid, to b: Pyramid) -> SIMD2<Float>? {
        var shift = SIMD2<Float>(0, 0)
        let side = 2 * radius + 1
        return withUnsafeTemporaryAllocation(of: SIMD3<Float>.self, capacity: side * side) { patch in
            for level in Swift.stride(from: a.levels.count - 1, through: 0, by: -1) {
                let scale = Float(1 << level)
                let p = (start + 0.5) / scale - 0.5
                let (w, h) = (a.widths[level], a.heights[level])
                shift *= level == a.levels.count - 1 ? 1 : 2
                let margin = Float(radius + 2)
                guard p.x > margin, p.y > margin, p.x < Float(w) - margin - 1, p.y < Float(h) - margin - 1 else {
                    if level > 0 { continue }
                    return nil
                }
                let converged: Bool = a.levels[level].withUnsafeBufferPointer { ia in
                    b.levels[level].withUnsafeBufferPointer { ib in
                        func at(_ s: UnsafeBufferPointer<Float>, _ x: Float, _ y: Float) -> Float {
                            let ix = Int(x), iy = Int(y)
                            let fx = x - Float(ix), fy = y - Float(iy)
                            let o = iy * w + ix
                            let top = s[o] + fx * (s[o + 1] - s[o])
                            let bottom = s[o + w] + fx * (s[o + w + 1] - s[o + w])
                            return top + fy * (bottom - top)
                        }
                        var xx: Float = 0, xy: Float = 0, yy: Float = 0
                        for j in 0..<side {
                            for i in 0..<side {
                                let x = p.x + Float(i - radius), y = p.y + Float(j - radius)
                                let gx = 0.5 * (at(ia, x + 1, y) - at(ia, x - 1, y))
                                let gy = 0.5 * (at(ia, x, y + 1) - at(ia, x, y - 1))
                                patch[j * side + i] = SIMD3(at(ia, x, y), gx, gy)
                                xx += gx * gx; xy += gx * gy; yy += gy * gy
                            }
                        }
                        let det = xx * yy - xy * xy
                        guard det > 1 else { return level > 0 }
                        for _ in 0..<10 {
                            let q = p + shift
                            guard q.x > margin, q.y > margin, q.x < Float(w) - margin - 1,
                                  q.y < Float(h) - margin - 1 else { return level > 0 }
                            var ex: Float = 0, ey: Float = 0
                            for j in 0..<side {
                                for i in 0..<side {
                                    let t = patch[j * side + i]
                                    let e = t.x - at(ib, q.x + Float(i - radius), q.y + Float(j - radius))
                                    ex += e * t.y; ey += e * t.z
                                }
                            }
                            let step = SIMD2((yy * ex - xy * ey) / det, (xx * ey - xy * ex) / det)
                            shift += step
                            if (step * step).sum() < 0.0004 { break }
                        }
                        return true
                    }
                }
                guard converged else { return nil }
            }
            let end = start + shift
            return end.x.isFinite && end.y.isFinite ? end : nil
        }
    }
}
