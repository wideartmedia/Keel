// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

/// Orientacja sensora na równomiernej siatce 1 ms, bez powtórzeń i luk.
public struct AttitudeTrack {
    public static let step = 0.001

    public private(set) var start = 0.0
    public private(set) var attitudes: [Quaternion] = []
    public private(set) var statistics = Statistics()

    public struct Statistics {
        public var rawSamples = 0
        public var duplicates = 0
        public var filledGaps = 0
        public var longestGap = 0.0
        public var sampleRate = 0.0
    }

    public var end: Double { start + Double(max(attitudes.count - 1, 0)) * Self.step }

    public init(start: Double, attitudes: [Quaternion]) {
        self.start = start
        self.attitudes = attitudes
    }

    public init(_ clip: ClipTelemetry) throws {
        let grid = Self.sampleClock(clip)
        var times: [Double] = [], values: [Quaternion] = []
        var previous: Quaternion?
        for (frame, origin) in zip(clip.frames, grid.origins) {
            for (i, q) in frame.attitudes.enumerated() {
                statistics.rawSamples += 1
                let time = origin + Double(i) * grid.period
                // Sensor zapisuje każdą próbkę dwa razy, a ostatnia klatka bywa powtórzona w całości.
                if let last = times.last, time <= last || (q == previous && time - last < 1.5 * grid.period) {
                    statistics.duplicates += 1
                    continue
                }
                previous = q
                // Znak kwaternionu jest dowolny; ciągłość wymaga krótszego łuku.
                let flip = values.last.map { $0.w * q.w + $0.x * q.x + $0.y * q.y + $0.z * q.z < 0 } ?? false
                values.append((flip ? Quaternion(w: -q.w, x: -q.x, y: -q.y, z: -q.z) : q).normalized)
                times.append(time)
            }
        }
        guard values.count > 100, let first = times.first, let last = times.last,
              last - first < 24 * 3600 else { throw ClipError.noTelemetry }
        start = first
        statistics.sampleRate = Double(values.count - 1) / (last - first)

        let count = Int((last - first) / Self.step) + 1
        attitudes.reserveCapacity(count)
        var i = 0
        for n in 0..<count {
            let time = first + Double(n) * Self.step
            let before = i
            while i < times.count - 2, times[i + 1] <= time { i += 1 }
            let gap = times[i + 1] - times[i]
            let s = min(max((time - times[i]) / gap, 0), 1)
            if gap <= 0.003 {
                attitudes.append(.slerp(values[i], values[i + 1], s))
                continue
            }
            if i != before || n == 0 {
                statistics.filledGaps += 1
                statistics.longestGap = max(statistics.longestGap, gap)
            }
            attitudes.append(Self.bridge(times, values, i, s))
        }
    }

    /// Znaczniki klatek nie leżą na siatce próbek (np. 33 lub 34 próbki na klatkę), co daje skoki czasu do 0,5 ms
    /// i pozorne piki prędkości. Czas liczony jest z ciągłego licznika próbek dopasowanego prostą do znaczników;
    /// odchyłka powyżej 4 ms oznacza prawdziwą lukę i otwiera nowy odcinek.
    private static func sampleClock(_ clip: ClipTelemetry) -> (origins: [Double], period: Double) {
        let nominal = 1 / max(clip.attitudeRate, 1)
        var counts: [Double] = [], shifts: [Double] = []
        var count = 0.0, shift = 0.0
        for (i, frame) in clip.frames.enumerated() {
            if i > 0, clip.frames[i - 1].timestamp < frame.timestamp {
                let missing = frame.timestamp - clip.frames[i - 1].timestamp - Double(clip.frames[i - 1].attitudes.count) * nominal
                if abs(missing) > 0.004 { shift += missing }
            }
            counts.append(count)
            shifts.append(shift)
            // Powtórzona klatka ma ten sam znacznik i nie przesuwa licznika.
            let repeated = i + 1 < clip.frames.count && clip.frames[i + 1].timestamp <= frame.timestamp
            if !repeated { count += Double(frame.attitudes.count) }
        }
        let n = Double(counts.count)
        let y = clip.frames.indices.map { clip.frames[$0].timestamp - shifts[$0] }
        let mx = counts.reduce(0, +) / n, my = y.reduce(0, +) / n
        var xx = 0.0, xy = 0.0
        for i in counts.indices { xx += (counts[i] - mx) * (counts[i] - mx); xy += (counts[i] - mx) * (y[i] - my) }
        let fitted = xx > 0 ? xy / xx : nominal
        let period = abs(fitted / nominal - 1) < 0.002 ? fitted : nominal
        return (counts.indices.map { my + (counts[$0] - mx) * period + shifts[$0] }, period)
    }

    /// Wypełnienie luki krzywą Hermite'a w przestrzeni stycznej: zgodna orientacja i prędkość na obu brzegach.
    private static func bridge(_ times: [Double], _ values: [Quaternion], _ i: Int, _ s: Double) -> Quaternion {
        let gap = times[i + 1] - times[i]
        func rate(_ a: Int, _ b: Int) -> Vector3 {
            guard a >= 0, b < times.count, times[b] - times[a] < 0.02 else {
                return (values[i].inverse * values[i + 1]).rotationVector / gap
            }
            return (values[a].inverse * values[b]).rotationVector / (times[b] - times[a])
        }
        let total = (values[i].inverse * values[i + 1]).rotationVector
        let v0 = rate(i - 3, i) * gap
        let w1 = rate(i + 1, i + 4) * gap
        let v1 = w1 + 0.5 * cross(total, w1)
        let s2 = s * s, s3 = s2 * s
        let phi = v0 * (s3 - 2 * s2 + s) + total * (3 * s2 - 2 * s3) + v1 * (s3 - s2)
        return (values[i] * Quaternion(rotationVector: phi)).normalized
    }

    public func attitude(at time: Double) -> Quaternion {
        let position = min(max((time - start) / Self.step, 0), Double(attitudes.count - 1))
        let i = min(Int(position), attitudes.count - 2)
        let a = attitudes[i], b = attitudes[i + 1]
        let s = position - Double(i)
        // Kąt między próbkami 1 ms jest mały, więc znormalizowana interpolacja liniowa równa się SLERP.
        return Quaternion(w: a.w + s * (b.w - a.w), x: a.x + s * (b.x - a.x),
                          y: a.y + s * (b.y - a.y), z: a.z + s * (b.z - a.z)).normalized
    }

    public func index(at time: Double) -> Int {
        min(max(Int((time - start) / Self.step), 0), attitudes.count - 1)
    }

    /// Prędkość kątowa w układzie sensora [rad/s]; element n opisuje przejście n -> n+1.
    public func rates() -> [Vector3] {
        guard attitudes.count > 1 else { return [] }
        return (0..<attitudes.count - 1).map { (attitudes[$0].inverse * attitudes[$0 + 1]).rotationVector / Self.step }
    }

    /// Odtworzenie orientacji z prędkości; łańcuch kwaternionów pozostaje ciągły.
    public static func integrate(_ rates: [Vector3], from first: Quaternion, start: Double) -> AttitudeTrack {
        var values = [first]
        values.reserveCapacity(rates.count + 1)
        for rate in rates { values.append((values[values.count - 1] * Quaternion(rotationVector: rate * step)).normalized) }
        return AttitudeTrack(start: start, attitudes: values)
    }
}
