// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

/// Profil naprawy zależny od rewizji żyroskopu.
public struct RepairProfile {
    /// Próg impulsu: RMS drugiej różnicy prędkości w oknie 21 ms [°/s]. Zdrowy sensor nie przekracza ok. 1,5.
    public var pulseThreshold: Double
    /// Górne pasmo zostawiane w torze orientacji [Hz].
    public var cutoff: Double
    /// Stała czasowa, z jaką kamera sama sprowadza błędny przechył do pionu [s]; zmierzona w locie na horyzoncie.
    public var levelingTime: Double

    public static func forRevision(_ revision: SensorRevision) -> RepairProfile {
        switch revision {
        case .old: return RepairProfile(pulseThreshold: 8, cutoff: 150, levelingTime: 20)
        case .new: return RepairProfile(pulseThreshold: 4, cutoff: 90, levelingTime: 20)
        case .unknown: return RepairProfile(pulseThreshold: 5, cutoff: 120, levelingTime: 20)
        }
    }
}

public struct SensorFaults {
    /// Przedziały indeksów siatki 1 ms, w których dana oś sensora jest niewiarygodna.
    public var windows: [[Range<Int>]] = [[], [], []]
    public var pulsesPerMinute = 0.0
    public var worstAxis = 0

    public init() {}
    public var isFaulty: Bool { pulsesPerMinute > 3 }
    public func contains(_ index: Int, axis: Int) -> Bool {
        var low = 0, high = windows[axis].count
        while low < high {
            let middle = (low + high) / 2
            if windows[axis][middle].upperBound <= index { low = middle + 1 } else { high = middle }
        }
        return low < windows[axis].count && windows[axis][low].contains(index)
    }
}

public enum SensorRepair {
    /// Impulsy trwają 8-15 ms i mają strome zbocza, których ruch drona nie daje: widać je w drugiej różnicy prędkości.
    public static func findFaults(_ track: AttitudeTrack, profile: RepairProfile) -> SensorFaults {
        let rates = track.rates()
        var faults = SensorFaults()
        guard rates.count > 200 else { return faults }
        let minutes = Double(rates.count) * AttitudeTrack.step / 60
        for axis in 0..<3 {
            let windows = steepWindows(rates, axis: axis, threshold: profile.pulseThreshold)
            faults.windows[axis] = windows
            let frequency = Double(windows.count) / minutes
            if frequency > faults.pulsesPerMinute { (faults.pulsesPerMinute, faults.worstAxis) = (frequency, axis) }
        }
        return faults
    }

    /// Filtr dolnoprzepustowy bez przesunięcia fazy: dwa przejścia (przód i tył) sekcji Butterwortha 2. rzędu.
    public static func lowPass(_ rates: [Vector3], cutoff: Double) -> [Vector3] {
        guard rates.count > 10, cutoff < 450 else { return rates }
        let c = 1 / tan(.pi * cutoff * AttitudeTrack.step)
        let norm = 1 / (1 + 2.0.squareRoot() * c + c * c)
        let b0 = norm, a1 = 2 * norm * (1 - c * c), a2 = norm * (1 - 2.0.squareRoot() * c + c * c)
        var signal = rates
        for _ in 0..<2 {
            var x1 = signal[0], x2 = signal[0], y1 = signal[0], y2 = signal[0]
            for n in signal.indices {
                let x = signal[n]
                let forward = (x + 2 * x1 + x2) * b0
                let y = forward - y1 * a1 - y2 * a2
                (x2, x1, y2, y1) = (x1, x, y1, y)
                signal[n] = y
            }
            signal.reverse()
        }
        return signal
    }

    private static func steepWindows(_ rates: [Vector3], axis: Int, threshold: Double) -> [Range<Int>] {
        var sums = [0.0]
        sums.reserveCapacity(rates.count + 1)
        for n in rates.indices {
            let bend = n > 0 && n < rates.count - 1
                ? (rates[n + 1][axis] - 2 * rates[n][axis] + rates[n - 1][axis]) * 180 / .pi : 0
            sums.append(sums[n] + bend * bend)
        }
        var windows: [Range<Int>] = []
        for n in 10..<rates.count - 11 {
            guard ((sums[n + 11] - sums[n - 10]) / 21).squareRoot() > threshold else { continue }
            let window = max(n - 8, 0)..<min(n + 9, rates.count)
            if let last = windows.last, window.lowerBound <= last.upperBound + 30 {
                windows[windows.count - 1] = last.lowerBound..<max(last.upperBound, window.upperBound)
            } else {
                windows.append(window)
            }
        }
        return windows
    }

