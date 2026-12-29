// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Dispatch
import Foundation

public struct StabilizationSettings: Equatable, Sendable {
    /// 0 = oryginał bez stabilizacji, 1 = bardzo spokojna kamera.
    public var intensity = 0.5
    /// Jak chętnie kamera podąża za szybkim obrotem (figury, zwroty): 0...1.
    public var responsiveness = 0.5
    /// Utrzymanie poziomu horyzontu: 0...1.
    public var horizonLock = 0.0
    /// Największe dodatkowe przycięcie względem nieruchomego kadru; nil dobiera je do intensywności.
    public var maxCrop: Double?

    public var lensEnabled = true
    /// 0 = zachowany charakter obiektywu, 1 = obraz prostoliniowy.
    public var lensStrength = 1.0
    /// Profil wybrany ręcznie; nil = profil klipu.
    public var profile: CameraProfile?
    /// Ręczne poprawki profilu: mnożniki ogniskowej, dystorsji i czasu odczytu matrycy.
    public var focalScale = 1.0
    public var distortionScale = 1.0
    public var readoutScale = 1.0
    public init() {}

    var lensCorrection: Double { lensEnabled ? min(max(lensStrength, 0), 1) : 0 }
    var cropLimit: Double { max(maxCrop ?? 0.12 + 0.26 * intensity, 0.02) }
    /// Pierwsze 10% suwaka przechodzi płynnie od oryginału do stabilizacji.
    var blend: Double {
        let t = min(max(intensity / 0.1, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

public enum TrajectorySmoother {
    /// Wygładzenie na SO(3): dwa symetryczne przebiegi wykładnicze (przód + tył) ze stałą czasową zależną od prędkości.
    /// `up` to pion świata w kolejnych klatkach; `scale` skraca stałą czasową w wybranych klatkach.
    static func smooth(_ path: [Quaternion], frameRate: Double, settings: StabilizationSettings, up: [Vector3], scale: [Double]) -> [Quaternion] {
        guard path.count > 2 else { return path }
        let base = 0.05 * pow(24, min(max(settings.intensity, 0), 1))
        let speeds = envelope(path, frameRate)
        // Prędkość, przy której stała czasowa spada o połowę.
        let knee = 400 * pow(0.12, min(max(settings.responsiveness, 0), 1))
        let gains = zip(speeds, scale).map { speed, scale -> Double in
            let tau = max(base / (1 + pow(speed / knee, 2)) * scale, 0.02)
            return 1 - exp(-1 / (tau * frameRate))
        }
        var result = path
        for _ in 0..<2 {
            for i in 1..<result.count { result[i] = .slerp(result[i - 1], result[i], gains[i]) }
            for i in stride(from: result.count - 2, through: 0, by: -1) { result[i] = .slerp(result[i + 1], result[i], gains[i]) }
        }
        guard settings.horizonLock > 0 else { return result }
        return zip(result, up).map { level($0, up: $1, amount: settings.horizonLock) }
    }

    /// Obwiednia prędkości obrotu [°/s] uśredniona w ok. 0,3 s, żeby stała czasowa nie skakała.
    private static func envelope(_ path: [Quaternion], _ frameRate: Double) -> [Double] {
        var speed = path.indices.map { i -> Double in
            let a = path[max(i - 1, 0)], b = path[min(i + 1, path.count - 1)]
            return length((a.inverse * b).rotationVector) * frameRate / 2 * 180 / .pi
        }
        let gain = 1 - exp(-1 / (0.15 * frameRate))
        for _ in 0..<2 {
            for i in 1..<speed.count { speed[i] = speed[i - 1] + gain * (speed[i] - speed[i - 1]) }
            for i in stride(from: speed.count - 2, through: 0, by: -1) { speed[i] = speed[i + 1] + gain * (speed[i] - speed[i + 1]) }
        }
        return speed
    }

    /// Obrót wokół osi optycznej, po którym pion świata leży w pionie kadru. Przy patrzeniu w górę lub w dół
    /// oraz w locie na plecach korekta płynnie zanika.
    private static func level(_ q: Quaternion, up: Vector3, amount: Double) -> Quaternion {
        let vertical = q.inverse.rotate(up)
        let planar = (vertical.x * vertical.x + vertical.y * vertical.y).squareRoot()
        guard planar > 0.05 else { return q }
        let roll = atan2(vertical.x, -vertical.y)
        let tilt = min(max((planar - 0.15) / 0.35, 0), 1)
        let inverted = min(max((.pi - abs(roll)) / (.pi / 3), 0), 1)
        return (q * Quaternion(rotationVector: Vector3(0, 0, roll * amount * tilt * inverted))).normalized
    }
}
