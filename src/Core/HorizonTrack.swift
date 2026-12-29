// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

/// Przechył zmierzony na jednej klatce: kierunek w górę w układzie kamery.
public struct HorizonSighting {
    public var frame: Int
    public var up: Vector3
    /// Pewność 0...1: jak wyraźnie obraz dzieli się na niebo i ziemię.
    public var confidence: Double
}

/// Szuka na małej klatce płaszczyzny przez środek kamery, która najlepiej dzieli obraz na dwa jednorodne obszary.
public struct HorizonFinder {
    public static let width = 96
    public static let height = 72
    /// Cechy piksela: jasność, dwie składowe barwy i faktura.
    public typealias Pixel = SIMD4<Double>

    private let rays: [Vector3]
    private static let bins = 90
    private static let reach = 60.0 * .pi / 180

    public init(_ clip: ClipTelemetry) {
        let scale = Double(Self.width) / Double(clip.width)
        let lens = LensModel(focal: clip.focalLength * scale, width: Self.width, height: Self.height, k: clip.distortion)
        rays = (0..<Self.width * Self.height).map { lens.ray(SIMD2(Double($0 % Self.width), Double($0 / Self.width))) }
    }

    /// `expected` to pion według żyroskopu; szukany jest w promieniu 45° od niego.
    public func find(_ pixels: [Pixel], expected: Vector3, frame: Int) -> HorizonSighting? {
        let planar = (expected.x * expected.x + expected.y * expected.y).squareRoot()
        guard pixels.count == rays.count, planar > 0.3 else { return nil }
        let middle = atan2(expected.x, -expected.y)
        let spread = Moments(pixels)
        guard let whole = spread.logDeterminant, spread.covariance[0] > 9 else { return nil }
        func score(_ roll: Double) -> (score: Double, pitch: Double) { best(pixels, roll, whole) }

        var top = (score: 0.0, pitch: 0.0, roll: middle)
        for step in -15...15 {
            let roll = middle + Double(step) * 3 * .pi / 180
            let s = score(roll)
            if s.score > top.score { top = (s.score, s.pitch, roll) }
        }
        let coarse = top.roll
        for step in -5...5 where step != 0 {
            let roll = coarse + Double(step) * 0.6 * .pi / 180
            let s = score(roll)
            if s.score > top.score { top = (s.score, s.pitch, roll) }
        }
        // Ile traci podział obrócony o 10°: w płaskim maksimum przechył jest przypadkowy.
        let side = max(score(top.roll - 10 * .pi / 180).score, score(top.roll + 10 * .pi / 180).score)
        let confidence = min(max((top.score - side) / 0.35, 0), 1) * min(max((top.score - 0.5) / 1.0, 0), 1)
        guard confidence > 0.03 else { return nil }
        let up = Vector3(sin(top.roll) * cos(top.pitch), -cos(top.roll) * cos(top.pitch), sin(top.pitch))
        return HorizonSighting(frame: frame, up: up, confidence: confidence)
    }

    /// Dla ustalonego przechyłu płaszczyzny o różnym pochyleniu to progi jednego kąta, więc wystarcza jeden histogram.
    private func best(_ pixels: [Pixel], _ roll: Double, _ whole: Double) -> (score: Double, pitch: Double) {
        let x = sin(roll), y = -cos(roll)
        var slots = [Moments](repeating: Moments(), count: Self.bins)
        for (ray, pixel) in zip(rays, pixels) {
            let angle = atan2(ray.x * x + ray.y * y, ray.z)
            slots[min(max(Int((angle / Self.reach + 1) / 2 * Double(Self.bins)), 0), Self.bins - 1)].add(pixel)
        }
        var above = slots.reduce(into: Moments()) { $0.add($1) }, below = Moments()
        let total = above.count
        var top = (score: 0.0, pitch: 0.0)
        for (n, slot) in slots.enumerated() {
            below.add(slot)
            above.subtract(slot)
            let share = above.count / total
            guard share > 0.08, share < 0.92, above.mean[0] > below.mean[0],
                  let sky = above.logDeterminant, let ground = below.logDeterminant else { continue }
            let score = whole - share * sky - (1 - share) * ground
            if score > top.score { top = (score, -((Double(n + 1) / Double(Self.bins)) * 2 - 1) * Self.reach) }
        }
        return top
    }

    private struct Moments {
        var count = 0.0
        var sum = Pixel()
        /// Górny trójkąt sumy iloczynów cech.
        var products = [Double](repeating: 0, count: 10)