    /// Fałszywy odczyt trwa ułamek milisekundy, a filtr 150 Hz w kamerze rozciąga go w impuls o stałym kształcie.
    /// Ruch drona mieści się poniżej ok. 60 Hz, więc amplitudę impulsu wyznacza górna część pasma i można go odjąć
    /// bez utraty prawdziwej prędkości pod spodem. Zwraca też okna, których suma impulsów nie tłumaczy.
    public static func subtractPulses(_ rates: [Vector3], _ faults: SensorFaults, threshold: Double) -> (rates: [Vector3], unexplained: SensorFaults) {
        var result = rates, left = faults
        for axis in 0..<3 {
            // W długiej, gęstej serii średnia impulsów zlewa się z ruchem; taką serię rozstrzyga obraz.
            var short = faults.windows[axis].filter { $0.count <= 130 }
            func fits(_ sign: Double?) -> [[(time: Double, height: Double)]?] {
                parallelMap(short.count) { fitPulses(rates, axis: axis, window: short[$0], sign: sign) }
            }
            // Sensor myli się zawsze w jedną stronę; stronę wskazują okna z pojedynczymi impulsami.
            let first = fits(nil)
            let votes = first.compactMap { $0 }.filter { $0.count <= 3 }.map { $0.reduce(0) { $0 + $1.height } }
            let side = votes.reduce(0, +) >= 0 ? 1.0 : -1.0
            guard votes.contains(where: { $0 != 0 }) else { continue }
            left.windows[axis].removeAll { $0.count <= 130 }
            // Słabszy impuls odejmuje się tylko przy pewnym dopasowaniu; bez niego odczyt zostaje, jaki był.
            let weak = steepWindows(rates, axis: axis, threshold: 0.6 * threshold).filter { w in
                w.count <= 130 && !faults.windows[axis].contains { $0.overlaps(w) }
            }
            let known = short.count
            short += weak
            for (k, fit) in fits(side).enumerated() {
                guard let fit else { if k < known { left.windows[axis].append(short[k]) }; continue }
                for pulse in fit {
                    let center = Int(pulse.time.rounded())
                    for n in max(center - pulseReach, 0)...min(center + pulseReach, rates.count - 1) {
                        result[n][axis] -= pulse.height * pulseShape(Double(n) - pulse.time)
                    }
                }
            }
            left.windows[axis].sort { $0.lowerBound < $1.lowerBound }
        }
        return (result, left)
    }

    private static let pulseReach = 24

    /// Odpowiedź impulsowa filtra: czas w próbkach 1 ms, wysokość 1.
    private static func pulseShape(_ t: Double) -> Double {
        guard abs(t) < Double(pulseReach) else { return 0 }
        let x = 2 * 0.150 * t * Double.pi
        return (abs(x) < 1e-6 ? 1 : sin(x) / x) * pow(cos(Double.pi * t / Double(2 * pulseReach)), 2)
    }

