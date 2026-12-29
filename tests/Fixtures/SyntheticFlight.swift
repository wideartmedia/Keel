// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore

/// Wymyślony lot o znanym ruchu kamery. Testy porównują z nim wyniki silnika, więc nie potrzebują prawdziwych nagrań.
public struct SyntheticFlight: Sendable {
    public var width = 1440
    public var height = 1080
    public var frameRate = 50.0
    public var frameCount = 250
    public var readout = 0.012
    /// O tyle próbki żyroskopu wyprzedzają obraz [s].
    public var offset = 0.003
    public var distortion = [0.155131, 0.137141, -0.093861, 0.004170]
    /// Znaki 5 i 6 numeru kodują rok i miesiąc produkcji: P3 to marzec 2026, N6 to czerwiec 2025.
    public var serial = "1581P3TEST0001"
    /// Fałszywe impulsy żyroskopu: chwila [s] i kąt [rad].
    public var pulses: [(time: Double, angle: Double)] = []

    public init() {}

    public var duration: Double { Double(frameCount) / frameRate }
    public var focal: Double { 1457 * Double(width) / 3840 }
    public var lens: LensModel { LensModel(focal: focal, width: width, height: height, k: distortion) }

    /// Kamera w układzie świata: lot przed siebie, zwroty lewo/prawo i drgania.
    public func camera(at t: Double) -> Quaternion {
        let yaw = 0.55 * sin(1.3 * t) + 0.012 * sin(2 * .pi * 7 * t)
        let pitch = 0.10 * sin(0.9 * t + 1) + 0.010 * sin(2 * .pi * 9 * t + 2)
        let roll = 0.18 * sin(1.1 * t + 0.4) + 0.008 * sin(2 * .pi * 11 * t)
        // Oś z kamery patrzy wzdłuż osi x świata, a dół kadru wskazuje ziemię.
        let level = Quaternion(w: 0.5, x: -0.5, y: 0.5, z: -0.5)
        return (Quaternion(rotationVector: Vector3(0, 0, yaw)) * level
            * Quaternion(rotationVector: Vector3(pitch, 0, 0)) * Quaternion(rotationVector: Vector3(0, 0, roll))).normalized
    }

    /// Zapis żyroskopu: prawdziwy obrót razem z impulsami.
    public func attitude(at t: Double) -> Quaternion {
        var recorded = camera(at: t) * SyncResult.nominalMount
        for pulse in pulses where t >= pulse.time {
            recorded = recorded * Quaternion(rotationVector: Vector3(0, 0, pulse.angle * min((t - pulse.time) / 0.004, 1)))
        }
        return recorded.normalized
    }

    /// Próbki telemetrii w formacie ścieżki djmd, po jednej na klatkę.
    public func telemetry() -> [[UInt8]] {
        let perFrame = 1000 / frameRate
        return (0..<frameCount).map { n in
            let begin = Int((Double(n) * perFrame).rounded()), end = Int((Double(n + 1) * perFrame).rounded())
            var imu = Proto()
            imu.varint(1, UInt64(1_000_000 + begin * 1000))
            imu.varint(2, UInt64(n + 1))
            for i in begin..<end {
                let q = attitude(at: Double(i) / 1000)
                imu.message(3) { p in [q.w, q.x, q.y, q.z].enumerated().forEach { p.float($0 + 1, Float($1)) } }
            }
            var frame = Proto()
            if n == 0 { header(&frame) }
            frame.message(3) { $0.message(3) { $0.bytes(2, imu.data) } }
            return frame.data
        }
    }

    private func header(_ frame: inout Proto) {
        frame.message(1) { clip in
            clip.message(1) { device in
                device.text(5, serial)
                device.text(6, "01.00.0000")
                device.text(10, "DJI O4P")
            }
            clip.message(3) { $0.bytes(1, distortion.flatMap { Proto.little(Float($0).bitPattern) }) }
            clip.message(4) { $0.varint(1, UInt64(readout * 1e9)) }
            clip.message(8) { $0.float(1, Float(focal)) }
            clip.message(10) { $0.varint(1, 1000) }
            clip.message(11) { $0.float(1, Float(frameRate)) }
        }
        frame.message(2) { video in
            video.message(2) { $0.message(3) { $0.text(1, serial) } }
            video.message(3) { $0.varint(1, UInt64(width)); $0.varint(2, UInt64(height)) }
        }
    }
}

/// Najprostszy zapis protobuf.
struct Proto {
    private(set) var data: [UInt8] = []

    static func little(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }

    private mutating func raw(_ value: UInt64) {
        var rest = value
        while rest > 127 { data.append(UInt8(rest & 127) | 128); rest >>= 7 }
        data.append(UInt8(rest))
    }

    mutating func varint(_ number: Int, _ value: UInt64) { raw(UInt64(number << 3)); raw(value) }
    mutating func float(_ number: Int, _ value: Float) { raw(UInt64(number << 3 | 5)); data += Self.little(value.bitPattern) }
    mutating func bytes(_ number: Int, _ value: [UInt8]) { raw(UInt64(number << 3 | 2)); raw(UInt64(value.count)); data += value }
    mutating func text(_ number: Int, _ value: String) { bytes(number, Array(value.utf8)) }
    mutating func message(_ number: Int, _ build: (inout Proto) -> Void) {
        var inner = Proto()
        build(&inner)
        bytes(number, inner.data)
    }
}
