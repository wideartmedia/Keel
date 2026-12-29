// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

/// Punkty śledzone między klatką `frame` a następną: kierunki w kamerze i położenie wiersza 0...1.
public struct FrameMatches {
    public var frame: Int
    public var from: [Vector3]
    public var to: [Vector3]
    public var fromRow: [Double]
    public var toRow: [Double]
    /// Rozmiar piksela obrazu roboczego w radianach.
    public var pixel: Double

    public init(frame: Int, from: [Vector3], to: [Vector3], fromRow: [Double], toRow: [Double], pixel: Double) {
        (self.frame, self.from, self.to, self.fromRow, self.toRow, self.pixel) = (frame, from, to, fromRow, toRow, pixel)
    }
}

public struct FrameMotion {
    /// Obrót: kierunek w klatce i+1 = R · kierunek w klatce i (kamera: x w prawo, y w dół, z w przód).
    public var rotation: Vector3
    /// Kierunek ruchu postępowego sceny względem kamery i mediana paralaksy w pikselach, czyli jego wiarygodność.
    public var translation: Vector3
    public var parallax: Double
    public var inliers: Int
    public var residual: Double
    public var isReliable: Bool { inliers >= 30 && residual < 0.8 }

    public init(rotation: Vector3, translation: Vector3, parallax: Double, inliers: Int, residual: Double) {
        (self.rotation, self.translation, self.parallax) = (rotation, translation, parallax)
        (self.inliers, self.residual) = (inliers, residual)
    }
}

/// Wiedza z żyroskopu: przewidywany obrót i jego macierz informacji (odwrotność kowariancji, 1/rad²).
public struct RotationPrior {
    public var rotation: Quaternion
    public var information: [[Double]]

    public init(rotation: Quaternion, axes: [Vector3], sigmas: [Double]) {
        self.rotation = rotation
        information = [[Double]](repeating: [0, 0, 0], count: 3)
        for (axis, sigma) in zip(axes, sigmas) where sigma.isFinite {
            for r in 0..<3 { for c in 0..<3 { information[r][c] += axis[r] * axis[c] / (sigma * sigma) } }
        }
    }
}

public enum RotationSolver {
    /// Podany kierunek `translation` jest stały; zostaje sam obrót, zaczynający od `start`.
    public static func solve(_ a: [Vector3], _ b: [Vector3], pixel: Double, prior: RotationPrior? = nil,
                             start: Quaternion? = nil, translation: Vector3? = nil) -> FrameMotion? {
        guard a.count >= 12 else { return nil }
        var starts: [Quaternion] = []
        if let start { starts.append(start) } else if let consensus = consensus(a, b, pixel) { starts.append(consensus) }
        if let prior { starts.append(prior.rotation) }
        let solutions = starts.map { refine(a, b, pixel, $0, prior, translation) }
        guard let best = solutions.min(by: { $0.cost < $1.cost }) else { return nil }
        // Punkty przed kamerą przesuwają się zgodnie z t, co ustala jego zwrot.
        let shifts = a.indices.map { k -> Double in
            let r = best.q.rotate(a[k]), along = best.t - r * dot(best.t, r)
            return dot(b[k] - r, along) / max(length(along), 0.05) / pixel
        }
        let shift = percentile(shifts, 0.5)
        let errors = a.indices.map { abs(sampson(a[$0], b[$0], best.q, best.t)) / pixel }
        return FrameMotion(rotation: best.q.rotationVector, translation: shift < 0 ? -1 * best.t : best.t, parallax: abs(shift), inliers: errors.filter { $0 < 1 }.count,
                           residual: percentile(errors, 0.5))
    }

    /// Zgrubny obrót z losowych par punktów.
    private static func consensus(_ a: [Vector3], _ b: [Vector3], _ pixel: Double) -> Quaternion? {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random(_ n: Int) -> Int {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int(seed % UInt64(n))
        }
        let threshold = 2.5 * pixel
        var best = Quaternion()
        var bestScore = 6.0
        var found = false
        for _ in 0..<100 {
            let i = random(a.count), j = random(a.count)
            guard i != j, length(cross(a[i], a[j])) > 0.15, length(cross(b[i], b[j])) > 0.1 else { continue }
            let q = twoPoint(a[i], a[j], b[i], b[j])
            var score = 0.0
            for k in a.indices {
                let d = b[k] - q.rotate(a[k])
                score += max(0, 1 - dot(d, d) / (threshold * threshold))
            }
            if score > bestScore { (best, bestScore, found) = (q, score, true) }
        }
        return found ? best : nil
    }

