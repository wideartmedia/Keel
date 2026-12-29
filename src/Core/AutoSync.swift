// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Dispatch
import Foundation

public struct SyncResult {
    public struct Point {
        public var time: Double
        public var offset: Double
        public var sigma: Double
    }

    /// Przesunięcie zegara IMU względem środka klatki: czas IMU = znacznik klatki + offset + dryf·(t − reference).
    public var offset = 0.0
    public var drift = 0.0
    public var reference = 0.0
    public var sigma = Double.infinity
    /// Obrót z osi sensora na osie kamery.
    public var mount = SyncResult.nominalMount
    public var points: [Point] = []
    public var isReliable = false

    /// Montaż żyroskopu w module O4 Pro: x sensora = oś optyczna, y = w prawo, z = w dół kadru.
    public static let nominalMount = Quaternion(w: 0.5, x: -0.5, y: -0.5, z: -0.5)

    public init() {}

    public func time(_ timestamp: Double) -> Double { timestamp + offset + drift * (timestamp - reference) }
}

public enum MotionEstimator {
    /// Obroty między środkami klatek. Kierunki są najpierw sprowadzane do chwili środkowego wiersza,
    /// bo przy rolling shutterze każdy wiersz widzi inną orientację.
    public static func rotations(_ matches: [FrameMatches], clip: ClipTelemetry, track: AttitudeTrack, sync: SyncResult,
                                 prior: ((FrameMatches) -> RotationPrior?)? = nil) -> [FrameMotion?] {
        let rays = parallelMap(matches.count) { n -> (from: [Vector3], to: [Vector3])? in
            let m = matches[n]
            guard m.frame + 1 < clip.frames.count else { return nil }
            func unroll(_ rays: [Vector3], _ rows: [Double], _ frame: Int) -> [Vector3] {
                let middle = sync.time(clip.frames[frame].captureTime)
                let base = sync.mount * track.attitude(at: middle).inverse
                return rays.indices.map { i in
                    let q = track.attitude(at: middle + clip.readoutTime * (rows[i] - 0.5))
                    return (base * q * sync.mount.inverse).rotate(rays[i])
                }
            }
            return (unroll(m.from, m.fromRow, m.frame), unroll(m.to, m.toRow, m.frame + 1))
        }
        let priors = matches.map { m in prior?(m) }
        let free = parallelMap(matches.count) { n in
            rays[n].flatMap { RotationSolver.solve($0.from, $0.to, pixel: matches[n].pixel, prior: priors[n]) }
        }
        let headings = steadyHeadings(free, matches, reach: 0.25 * clip.frameRate)
        return parallelMap(matches.count) { n in
            guard let first = free[n], let heading = headings[n], let r = rays[n] else { return free[n] }
            return RotationSolver.solve(r.from, r.to, pixel: matches[n].pixel, prior: priors[n],
                                        start: Quaternion(rotationVector: first.rotation), translation: heading) ?? first
        }
    }

    /// Mały obrót i przesunięcie dają podobny obraz, więc kierunek lotu z jednej pary klatek szumi i psuje obrót.
    /// Dron ma bezwładność: kierunek uśredniony w ułamku sekundy, ważony paralaksą, usuwa tę niejednoznaczność.
    private static func steadyHeadings(_ motion: [FrameMotion?], _ matches: [FrameMatches], reach: Double) -> [Vector3?] {
        var poses: [Quaternion] = [], pose = Quaternion()
        for m in motion {
            if let m { pose = (pose * Quaternion(rotationVector: m.rotation).inverse).normalized }
            poses.append(pose)
        }
        let world = motion.indices.map { n in motion[n].map { poses[n].rotate($0.translation) * min($0.parallax, 20) } }
        let radius = Int(2.5 * reach)
        return parallelMap(motion.count) { n -> Vector3? in
            guard motion[n] != nil else { return nil }
            var sum = Vector3()
            for j in max(n - radius, 0)...min(n + radius, motion.count - 1) {
                // Tylko klatki z tego samego ciągłego odcinka mają wspólny układ odniesienia.
                guard let w = world[j], matches[j].frame - matches[n].frame == j - n else { continue }
                sum += w * exp(-0.5 * pow(Double(j - n) / reach, 2))
            }
            let size = length(sum)
            return size > 1e-9 ? poses[n].inverse.rotate(sum / size) : nil
        }
    }

    /// Obrót kamery między klatkami według żyroskopu, w układzie kamery.
    public static func predicted(_ frame: Int, clip: ClipTelemetry, track: AttitudeTrack, sync: SyncResult,
                                 shift: Double = 0) -> Vector3 {
        let a = track.attitude(at: sync.time(clip.frames[frame].captureTime) + shift)
        let b = track.attitude(at: sync.time(clip.frames[frame + 1].captureTime) + shift)
        return sync.mount.rotate((b.inverse * a).rotationVector)
    }
}

