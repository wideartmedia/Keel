// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

/// Obiektyw: r = f·θ·(1 + k1θ² + k2θ⁴ + k3θ⁶ + k4θ⁸). Współrzędne w pikselach, środek piksela ma indeks całkowity.
public struct LensModel {
    public let focal: Double
    public let center: SIMD2<Double>
    public let k: [Double]
    /// Największy kąt, dla którego model jest monotoniczny. Dalej wielomian zawraca i nie ma sensu fizycznego.
    public let maxAngle: Double

    public init(focal: Double, width: Int, height: Int, k: [Double]) {
        self.focal = focal
        center = SIMD2(Double(width - 1) / 2, Double(height - 1) / 2)
        let k = k.count == 4 && k.allSatisfy(\.isFinite) ? k : [0, 0, 0, 0]
        self.k = k
        var limit = 0.0
        while limit < 1.55, Self.slope(limit + 0.005, k) > 0.05 { limit += 0.005 }
        maxAngle = limit
    }

    private static func slope(_ t: Double, _ k: [Double]) -> Double {
        let t2 = t * t
        return 1 + t2 * (3 * k[0] + t2 * (5 * k[1] + t2 * (7 * k[2] + t2 * 9 * k[3])))
    }

    /// Promień w jednostkach ogniskowej dla kąta od osi.
    public func radius(_ theta: Double) -> Double {
        let t2 = theta * theta
        return theta * (1 + t2 * (k[0] + t2 * (k[1] + t2 * (k[2] + t2 * k[3]))))
    }

    public func angle(_ radius: Double) -> Double {
        var theta = min(radius, maxAngle)
        for _ in 0..<12 {
            let step = (self.radius(theta) - radius) / max(Self.slope(theta, k), 0.05)
            theta = min(max(theta - step, 0), maxAngle)
            if abs(step) < 1e-10 { break }
        }
        return theta
    }

    public func ray(_ p: SIMD2<Double>) -> Vector3 {
        let d = (p - center) / focal
        let r = (d * d).sum().squareRoot()
        guard r > 1e-9 else { return Vector3(0, 0, 1) }
        let theta = angle(r)
        return Vector3(d.x / r * sin(theta), d.y / r * sin(theta), cos(theta))
    }

    /// Rzut kierunku na matrycę; nil poza zakresem ważności modelu.
    public func project(_ v: Vector3) -> SIMD2<Double>? {
        let side = (v.x * v.x + v.y * v.y).squareRoot()
        let theta = atan2(side, v.z)
        guard theta <= maxAngle else { return nil }
        guard side > 1e-12 else { return center }
        return center + SIMD2(v.x, v.y) * (focal * radius(theta) / side)
    }
}
