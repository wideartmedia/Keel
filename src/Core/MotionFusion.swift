// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

public struct FusionReport {
    public var framesFromImage = 0
    public var windowsRepaired = 0
    public var windowsKept = 0
    /// Suma modułów usuniętych fałszywych obrotów [rad].
    public var removedRotation = 0.0
    public init() {}
}

public enum MotionFusion {
    /// Klatki, dla których trzeba zmierzyć ruch z obrazu.
    public static func framesNeedingImage(clip: ClipTelemetry, track: AttitudeTrack, faults: SensorFaults,
                                          sync: SyncResult) -> [Range<Int>] {
        var marked = [Bool](repeating: false, count: max(clip.frames.count - 1, 0))
        for i in marked.indices {
            let from = track.index(at: sync.time(clip.frames[i].captureTime))
            let to = track.index(at: sync.time(clip.frames[i + 1].captureTime))
            marked[i] = (0..<3).contains { axis in faults.windows[axis].contains { $0.lowerBound < to && $0.upperBound > from } }
        }
        var ranges: [Range<Int>] = []
        for i in marked.indices where marked[i] {
            if let last = ranges.last, i - last.upperBound < 8 { ranges[ranges.count - 1] = last.lowerBound..<i + 1 }
            else { ranges.append(i..<i + 1) }
        }
        return ranges
    }

    /// Zdrowy sensor nie ma serii impulsów: tam gwałtowny odczyt to prawdziwe uderzenie i rozstrzyga je sam obraz.
    private static func clean(_ rates: [Vector3], _ faults: SensorFaults, _ profile: RepairProfile) -> (rates: [Vector3], unexplained: SensorFaults) {
        faults.isFaulty ? SensorRepair.subtractPulses(rates, faults, threshold: profile.pulseThreshold) : (rates, faults)
    }

    /// Gęste serie impulsów, w których prędkość kamery trzeba odczytać z obrazu.
    public static func unexplained(_ track: AttitudeTrack, _ faults: SensorFaults, _ profile: RepairProfile) -> SensorFaults {
        clean(track.rates(), faults, profile).unexplained
    }

    public static func fuse(clip: ClipTelemetry, track: AttitudeTrack, faults: SensorFaults, profile: RepairProfile,
                            sync: SyncResult, matches: [FrameMatches]) -> (track: AttitudeTrack, report: FusionReport) {
        var report = FusionReport()
        let raw = track.rates()
        let (cleaned, unexplained) = clean(raw, faults, profile)
        let bridged = SensorRepair.bridgeFaults(cleaned, unexplained)
        var fused = bridged
        let axes = [Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, 1)].map(sync.mount.rotate)
        let frameTime = 1 / clip.frameRate
        let degree = Double.pi / 180