public enum AutoSync {
    /// Okna klatek, z których najlepiej widać przesunięcie: duże przyspieszenia kątowe, bez usterek sensora.
    public static func chooseWindows(clip: ClipTelemetry, track: AttitudeTrack, faults: SensorFaults,
                                     sections: Int = 12, length seconds: Double = 0.8) -> [Range<Int>] {
        let count = clip.frames.count
        let size = max(12, Int(seconds * clip.frameRate))
        guard count > size + 8 else { return count > 14 ? [2..<count - 4] : [] }
        let parts = min(sections, max(1, count / (2 * size)))
        let gain = (0..<count - 1).map { i -> Double in
            let t = clip.frames[i].captureTime, h = 1 / clip.frameRate
            let a = (track.attitude(at: t).inverse * track.attitude(at: t + h)).rotationVector
            let b = (track.attitude(at: t + h).inverse * track.attitude(at: t + 2 * h)).rotationVector
            let index = track.index(at: t)
            if (0..<3).contains(where: { faults.contains(index, axis: $0) }) { return -1 }
            // Bardzo szybki obrót rozmywa obraz, więc ponad 250°/s klatka traci wartość.
            let rate = length(a) / h * 180 / .pi
            return min(length(b - a), 0.02) * (rate > 250 ? 0.1 : 1)
        }
        return (0..<parts).compactMap { part in
            let from = max(2, count * part / parts), to = min(count - 4, count * (part + 1) / parts) - size
            guard from <= to else { return nil }
            func score(_ start: Int) -> Double { gain[start..<start + size].reduce(0) { $0 + ($1 < 0 ? -0.05 : $1) } }
            let best = stride(from: from, through: to, by: max(size / 6, 1)).max { score($0) < score($1) } ?? from
            return score(best) > 0 ? best..<best + size : nil
        }
    }

    public static func solve(clip: ClipTelemetry, track: AttitudeTrack, windows: [[FrameMatches]]) -> SyncResult {
        var sync = SyncResult()
        let middle = clip.frames[clip.frames.count / 2].captureTime
        sync.reference = middle
        let all = windows.flatMap { $0 }
        guard !all.isEmpty else { return sync }

        // Etap zgrubny: szukanie w ±120 ms wspólnie dla wszystkich okien.
        var motion = MotionEstimator.rotations(all, clip: clip, track: track, sync: sync)
        func mismatch(_ shift: Double) -> Double {
            var sum = 0.0, count = 0.0
            for (m, seen) in zip(all, motion) {
                guard let seen, seen.isReliable else { continue }
                let d = length(seen.rotation - MotionEstimator.predicted(m.frame, clip: clip, track: track, sync: sync, shift: shift))
                sum += log(1 + pow(d / 0.0015, 2)); count += 1
            }
            return count > 10 ? sum / count : .infinity
        }
        let grid = stride(from: -0.12, through: 0.12, by: 0.002).map { ($0, mismatch($0)) }
        guard let coarse = grid.min(by: { $0.1 < $1.1 }), coarse.1.isFinite else { return sync }
        sync.offset = coarse.0

        // Etap dokładny: offset każdego okna osobno, montaż wspólny, prosta przez wszystkie okna.
        for _ in 0..<3 {
            motion = MotionEstimator.rotations(all, clip: clip, track: track, sync: sync)
            sync.mount = refineMount(all, motion, clip, track, sync)
            sync.points = []
            var cursor = 0
            for window in windows {
                let seen = Array(motion[cursor..<cursor + window.count])
                cursor += window.count
                guard let point = refineOffset(window, seen, clip, track, sync) else { continue }
                sync.points.append(point)
            }
            fitLine(&sync)
        }
        let contrast = percentile(grid.map(\.1), 0.5) - mismatch(0)
        sync.isReliable = sync.points.count >= min(2, windows.count) && sync.sigma < 0.0015 && contrast > 0.3
        return sync
    }

