// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Dispatch
import Foundation

/// Rzut obrazu wynikowego: mieszanka krzywej obiektywu i rzutu prostoliniowego, stablicowana jako kąt od promienia.
public struct OutputProjection {
    public static let tableSize = 1024
    public let maxRadius: Double
    public let angles: [Double]

    public init(lens: LensModel, correction: Double) {
        let a = min(max(correction, 0), 1)
        let limit = min(lens.maxAngle, 1.5)
        func radius(_ t: Double) -> Double { (1 - a) * lens.radius(t) + a * tan(t) }
        let maximum = radius(limit)
        var table: [Double] = []
        for i in 0..<Self.tableSize {
            let target = maximum * Double(i) / Double(Self.tableSize - 1)
            var low = 0.0, high = limit
            for _ in 0..<40 { let m = (low + high) / 2; if radius(m) < target { low = m } else { high = m } }
            table.append((low + high) / 2)
        }
        maxRadius = maximum
        angles = table
    }

    /// Kąt od osi dla promienia w jednostkach ogniskowej; poza zakresem zwraca kąt skrajny.
    public func angle(at radius: Double) -> Double { angle(radius) ?? angles[angles.count - 1] }

    func angle(_ radius: Double) -> Double? {
        guard radius < maxRadius else { return nil }
        let p = radius / maxRadius * Double(Self.tableSize - 1)
        let i = min(Int(p), Self.tableSize - 2)
        return angles[i] + (p - Double(i)) * (angles[i + 1] - angles[i])
    }
}

/// Komplet danych do przekształcenia jednej klatki.
public struct FrameWarp {
    /// Obroty kamera wirtualna -> kamera rzeczywista dla kolejnych wysokości kadru (rolling shutter).
    public var rows: [Quaternion]
    public var zoom: Double
}

public struct PlanReport {
    public var staticZoom = 1.0
    public var meanCrop = 0.0
    public var maxCrop = 0.0
    public var limitedFrames = 0
}

public struct StabilizationPlan {
    /// Węzły czasu wzdłuż kadru; skrajne wychodzą poza kadr, bo szukany wiersz bywa tuż za krawędzią.
    public static let rowKnots = 25
    public static let rowMargin = 0.05
    /// Zapas po obu stronach planu częściowego, w którym zanika wpływ odcięcia toru.
    private static let margin = 7.0

    public let lens: LensModel
    public let projection: OutputProjection
    public let width: Int
    public let height: Int
    public private(set) var report = PlanReport()
    private let warps: [FrameWarp]
    private let first: Int

    public var frames: Range<Int> { first..<first + warps.count }
    public func warp(_ frame: Int) -> FrameWarp { warps[min(max(frame - first, 0), warps.count - 1)] }

