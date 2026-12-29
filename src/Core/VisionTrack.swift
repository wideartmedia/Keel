// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

/// Orientacja kamery odtworzona z samego obrazu, gdy klip nie ma żyroskopu albo użytkownik go wyłączył.
public enum VisionTrack {
    /// `matches` musi obejmować kolejne klatki całego klipu.
    public static func build(clip: ClipTelemetry, matches: [FrameMatches]) -> AttitudeTrack {
        let sync = SyncResult()
        var track = still(clip)
        // Drugi przebieg zna już ruch w obrębie klatki, więc usuwa wpływ rolling shutter na pomiar.
        for _ in 0..<(clip.readoutTime > 0 ? 2 : 1) {
            let motion = MotionEstimator.rotations(matches, clip: clip, track: track, sync: sync)
            var turns = [Vector3?](repeating: nil, count: clip.frames.count - 1)
            for (m, s) in zip(matches, motion) where m.frame < turns.count {
                if let s, s.isReliable { turns[m.frame] = -1 * sync.mount.inverse.rotate(s.rotation) }
            }
            track = join(filled(turns), clip)
        }
        return track
    }

    private static func still(_ clip: ClipTelemetry) -> AttitudeTrack {
        // Kamera prosto, oś z świata w dół obrazu.
        let level = Quaternion()
        let span = clip.frames[clip.frames.count - 1].captureTime - clip.frames[0].captureTime
        return AttitudeTrack(start: clip.frames[0].captureTime, attitudes: Array(repeating: level, count: max(Int(span / AttitudeTrack.step) + 2, 2)))
    }

    /// Klatki bez wiarygodnego pomiaru dostają obrót pośredni między sąsiadami.
    private static func filled(_ turns: [Vector3?]) -> [Vector3] {
        let known = turns.indices.filter { turns[$0] != nil }
        guard let first = known.first, let last = known.last else { return turns.map { _ in Vector3() } }
        var result = turns.map { $0 ?? Vector3() }
        for (a, b) in zip(known, known.dropFirst()) where b - a > 1 {
            for i in a + 1..<b { result[i] = result[a] + (result[b] - result[a]) * (Double(i - a) / Double(b - a)) }
        }
        for i in 0..<first { result[i] = result[first] }
        for i in last..<result.count { result[i] = result[last] }
        return result
    }

    /// Krzywa Hermite'a między klatkami: zgodna orientacja i ciągła prędkość.
    private static func join(_ turns: [Vector3], _ clip: ClipTelemetry) -> AttitudeTrack {
        var values: [Quaternion] = [Quaternion()]
        for turn in turns { values.append((values[values.count - 1] * Quaternion(rotationVector: turn)).normalized) }
        let start = clip.frames[0].captureTime
        var dense: [Quaternion] = []
        var i = 0
        let end = clip.frames[clip.frames.count - 1].captureTime
        for n in 0..<Int((end - start) / AttitudeTrack.step) + 1 {
            let time = start + Double(n) * AttitudeTrack.step
            while i < turns.count - 1, clip.frames[i + 1].captureTime <= time { i += 1 }
            let from = clip.frames[i].captureTime, gap = max(clip.frames[i + 1].captureTime - from, 1e-6)
            let s = min(max((time - from) / gap, 0), 1), s2 = s * s, s3 = s2 * s
            let before = (turns[max(i - 1, 0)] + turns[i]) / 2, after = (turns[i] + turns[min(i + 1, turns.count - 1)]) / 2
            let phi = before * (s3 - 2 * s2 + s) + turns[i] * (3 * s2 - 2 * s3) + after * (s3 - s2)
            dense.append((values[i] * Quaternion(rotationVector: phi)).normalized)
        }
        return AttitudeTrack(start: start, attitudes: dense)
    }
}

/// Dopasowanie ogniskowej, gdy plik nie zawiera profilu obiektywu.
public enum LensFit {
    /// Mnożnik ogniskowej, przy którym punkty obrazu najlepiej pasują do obrotu sztywnej kamery.
    public static func focalScale(_ matches: [FrameMatches], profile: CameraProfile) -> Double {
        let lens = LensModel(focal: profile.focal, width: profile.width, height: profile.height, k: profile.distortion)
        let moving = matches.filter { m in
            m.from.count > 60 && percentile(zip(m.from, m.to).map { length($0 - $1) }, 0.5) > 0.01
        }.sorted { $0.from.count > $1.from.count }.prefix(48)
        guard moving.count >= 12 else { return 1 }
        func cost(_ scale: Double) -> Double {
            let other = LensModel(focal: profile.focal * scale, width: profile.width, height: profile.height, k: profile.distortion)
            let edge = cos(lens.maxAngle - 0.02), otherEdge = cos(other.maxAngle - 0.02)
            let residuals = moving.compactMap { m -> Double? in
                var from: [Vector3] = [], to: [Vector3] = []
                for (a, b) in zip(m.from, m.to) where a.z > edge && b.z > edge {
                    guard let p = lens.project(a), let q = lens.project(b) else { continue }
                    let (a, b) = (other.ray(p), other.ray(q))
                    // Poza zakresem modelu kierunki zlewają się na jego brzegu i udają brak ruchu.
                    if a.z > otherEdge, b.z > otherEdge { from.append(a); to.append(b) }
                }
                guard from.count * 10 > m.from.count * 7 else { return nil }
                return RotationSolver.solve(from, to, pixel: m.pixel / scale).map { $0.residual * Double(from.count) / Double(max($0.inliers, 1)) }
            }
            return residuals.count > moving.count / 2 ? percentile(residuals, 0.5) : .infinity
        }
        func best(_ scales: [Double]) -> (scale: Double, cost: Double) {
            let costs = parallelMap(scales.count) { cost(scales[$0]) }
            let i = costs.indices.min { costs[$0] < costs[$1] } ?? 0
            return (scales[i], costs[i])
        }
        let coarse = best((-6...6).map { pow(1.08, Double($0)) })
        let fine = best((-3...3).map { coarse.scale * pow(1.02, Double($0)) })
        // Bez wyraźnej poprawy zostaje kąt widzenia ze specyfikacji.
        return fine.cost < 0.9 * cost(1) ? fine.scale : 1
    }
}