        init() {}
        init(_ pixels: [Pixel]) { for p in pixels { add(p) } }

        mutating func add(_ p: Pixel) {
            count += 1
            sum += p
            var n = 0
            for i in 0..<4 { for j in i..<4 { products[n] += p[i] * p[j]; n += 1 } }
        }
        mutating func add(_ m: Moments) {
            count += m.count
            sum += m.sum
            for n in products.indices { products[n] += m.products[n] }
        }
        mutating func subtract(_ m: Moments) {
            count -= m.count
            sum -= m.sum
            for n in products.indices { products[n] -= m.products[n] }
        }

        var mean: Pixel { sum / max(count, 1) }
        var covariance: [Double] {
            var n = 0, result = products
            for i in 0..<4 { for j in i..<4 { result[n] = products[n] / max(count, 1) - mean[i] * mean[j]; n += 1 } }
            return result
        }
        /// Rozkład Choleskiego macierzy kowariancji; dodatek na przekątnej to szum kompresji.
        var logDeterminant: Double? {
            guard count > 20 else { return nil }
            let c = covariance
            func at(_ i: Int, _ j: Int) -> Double { c[i * 4 - i * (i + 1) / 2 + j] + (i == j ? 4 : 0) }
            var l = [[Double]](repeating: [0, 0, 0, 0], count: 4), result = 0.0
            for i in 0..<4 {
                for j in 0...i {
                    let rest = at(j, i) - (0..<j).reduce(0) { $0 + l[i][$1] * l[j][$1] }
                    if i == j {
                        guard rest > 0 else { return nil }
                        l[i][i] = rest.squareRoot()
                        result += log(rest)
                    } else { l[i][j] = rest / l[j][j] }
                }
            }
            return result
        }
    }
}

/// Pion świata w układzie żyroskopu w kolejnych chwilach. Kamera wyznacza go akcelerometrem, który w locie czuje
/// głównie ciąg silników, dlatego zapisany pion potrafi odejść od prawdziwego o kilkanaście stopni.
public struct HorizonTrack {
    static let spacing = 1.0
    private var start = 0.0
    private var knots: [SIMD2<Double>] = []
    /// Zwrot osi z świata: 1 albo -1, zależnie od oprogramowania kamery.
    private var sign: Double

    /// Bez pomiarów obowiązuje pion zapisany przez kamerę.
    public init(clip: ClipTelemetry, track: AttitudeTrack, sync: SyncResult, sightings: [HorizonSighting] = []) {
        let step = max(clip.frames.count / 500, 1)
        sign = Self.sign(stride(from: 0, to: clip.frames.count, by: step).map { Self.camera($0, clip, track, sync) })
        guard sightings.count >= 6, let first = clip.frames.first, let last = clip.frames.last else { return }
        start = first.captureTime
        let count = Int((last.captureTime - start) / Self.spacing) + 2
        knots = Self.solve(sightings, count: count, sign: sign,
                           times: sightings.map { (clip.frames[$0.frame].captureTime - start) / Self.spacing },
                           attitudes: sightings.map { Self.camera($0.frame, clip, track, sync) })
    }

    public static func camera(_ frame: Int, _ clip: ClipTelemetry, _ track: AttitudeTrack, _ sync: SyncResult) -> Quaternion {
        (track.attitude(at: sync.time(clip.frames[frame].captureTime)) * sync.mount.inverse).normalized
    }

    /// Przez większość lotu dron nie leci na plecach.
    static func sign(_ path: [Quaternion]) -> Double {
        path.reduce(0) { $0 - $1.inverse.rotate(Vector3(0, 0, 1)).y } >= 0 ? 1 : -1
    }

    public func up(at time: Double) -> Vector3 {
        guard knots.count > 1 else { return Vector3(0, 0, sign) }
        let place = min(max((time - start) / Self.spacing, 0), Double(knots.count - 1) - 1e-9)
        let n = Int(place), t = place - Double(n)
        func knot(_ i: Int) -> SIMD2<Double> { knots[min(max(i, 0), knots.count - 1)] }
        // Krzywa B-sklejana: bez załamań prędkości na węzłach, które byłyby widoczne jako szarpnięcia.
        let a = knot(n - 1) * pow(1 - t, 3) + knot(n) * (3 * t * t * t - 6 * t * t + 4)
        let b = knot(n + 1) * (3 * t * (1 + t - t * t) + 1) + knot(n + 2) * (t * t * t)
        return Self.tilted((a + b) / 6, sign)
    }