    /// Z `around` powstaje tylko plan otoczenia jednej klatki: liczy się w kilka milisekund i nadąża za suwakiem.
    public init(clip: ClipTelemetry, track: AttitudeTrack, sync: SyncResult, horizon: HorizonTrack? = nil, settings: StabilizationSettings,
                around frame: Int? = nil) {
        (width, height) = (clip.width, clip.height)
        let focal = (settings.profile?.scaled(toWidth: clip.width) ?? clip.focalLength) * settings.focalScale
        let curve = (settings.profile?.distortion ?? clip.distortion).map { $0 * settings.distortionScale }
        let readout = clip.readoutTime * settings.readoutScale
        lens = LensModel(focal: focal, width: clip.width, height: clip.height, k: curve)
        projection = OutputProjection(lens: lens, correction: settings.lensCorrection)
        let total = clip.frames.count
        let reach = frame.map { max($0 - Int(Self.margin * clip.frameRate), 0)..<min($0 + Int(Self.margin * clip.frameRate), total) } ?? 0..<total
        first = reach.lowerBound
        let count = reach.count
        let fit = ZoomSolver(lens: lens, projection: projection, width: clip.width, height: clip.height)
        let identity = [Quaternion](repeating: Quaternion(), count: Self.rowKnots)
        // Bez stabilizacji i korekcji obiektywu wynik jest oryginałem piksel w piksel.
        let untouched = settings.blend == 0 && settings.lensCorrection == 0
        let still = untouched ? 1 : fit.required(identity)
        report.staticZoom = still
        guard settings.blend > 0 else {
            warps = [FrameWarp](repeating: FrameWarp(rows: identity, zoom: still), count: count)
            return
        }

        let unmount = sync.mount.inverse
        let times = clip.frames[reach].map { sync.time($0.captureTime) }
        let path = times.map { (track.attitude(at: $0) * unmount).normalized }
        let blend = settings.blend
        let rows: [[Quaternion]] = parallelMap(count) { i in
            (0..<Self.rowKnots).map { k in
                let row = -Self.rowMargin + (1 + 2 * Self.rowMargin) * Double(k) / Double(Self.rowKnots - 1)
                return (track.attitude(at: times[i] + readout * (row - 0.5)) * unmount).inverse
            }
        }
        func turned(_ i: Int, _ target: Quaternion) -> [Quaternion] {
            rows[i].map { row in
                let full = (row * target).normalized
                return blend < 1 ? .slerp(Quaternion(), full, blend) : full
            }
        }
        let limit = still * (1 + settings.cropLimit)
        let level = horizon ?? HorizonTrack(clip: clip, track: track, sync: sync)
        let up = clip.frames[reach].map { level.up(at: $0.captureTime) }
        var scale = [Double](repeating: 1, count: count)
        func smoothed(_ scale: [Double]) -> [Quaternion] {
            TrajectorySmoother.smooth(path, frameRate: clip.frameRate, settings: settings, up: up, scale: scale)
        }
        func zoom(_ target: [Quaternion]) -> [Double] { parallelMap(count) { i in fit.required(turned(i, target[i])) } }
        var target = smoothed(scale), zooms = zoom(target)
        let limited = zooms.indices.filter { zooms[$0] > limit * 1.0005 }

        // Gdzie brakuje miejsca, skraca się stała czasowa wygładzania. Tor pozostaje gładki, bo zmienia się tylko
        // to, jak szybko kamera wirtualna dogania prawdziwą.
        for _ in 0..<6 {
            let shrink = zooms.map { max(($0 / still - 1) / settings.cropLimit, 1) }
            guard shrink.contains(where: { $0 > 1.002 }) else { break }
            let spread = Self.hold(shrink.map { log($0 * ($0 > 1 ? 1.05 : 1)) }, radius: Int(0.6 * clip.frameRate))
            scale = zip(scale, spread).map { max($0 * exp(-1.2 * $1), 0.02) }
            target = smoothed(scale)
            zooms = zoom(target)
        }
        // Resztę klatek ponad limitem obraca się w stronę prawdziwej kamery tylko o tyle, ile trzeba.
        let over = zooms.indices.filter { zooms[$0] > limit * 1.0005 }
        if !over.isEmpty {
            var pull = [Double](repeating: 0, count: count)
            let found = parallelMap(over.count) { n -> Double in
                let i = over[n]
                var low = 0.0, high = 1.0
                for _ in 0..<9 {
                    let m = (low + high) / 2
                    if fit.required(turned(i, .slerp(target[i], path[i], m))) > limit { low = m } else { high = m }
                }
                return high
            }
            for (n, i) in over.enumerated() { pull[i] = found[n] }
            pull = Self.hold(pull, radius: Int(0.35 * clip.frameRate))
            target = target.indices.map { pull[$0] > 0 ? .slerp(target[$0], path[$0], min(pull[$0], 1)) : target[$0] }
            zooms = zoom(target)
        }
        let smoothZoom = Self.hold(zooms, radius: Int(0.8 * clip.frameRate))
        warps = target.indices.map { i in FrameWarp(rows: turned(i, target[i]), zoom: smoothZoom[i]) }
        report.meanCrop = smoothZoom.reduce(0, +) / Double(max(count, 1)) / still - 1
        report.maxCrop = (smoothZoom.max() ?? still) / still - 1
        report.limitedFrames = limited.count
    }

    /// Obrys fragmentu klatki źródłowej, który trafia do wyniku; współrzędne 0...1.
    public func outline(frame: Int) -> [SIMD2<Double>] {
        ZoomSolver(lens: lens, projection: projection, width: width, height: height).outline(warp(frame))
    }

    /// Maksimum kroczące wygładzone oknem Gaussa tej samej szerokości: wynik nigdy nie spada poniżej wejścia.
    private static func hold(_ values: [Double], radius: Int) -> [Double] {
        guard radius > 0, values.count > 1 else { return values }
        let n = values.count
        let peaks = parallelMap(n) { i in values[max(0, i - radius)...min(n - 1, i + radius)].max()! }
        let kernel = (-radius...radius).map { exp(-0.5 * pow(3 * Double($0) / Double(radius), 2)) }
        let sum = kernel.reduce(0, +)
        return parallelMap(n) { i in
            kernel.indices.reduce(0) { $0 + kernel[$1] * peaks[min(max(i + $1 - radius, 0), n - 1)] } / sum
        }
    }
}