    private static func fitPulses(_ rates: [Vector3], axis: Int, window: Range<Int>,
                                  sign forced: Double?) -> [(time: Double, height: Double)]? {
        let range = (window.lowerBound - 30..<window.upperBound + 30).clamped(to: rates.indices)
        let y = range.map { rates[$0][axis] }, size = y.count
        // Ruch drona: sklejane funkcje sześcienne z węzłem co 9 ms, czyli pasmo do ok. 55 Hz.
        let knot = 9.0, motion = Int((Double(range.count) / knot).rounded(.up)) + 3
        func spline(_ i: Int, _ n: Int) -> Double {
            let t = abs(Double(n) / knot - Double(i - 1))
            return t < 1 ? 2.0 / 3 - t * t + t * t * t / 2 : t < 2 ? pow(2 - t, 3) / 6 : 0
        }
        func dot(_ a: [Double], _ b: [Double]) -> Double { var s = 0.0; for i in a.indices { s += a[i] * b[i] }; return s }
        // Dopisane wiersze to kara za zmianę prędkości między węzłami: bez niej ciąg impulsów i ruch znosiłyby się nawzajem.
        let stiffness = 0.15, penalties = [Double](repeating: 0, count: motion)
        // Baza ruchu jest ortogonalizowana raz, więc dopasowanie impulsów sprowadza się do małego układu równań.
        var base: [[Double]] = []
        func withoutMotion(_ v: [Double]) -> [Double] {
            var r = v
            for q in base { let c = dot(q, r); for n in r.indices { r[n] -= c * q[n] } }
            return r
        }
        for i in 0..<motion {
            let v = withoutMotion(withoutMotion(y.indices.map { spline(i, $0) } + penalties.indices.map { k in
                stiffness * (k == i ? -2 : abs(k - i) == 1 ? 1 : 0) * (k > 0 && k < motion - 1 ? 1 : 0)
            })), norm = dot(v, v).squareRoot()
            if norm > 1e-3 { base.append(v.map { $0 / norm }) }
        }
        let signal = withoutMotion(y + penalties)
        func column(_ time: Double) -> [Double] { y.indices.map { pulseShape(Double($0 + range.lowerBound) - time) } + penalties }
        func solve(_ columns: [[Double]]) -> (weights: [Double], residual: [Double])? {
            var h = columns.map { a in columns.map { dot(a, $0) } }
            for i in columns.indices { h[i][i] += 1e-6 }
            guard let c = solveLinear(h, columns.map { dot($0, signal) }) else { return nil }
            var r = signal
            for (k, a) in columns.enumerated() { for n in r.indices { r[n] -= c[k] * a[n] } }
            return (c, r)
        }
        let degree = Double.pi / 180
        func rms(_ r: [Double]) -> Double {
            let inside = window.map { r[$0 - range.lowerBound] }
            return (dot(inside, inside) / Double(inside.count)).squareRoot() / degree
        }
        var times: [Double] = [], heights: [Double] = [], residual = signal
        while times.count < window.count / 5 + 2 {
            let sign = forced ?? heights.reduce(0, +)
            var best = (score: 0.0, time: 0.0)
            for n in window where !times.contains(where: { abs($0 - Double(n)) < 2.5 }) {
                var score = 0.0
                for m in max(n - pulseReach, range.lowerBound)..<min(n + pulseReach, range.upperBound) {
                    score += residual[m - range.lowerBound] * pulseShape(Double(m - n))
                }
                if abs(score) > abs(best.score), sign * score >= 0 { best = (score, Double(n)) }
            }
            guard best.score != 0 else { break }
            let previous = (times, heights, residual)
            times.append(best.time)
            // Położenie poprawia pochodna kształtu: h(t - d) = h(t) - d h'(t).
            for _ in 0..<3 {
                let shapes = times.map { withoutMotion(column($0)) }
                let slopes = times.map { t in withoutMotion(zip(column(t - 0.05), column(t + 0.05)).map { ($0 - $1) / 0.1 }) }
                guard let fit = solve(shapes + slopes) else { return nil }
                for k in times.indices where abs(fit.weights[k]) > degree {
                    times[k] -= min(max(fit.weights[k + times.count] / fit.weights[k], -0.7), 0.7)
                }
            }
            guard let fit = solve(times.map { withoutMotion(column($0)) }) else { return nil }
            (heights, residual) = (fit.weights, fit.residual)
            // Impuls niższy niż ok. 5 °/s ginie w szumie sensora.
            if dot(previous.2, previous.2) - dot(residual, residual) < 50 * degree * degree {
                (times, heights, residual) = previous
                break
            }
        }
        // Mieszane znaki albo duża reszta to coś innego niż seria impulsów.
        let signs = Set(heights.filter { abs($0) > 5 * degree }.map { $0 > 0 })
        guard signs.count == 1, rms(residual) < 2.5 else { return nil }
        // Prędkość pod impulsami ma leżeć między brzegami okna, z zapasem na prawdziwe drgania drona.
        var clean = y
        for (time, height) in zip(times, heights) { for (n, h) in column(time).prefix(size).enumerated() { clean[n] -= height * h } }
        let first = window.lowerBound - range.lowerBound, last = first + window.count
        let before = Array(clean[max(first - 15, 0)..<max(first, 1)]), after = Array(clean[min(last, clean.count - 1)..<min(last + 15, clean.count)])
        let left = percentile(before, 0.5), right = percentile(after, 0.5)
        for n in first..<last {
            let line = left + (right - left) * (Double(n - first) + 0.5) / Double(window.count)
            guard abs(clean[n] - line) < 20 * degree else { return nil }
        }
        return zip(times, heights).map { ($0, $1) }
    }

    /// Wstępne zastąpienie impulsów prostą między zdrowymi brzegami. Właściwy ruch wnosi potem obraz.
    public static func bridgeFaults(_ rates: [Vector3], _ faults: SensorFaults) -> [Vector3] {
        var result = rates
        for axis in 0..<3 {
            for window in faults.windows[axis] {
                func edge(_ range: Range<Int>) -> Double? {
                    let valid = range.clamped(to: rates.indices).filter { !faults.contains($0, axis: axis) }
                    return valid.isEmpty ? nil : percentile(valid.map { rates[$0][axis] }, 0.5)
                }
                let before = edge(window.lowerBound - 15..<window.lowerBound)
                let after = edge(window.upperBound..<window.upperBound + 15)
                let left = before ?? after ?? 0, right = after ?? before ?? 0
                for n in window {
                    let s = (Double(n - window.lowerBound) + 0.5) / Double(window.count)
                    result[n][axis] = left + (right - left) * s
                }
            }
        }
        return result
    }

    /// Po serii impulsów orientacja z pliku ma zły przechył, a kamera przez kilkanaście sekund ściąga go z powrotem
    /// według akcelerometru. To powolny obrót, którego nie było: jest tu odtwarzany z różnicy pionów i odejmowany.
    /// Gdy obie orientacje są zgodne (zdrowy sensor), poprawka wynosi zero.
    public static func removeLeveling(_ rates: [Vector3], recorded: AttitudeTrack, time: Double) -> AttitudeTrack {
        var current = recorded.attitudes[0]
        var values = [current]
        values.reserveCapacity(rates.count + 1)
        let up = Vector3(0, 0, 1)
        for n in rates.indices {
            let seen = recorded.attitudes[n].inverse.rotate(up), real = current.inverse.rotate(up)
            let axis = cross(real, seen)
            let sine = length(axis)
            var rate = rates[n]
            if time > 0, sine > 1e-4 { rate -= axis * (atan2(sine, dot(real, seen)) / sine / time) }
            current = (current * Quaternion(rotationVector: rate * AttitudeTrack.step)).normalized
            values.append(current)
        }
        return AttitudeTrack(start: recorded.start, attitudes: values)
    }
}