    private static func tilted(_ t: SIMD2<Double>, _ sign: Double) -> Vector3 {
        Quaternion(rotationVector: Vector3(t.x, t.y, 0)).rotate(Vector3(0, 0, sign))
    }

    /// Najmniejsze kwadraty z odpornymi wagami: węzły co sekundę, wolna zmiana w czasie, pomiary z klatek.
    /// Przechył z obrazu jest dokładny, pochylenie tylko przybliżone, bo linia drzew leży ponad horyzontem.
    private static func solve(_ sightings: [HorizonSighting], count: Int, sign: Double, times: [Double],
                              attitudes: [Quaternion]) -> [SIMD2<Double>] {
        let degree = Double.pi / 180
        var knots = [SIMD2<Double>](repeating: .zero, count: count)
        func angles(_ v: Vector3) -> SIMD2<Double> { SIMD2(atan2(v.x, -v.y), asin(min(max(v.z, -1), 1))) }
        for pass in 0..<15 {
            // Blokowo-trójdiagonalny układ 2×2 rozwiązywany jak pasmowy.
            let size = 2 * count
            var band = [[Double]](repeating: [Double](repeating: 0, count: 4), count: size), rhs = [Double](repeating: 0, count: size)
            func addRow(_ entries: [(Int, Double)], _ residual: Double, _ weight: Double) {
                for (i, a) in entries {
                    rhs[i] += weight * a * residual
                    for (j, b) in entries where j >= i { band[i][j - i] += weight * a * b }
                }
            }
            for n in 0..<count { for axis in 0..<2 { addRow([(2 * n + axis, 1)], -knots[n][axis], 1 / pow(20 * degree, 2)) } }
            for n in 1..<count { for axis in 0..<2 {
                addRow([(2 * n - 2 + axis, -1), (2 * n + axis, 1)], knots[n - 1][axis] - knots[n][axis], 1 / pow(1.2 * degree, 2))
            } }
            for (m, s) in sightings.enumerated() {
                let n = min(Int(times[m]), count - 2), part = times[m] - Double(n)
                let tilt = knots[n] * (1 - part) + knots[n + 1] * part
                let inverse = attitudes[m].inverse
                let now = angles(inverse.rotate(tilted(tilt, sign))), seen = angles(s.up)
                let slopes = [SIMD2(1e-4, 0), SIMD2(0, 1e-4)].map { (angles(inverse.rotate(tilted(tilt + $0, sign))) - now) / 1e-4 }
                // Linia koron pobliskich drzew albo dachów leży wysoko nad horyzontem i udaje przechył.
                let elevation = (seen[1] - now[1] + 4 * degree) / (18 * degree)
                let far = pass < 4 ? 1 : 1 / (1 + pow(elevation, 4))
                for kind in 0..<2 {
                    var error = seen[kind] - now[kind] + (kind == 1 ? 4 * degree : 0)
                    if kind == 0 { error = atan2(sin(error), cos(error)) }
                    let sigma = (kind == 0 ? 3.0 : 12.0) * degree / max(s.confidence, 0.05).squareRoot()
                    let weight = far / (sigma * sigma) / (1 + pow(error / (2 * sigma), 2))
                    addRow([(2 * n, slopes[0][kind] * (1 - part)), (2 * n + 1, slopes[1][kind] * (1 - part)),
                            (2 * n + 2, slopes[0][kind] * part), (2 * n + 3, slopes[1][kind] * part)], error, weight)
                }
            }
            for i in 0..<size {
                for j in 1..<4 where i + j < size {
                    let factor = band[i][j] / band[i][0]
                    for k in j..<4 { band[i + j][k - j] -= factor * band[i][k] }
                    rhs[i + j] -= factor * rhs[i]
                }
            }
            for i in stride(from: size - 1, through: 0, by: -1) {
                for j in 1..<4 where i + j < size { rhs[i] -= band[i][j] * rhs[i + j] }
                rhs[i] /= band[i][0]
            }
            var change = 0.0
            for n in 0..<count {
                let step = SIMD2(rhs[2 * n], rhs[2 * n + 1])
                knots[n] += step
                change = max(change, (step * step).sum())
            }
            if pass > 3, change < 1e-8 { break }
        }
        return knots
    }
}