    /// Obrót i kierunek translacji z więzu epipolarnego: ruch postępowy drona nie zanieczyszcza obrotu.
    private static func refine(_ a: [Vector3], _ b: [Vector3], _ pixel: Double, _ start: Quaternion,
                               _ prior: RotationPrior?, _ fixed: Vector3?) -> (q: Quaternion, t: Vector3, cost: Double) {
        var q = start
        var t = fixed ?? initialTranslation(a, b, q)
        func priorError(_ q: Quaternion) -> Vector3 {
            prior.map { (q * $0.rotation.inverse).rotationVector } ?? Vector3(0, 0, 0)
        }
        func cost(_ q: Quaternion, _ t: Vector3) -> Double {
            var sum = 0.0
            for k in a.indices {
                let e = sampson(a[k], b[k], q, t) / pixel
                sum += log(1 + 4 * e * e)
            }
            if let prior {
                let e = priorError(q)
                for r in 0..<3 { for c in 0..<3 { sum += e[r] * prior.information[r][c] * e[c] } }
            }
            return sum
        }
        var lambda = 1e-3
        var current = cost(q, t)
        for _ in 0..<20 {
            let helper = abs(t.x) < 0.8 ? Vector3(1, 0, 0) : Vector3(0, 1, 0)
            var u = cross(t, helper); u /= length(u)
            let v = cross(t, u)
            var h = [Double](repeating: 0, count: 25)
            var g = [Double](repeating: 0, count: 5)
            for k in a.indices {
                let r = q.rotate(a[k])
                let normal = cross(t, r)
                let scale = 2 / (max(length(normal), 0.02) * pixel)
                let e = dot(b[k], normal) * scale
                let w = 1 / (1 + e * e)
                // d/dω b·(t×(ω×r)) = r×(b×t)
                let jr = cross(r, cross(b[k], t)) * scale
                let rb = cross(r, b[k])
                let row = (jr.x, jr.y, jr.z, dot(u, rb) * scale, dot(v, rb) * scale)
                withUnsafeBytes(of: row) { raw in
                    let row = raw.bindMemory(to: Double.self)
                    for i in 0..<5 {
                        g[i] -= w * row[i] * e
                        for j in 0..<5 { h[i * 5 + j] += w * row[i] * row[j] }
                    }
                }
            }
            if let prior {
                let e = priorError(q)
                for r in 0..<3 {
                    for c in 0..<3 {
                        h[r * 5 + c] += prior.information[r][c]
                        g[r] -= prior.information[r][c] * e[c]
                    }
                }
            }
            if fixed != nil {
                for i in 3..<5 { for j in 0..<5 { (h[i * 5 + j], h[j * 5 + i]) = (0, 0) }; g[i] = 0; h[i * 6] = 1 }
            }
            for i in 0..<5 { h[i * 6] = h[i * 6] * (1 + lambda) + 1e-6 }
            guard let step = solveLinear((0..<5).map { Array(h[$0 * 5..<$0 * 5 + 5]) }, g) else { break }
            let nextQ = (Quaternion(rotationVector: Vector3(step[0], step[1], step[2])) * q).normalized
            var nextT = t + u * step[3] + v * step[4]
            nextT /= length(nextT)
            let next = cost(nextQ, nextT)
            if next < current {
                let gain = current - next
                (q, t, current) = (nextQ, nextT, next)
                lambda = max(lambda / 5, 1e-7)
                if gain < 1e-5 * current { break }
            } else {
                lambda *= 8
                if lambda > 1e3 { break }
            }
        }
        return (q, t, current)
    }

    private static func sampson(_ a: Vector3, _ b: Vector3, _ q: Quaternion, _ t: Vector3) -> Double {
        let normal = cross(t, q.rotate(a))
        return dot(b, normal) / max(length(normal), 0.02)
    }

    private static func twoPoint(_ a1: Vector3, _ a2: Vector3, _ b1: Vector3, _ b2: Vector3) -> Quaternion {
        func frame(_ p: Vector3, _ q: Vector3) -> [Vector3] {
            let x = p / length(p)
            var z = cross(p, q); z /= length(z)
            return [x, cross(z, x), z]
        }
        let f = frame(a1, a2), g = frame(b1, b2)
        func m(_ r: Int, _ c: Int) -> Double { g[0][r] * f[0][c] + g[1][r] * f[1][c] + g[2][r] * f[2][c] }
        let trace = m(0, 0) + m(1, 1) + m(2, 2)
        guard trace > -0.9 else { return Quaternion() }
        let w = (1 + trace).squareRoot() / 2
        return Quaternion(w: w, x: (m(2, 1) - m(1, 2)) / (4 * w), y: (m(0, 2) - m(2, 0)) / (4 * w),
                          z: (m(1, 0) - m(0, 1)) / (4 * w)).normalized
    }

    /// Kierunek najbardziej prostopadły do normalnych płaszczyzn epipolarnych (iteracja odwrotna).
    private static func initialTranslation(_ a: [Vector3], _ b: [Vector3], _ q: Quaternion) -> Vector3 {
        var m = [[Double]](repeating: [0, 0, 0], count: 3)
        for k in a.indices {
            let n = cross(q.rotate(a[k]), b[k])
            for r in 0..<3 { for c in 0..<3 { m[r][c] += n[r] * n[c] } }
        }
        let trace = m[0][0] + m[1][1] + m[2][2]
        for i in 0..<3 { m[i][i] += 1e-6 * trace + 1e-15 }
        var t = Vector3(0.1, 0.1, 1)
        for _ in 0..<20 {
            guard let next = solveLinear(m, [t.x, t.y, t.z]) else { break }
            t = Vector3(next[0], next[1], next[2])
            t /= length(t)
        }
        return t
    }
}