        for pass in 0..<2 {
            let current = AttitudeTrack.integrate(fused, from: track.attitudes[0], start: track.start)
            let motion = MotionEstimator.rotations(matches, clip: clip, track: current, sync: sync) { m in
                let from = track.index(at: sync.time(clip.frames[m.frame].captureTime))
                let to = track.index(at: sync.time(clip.frames[m.frame + 1].captureTime))
                let sigmas = (0..<3).map { axis -> Double in
                    guard let window = faults.windows[axis].first(where: { $0.lowerBound < to && $0.upperBound > from })
                    else { return 0.02 * degree }
                    if !unexplained.contains(window.lowerBound, axis: axis) { return 0.06 * degree }
                    // Im dłuższy odcinek bez sensora, tym mniej wart jest most między brzegami.
                    return (0.08 + 5 * Double(window.count) * AttitudeTrack.step) * degree
                }
                return RotationPrior(rotation: Quaternion(rotationVector: MotionEstimator.predicted(
                    m.frame, clip: clip, track: current, sync: sync)), axes: axes, sigmas: sigmas)
            }
            // Obraz mierzy obrót kierunków, czyli odwrotność obrotu kamery.
            var seen: [Int: (value: Vector3, sigma: Double)] = [:]
            for (m, s) in zip(matches, motion) {
                guard let s, s.isReliable else { continue }
                let blur = max(s.residual - 0.045, 0)
                let quality = (0.03 + 0.4 * blur) * degree * max(1, (80 / Double(s.inliers)).squareRoot())
                seen[m.frame] = (-1 * sync.mount.inverse.rotate(s.rotation), quality)
            }
            if pass == 1 { report.framesFromImage = seen.count }
            for axis in 0..<3 {
                for window in faults.windows[axis] {
                    let known = !unexplained.contains(window.lowerBound, axis: axis)
                    let correction = solveWindow(window, axis, seen, base: bridged, reach: known ? 4 : 200, faults, clip, track, sync, frameTime)
                    guard pass == 1 else {
                        for (n, c) in zip(window, correction) { fused[n][axis] = bridged[n][axis] + c }
                        continue
                    }
                    if !known, agrees(window, axis, seen, raw, clip, track, sync) {
                        report.windowsKept += 1
                        for n in window { fused[n][axis] = raw[n][axis] }
                        continue
                    }
                    report.windowsRepaired += 1
                    var removed = 0.0
                    for (n, c) in zip(window, correction) {
                        fused[n][axis] = bridged[n][axis] + c
                        removed += (raw[n][axis] - fused[n][axis]) * AttitudeTrack.step
                    }
                    report.removedRotation += abs(removed)
                }
            }
        }
        let smooth = SensorRepair.lowPass(fused, cutoff: profile.cutoff)
        return (SensorRepair.removeLeveling(smooth, recorded: track, time: profile.levelingTime), report)
    }

    /// Dla usterkowego sensora: szybkie odchyłki obrazu od żyroskopu w całym klipie trafiają do toru.
    /// Wolne składowe zostają z żyroskopu, bo obraz myli powolny obrót z przelotem nad terenem.
    public static func polish(clip: ClipTelemetry, track: AttitudeTrack, faults: SensorFaults, sync: SyncResult,
                              matches: [FrameMatches]) -> AttitudeTrack {
        let motion = MotionEstimator.rotations(matches, clip: clip, track: track, sync: sync)
        let count = clip.frames.count - 1
        var errors = [Vector3](repeating: Vector3(), count: count), trust = errors
        for (m, s) in zip(matches, motion) where m.frame < count {
            guard let s, s.isReliable else { continue }
            errors[m.frame] = -1 * sync.mount.inverse.rotate(s.rotation - MotionEstimator.predicted(m.frame, clip: clip, track: track, sync: sync))
            // Reszta do 0,045 piksela to szum śledzenia; większa oznacza rozmycie albo scenę zbyt bliską.
            // W szybkim zwrocie rozmyte są wszystkie punkty naraz, czego reszta nie pokazuje, stąd składnik prędkości.
            let speed = length(s.rotation) * clip.frameRate * 180 / .pi
            let image = (0.03 + 4 * max(s.residual - 0.045, 0) + 0.003 * speed) * max(1, (100 / Double(s.inliers)).squareRoot())
            let range = span(m.frame, clip, track, sync)
            for axis in 0..<3 {
                let sensor = faults.windows[axis].contains { $0.overlaps(range) } ? 1.0 : 0.15
                trust[m.frame][axis] = sensor * sensor / (sensor * sensor + image * image)
            }
        }
        let reach = 0.12 * clip.frameRate, radius = Int(3 * reach)
        let kernel = (0...radius).map { exp(-0.5 * pow(Double($0) / reach, 2)) }
        let fast = parallelMap(count) { i -> Vector3 in
            var sum = Vector3(), weight = Vector3(repeating: 1e-9)
            for j in max(i - radius, 0)...min(i + radius, count - 1) {
                let w = trust[j] * kernel[abs(j - i)]
                sum += errors[j] * w
                weight += w
            }
            return (errors[i] - sum / weight) * trust[i]
        }
        // Poprawka prędkości jest ciągła, a jej całka w każdej klatce równa się zmierzonej odchyłce.
        var rates = track.rates()
        for i in 0..<count {
            let range = span(i, clip, track, sync)
            let time = Double(range.count) * AttitudeTrack.step
            let left = (fast[max(i - 1, 0)] + fast[i]) / (2 * time), right = (fast[i] + fast[min(i + 1, count - 1)]) / (2 * time)
            let bump = 6 * (fast[i] / time - (left + right) / 2)
            for n in range where n < rates.count {
                let s = (Double(n - range.lowerBound) + 0.5) / Double(range.count)
                rates[n] += left * (1 - s) + right * s + bump * (s * (1 - s))
            }
        }
        return .integrate(rates, from: track.attitudes[0], start: track.start)
    }

    private static func span(_ frame: Int, _ clip: ClipTelemetry, _ track: AttitudeTrack, _ sync: SyncResult) -> Range<Int> {
        let from = track.index(at: sync.time(clip.frames[frame].captureTime))
        return from..<max(track.index(at: sync.time(clip.frames[frame + 1].captureTime)), from + 1)
    }

    private static func frames(_ window: Range<Int>, _ seen: [Int: (value: Vector3, sigma: Double)], _ clip: ClipTelemetry,
                               _ track: AttitudeTrack, _ sync: SyncResult) -> [Int] {
        let time = track.start + Double(window.lowerBound) * AttitudeTrack.step - sync.offset
        let first = max(0, Int((time - clip.frames[0].captureTime) * clip.frameRate) - 2)
        let last = min(clip.frames.count - 2, first + Int(Double(window.count) * AttitudeTrack.step * clip.frameRate) + 6)
        guard first <= last else { return [] }
        return (first...last).filter { seen[$0] != nil && span($0, clip, track, sync).overlaps(window) }
    }

    /// Prawdziwy wstrząs też daje strome zbocza. Jeśli obraz potwierdza sensor, odczyt zostaje bez zmian.
    private static func agrees(_ window: Range<Int>, _ axis: Int, _ seen: [Int: (value: Vector3, sigma: Double)],
                               _ raw: [Vector3], _ clip: ClipTelemetry, _ track: AttitudeTrack, _ sync: SyncResult) -> Bool {
        let errors = frames(window, seen, clip, track, sync).map { frame -> Double in
            let sensor = span(frame, clip, track, sync).reduce(0) { $0 + raw[min($1, raw.count - 1)][axis] } * AttitudeTrack.step
            return abs(sensor - seen[frame]!.value[axis]) / seen[frame]!.sigma
        }
        return !errors.isEmpty && (errors.max() ?? 0) < 2
    }

    /// Poprawka prędkości w oknie: łamana na węzłach co klatkę, zerowa na brzegach, dopasowana do obrotów z obrazu.
    private static func solveWindow(_ window: Range<Int>, _ axis: Int, _ seen: [Int: (value: Vector3, sigma: Double)],
                                    base: [Vector3], reach: Double, _ faults: SensorFaults, _ clip: ClipTelemetry, _ track: AttitudeTrack,
                                    _ sync: SyncResult, _ frameTime: Double) -> [Double] {
        let step = AttitudeTrack.step
        let count = max(1, Int((Double(window.count) * step / frameTime).rounded()))
        let spacing = Double(window.count) / Double(count + 1)
        func hats(_ n: Int) -> (Int, Double) {
            let p = (Double(n - window.lowerBound) + 0.5) / spacing
            return (Int(p) - 1, p - Double(Int(p)))
        }
        let measured = frames(window, seen, clip, track, sync)
        guard !measured.isEmpty else { return [Double](repeating: 0, count: window.count) }
        var band = [[Double]](repeating: [0, 0, 0, 0], count: count)
        var rhs = [Double](repeating: 0, count: count)
        func add(_ entries: [(Int, Double)], _ target: Double, _ weight: Double) {
            for (i, a) in entries {
                rhs[i] += weight * a * target
                for (j, b) in entries where j >= i && j - i < 4 { band[i][j - i] += weight * a * b }
            }
        }
        for frame in measured {
            let part = span(frame, clip, track, sync)
            var row: [Int: Double] = [:]
            var known = 0.0
            for n in part where n < base.count {
                known += base[n][axis] * step
                guard window.contains(n) else { continue }
                let (i, s) = hats(n)
                if i >= 0, i < count { row[i, default: 0] += (1 - s) * step }
                if i + 1 >= 0, i + 1 < count { row[i + 1, default: 0] += s * step }
            }
            let (value, sigma) = seen[frame]!
            let entries = row.filter { $0.value > 0 }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            add(entries, value[axis] - known, 1 / (sigma * sigma))
        }
        // Gładkość: druga różnica prędkości między klatkami ma być taka jak w zdrowym otoczeniu okna; człon ku wartości wyjściowej,
        // słaby dla mostu, mocny dla sygnału po odjęciu impulsów.
        let usual = min(max(2.5 * restlessness(window, axis, base, faults, frameTime), 2), 60)
        let bend = 1 / pow(usual * Double.pi / 180, 2), hold = 1 / pow(reach * Double.pi / 180, 2)
        for i in 0..<count {
            add([(i, 1)], 0, hold)
            add([(i - 1, 1), (i, -2), (i + 1, 1)].filter { $0.0 >= 0 && $0.0 < count }, 0, bend)
        }
        let c = solveBanded(band, rhs)
        return window.map { n in
            let (i, s) = hats(n)
            return (i >= 0 && i < count ? c[i] * (1 - s) : 0) + (i + 1 >= 0 && i + 1 < count ? c[i + 1] * s : 0)
        }
    }

    /// Typowa druga różnica prędkości między klatkami [°/s] w zdrowych próbkach do 0,6 s od okna.
    private static func restlessness(_ window: Range<Int>, _ axis: Int, _ rates: [Vector3], _ faults: SensorFaults,
                                     _ frameTime: Double) -> Double {
        let size = max(Int((frameTime / AttitudeTrack.step).rounded()), 1)
        var bends: [Double] = []
        for side in [window.lowerBound - 600..<window.lowerBound, window.upperBound..<window.upperBound + 600] {
            let part = side.clamped(to: rates.indices)
            let means = stride(from: part.lowerBound, through: part.upperBound - size, by: size).map { start -> Double? in
                let cell = start..<start + size
                guard !cell.contains(where: { faults.contains($0, axis: axis) }) else { return nil }
                return cell.reduce(0) { $0 + rates[$1][axis] } / Double(size)
            }
            for i in means.indices.dropFirst().dropLast() {
                guard let a = means[i - 1], let b = means[i], let c = means[i + 1] else { continue }
                bends.append(abs(a - 2 * b + c) * 180 / .pi)
            }
        }
        return bends.count > 5 ? percentile(bends, 0.68) : 5
    }

    /// Symetryczny układ pasmowy (Cholesky); `band[i][k]` to element (i, i+k).
    static func solveBanded(_ band: [[Double]], _ rhs: [Double]) -> [Double] {
        let n = rhs.count, width = band.first?.count ?? 1
        var l = band, x = rhs
        for i in 0..<n {
            for k in 0..<width where i + k < n {
                var sum = l[i][k]
                for m in 1..<width where i - m >= 0 && k + m < width { sum -= l[i - m][m] * l[i - m][k + m] }
                l[i][k] = k == 0 ? max(sum, 1e-18).squareRoot() : sum / l[i][0]
            }
        }
        for i in 0..<n {
            for m in 1..<width where i - m >= 0 { x[i] -= l[i - m][m] * x[i - m] }
            x[i] /= l[i][0]
        }
        for i in stride(from: n - 1, through: 0, by: -1) {
            for m in 1..<width where i + m < n { x[i] -= l[i][m] * x[i + m] }
            x[i] /= l[i][0]
        }
        return x
    }
}