/// Najmniejszy zoom, przy którym cały brzeg obrazu wynikowego trafia w matrycę (bez czarnych ramek).
struct ZoomSolver {
    let lens: LensModel
    let projection: OutputProjection
    let width: Double
    let height: Double
    private let border: [SIMD2<Double>]

    init(lens: LensModel, projection: OutputProjection, width: Int, height: Int) {
        (self.lens, self.projection) = (lens, projection)
        (self.width, self.height) = (Double(width), Double(height))
        let x = Double(width) / 2, y = Double(height) / 2, n = 12
        border = (0..<n).flatMap { i -> [SIMD2<Double>] in
            let s = -1 + 2 * Double(i) / Double(n)
            return [SIMD2(s * x, -y), SIMD2(x, s * y), SIMD2(-s * x, y), SIMD2(-x, -s * y)]
        }
    }

    func required(_ rows: [Quaternion]) -> Double {
        var low = 0.5, high = 4.0
        if covers(rows, low) { return low }
        for _ in 0..<13 {
            let middle = (low + high) / 2
            if covers(rows, middle) { high = middle } else { low = middle }
        }
        return high
    }

    private func covers(_ rows: [Quaternion], _ zoom: Double) -> Bool {
        // Margines na jądro resamplera.
        let margin = 3.0
        for p in border {
            guard let hit = source(p, rows, zoom), hit.x >= margin, hit.y >= margin, hit.x <= width - 1 - margin,
                  hit.y <= height - 1 - margin else { return false }
        }
        return true
    }

    /// Punkt matrycy widoczny w punkcie `p` obrazu wynikowego, liczonym w pikselach od środka.
    private func source(_ p: SIMD2<Double>, _ rows: [Quaternion], _ zoom: Double) -> SIMD2<Double>? {
        let d = p / (lens.focal * zoom)
        let r = (d * d).sum().squareRoot()
        guard let theta = projection.angle(r) else { return nil }
        let ray = Vector3(d.x / r * sin(theta), d.y / r * sin(theta), cos(theta))
        var row = 0.5
        var hit: SIMD2<Double>?
        for _ in 0..<3 {
            hit = lens.project(rotation(rows, row).rotate(ray))
            guard let hit else { return nil }
            row = min(max((hit.y + 0.5) / height, -StabilizationPlan.rowMargin), 1 + StabilizationPlan.rowMargin)
        }
        return hit
    }

    /// Brzeg obrazu wynikowego naniesiony na klatkę źródłową, po kolei wzdłuż obwodu, w ułamkach jej wymiarów.
    func outline(_ warp: FrameWarp) -> [SIMD2<Double>] {
        let perSide = border.count / 4
        return (0..<4).flatMap { side in (0..<perSide).map { border[$0 * 4 + side] } }.compactMap { p in
            source(p, warp.rows, warp.zoom).map { SIMD2(($0.x + 0.5) / width, ($0.y + 0.5) / height) }
        }
    }

    private func rotation(_ rows: [Quaternion], _ row: Double) -> Quaternion {
        let span = 1 + 2 * StabilizationPlan.rowMargin
        let p = (row + StabilizationPlan.rowMargin) / span * Double(rows.count - 1)
        let i = min(max(Int(p), 0), rows.count - 2)
        let s = p - Double(i), a = rows[i], b = rows[i + 1]
        return Quaternion(w: a.w + s * (b.w - a.w), x: a.x + s * (b.x - a.x), y: a.y + s * (b.y - a.y),
                          z: a.z + s * (b.z - a.z)).normalized
    }
}

func parallelMap<T>(_ count: Int, _ body: (Int) -> T) -> [T] {
    guard count > 0 else { return [] }
    var result = [T?](repeating: nil, count: count)
    let chunk = max(1, count / 64)
    withoutActuallyEscaping(body) { body in
        nonisolated(unsafe) let work = body
        result.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: (count + chunk - 1) / chunk) { c in
                for i in c * chunk..<min((c + 1) * chunk, count) { slots[i] = work(i) }
            }
        }
    }
    return result.map { $0! }
}