    private static func refineMount(_ matches: [FrameMatches], _ motion: [FrameMotion?], _ clip: ClipTelemetry,
                                    _ track: AttitudeTrack, _ sync: SyncResult) -> Quaternion {
        var sensor: [Vector3] = [], seen: [Vector3] = []
        for (m, s) in zip(matches, motion) {
            guard let s, s.isReliable else { continue }
            sensor.append(MotionEstimator.predicted(m.frame, clip: clip, track: track, sync: sync))
            seen.append(s.rotation)
        }
        guard sensor.count > 30 else { return sync.mount }
        var correction = Quaternion()
        for _ in 0..<5 {
            let weights = zip(sensor, seen).map { 1 / (1 + pow(length($1 - correction.rotate($0)) / 0.0006, 2)) }
            correction = alignVectors(sensor, seen, weights: weights)
        }
        let result = (correction * sync.mount).normalized
        // Tolerancja montażu to pojedyncze stopnie; większa poprawka oznacza błędny pomiar.
        return length((result * SyncResult.nominalMount.inverse).rotationVector) < 0.07 ? result : sync.mount
    }

    private static func refineOffset(_ matches: [FrameMatches], _ motion: [FrameMotion?], _ clip: ClipTelemetry,
                                     _ track: AttitudeTrack, _ sync: SyncResult) -> SyncResult.Point? {
        let h = 0.001
        var shift = 0.0, sigma = Double.infinity
        // Błąd obrazu od paralaksy zmienia się wolno, a przesunięcie czasu widać w szybkich zmianach obrotu,
        // dlatego porównywane są odchylenia od średniej z siedmiu sąsiednich klatek.
        func detrend(_ v: [Vector3?]) -> [Vector3?] {
            v.indices.map { i in
                let near = (max(0, i - 3)...min(v.count - 1, i + 3)).compactMap { v[$0] }
                guard let own = v[i], near.count >= 5 else { return nil }
                return own - near.reduce(Vector3(0, 0, 0), +) / Double(near.count)
            }
        }
        for _ in 0..<15 {
            var errors: [Vector3?] = [], slopes: [Vector3?] = []
            for (m, seen) in zip(matches, motion) {
                func at(_ s: Double) -> Vector3 { MotionEstimator.predicted(m.frame, clip: clip, track: track, sync: sync, shift: s) }
                let valid = seen?.isReliable ?? false
                errors.append(valid ? seen!.rotation - at(shift) : nil)
                slopes.append(valid ? (at(shift + h) - at(shift - h)) / (2 * h) : nil)
            }
            var dd = 0.0, de = 0.0, ww = 0.0, ee = 0.0
            for (e, d) in zip(detrend(errors), detrend(slopes)) {
                guard let e, let d else { continue }
                let w = 1 / (1 + dot(e, e) / (0.0004 * 0.0004))
                dd += w * dot(d, d); de += w * dot(d, e); ww += 3 * w; ee += w * dot(e, e)
            }
            guard dd > 0, ww > 20 else { return nil }
            let step = min(max(de / dd, -0.003), 0.003)
            shift += step
            sigma = (ee / ww / dd).squareRoot()
            if abs(step) < 1e-6 { break }
        }
        let time = clip.frames[matches[matches.count / 2].frame].captureTime
        guard abs(shift) < 0.03, sigma < 0.002 else { return nil }
        return SyncResult.Point(time: time, offset: sync.time(time) - time + shift, sigma: sigma)
    }

    /// Prosta offset(t) z odpornymi wagami. Dryf zostaje tylko wtedy, gdy wyraźnie przekracza własny błąd.
    private static func fitLine(_ sync: inout SyncResult) {
        let points = sync.points
        guard !points.isEmpty else { return }
        let center = percentile(points.map(\.offset), 0.5)
        let scatter = max(1.48 * percentile(points.map { abs($0.offset - center) }, 0.5), 0.0001)
        var offset = center, drift = 0.0, error = scatter
        for _ in 0..<10 {
            let w = points.map { p -> Double in
                let r = (p.offset - offset - drift * (p.time - sync.reference)) / (2 * scatter)
                return 1 / (p.sigma * p.sigma + scatter * scatter) / (1 + r * r)
            }
            let sw = w.reduce(0, +)
            let mt = zip(w, points).reduce(0) { $0 + $1.0 * ($1.1.time - sync.reference) } / sw
            let mo = zip(w, points).reduce(0) { $0 + $1.0 * $1.1.offset } / sw
            let tt = zip(w, points).reduce(0) { $0 + $1.0 * pow($1.1.time - sync.reference - mt, 2) }
            let to = zip(w, points).reduce(0) { $0 + $1.0 * ($1.1.time - sync.reference - mt) * ($1.1.offset - mo) }
            let slope = tt > 0 ? to / tt : 0
            let significant = points.count >= 5 && abs(slope) > 3 / tt.squareRoot() && abs(slope) < 2e-4
            drift = significant ? slope : 0
            offset = mo - drift * mt
            error = 1 / sw.squareRoot()
        }
        (sync.offset, sync.drift, sync.sigma) = (offset, drift, error)
    }
}
