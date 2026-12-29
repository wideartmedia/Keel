// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

public typealias Vector3 = SIMD3<Double>

public func dot(_ a: Vector3, _ b: Vector3) -> Double { (a * b).sum() }
public func length(_ a: Vector3) -> Double { dot(a, a).squareRoot() }
public func cross(_ a: Vector3, _ b: Vector3) -> Vector3 {
    Vector3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

public struct Quaternion: Equatable {
    public var w = 1.0, x = 0.0, y = 0.0, z = 0.0

    public var norm: Double { (w * w + x * x + y * y + z * z).squareRoot() }
    public var inverse: Quaternion { Quaternion(w: w, x: -x, y: -y, z: -z) }
    public var normalized: Quaternion {
        let n = norm
        return Quaternion(w: w / n, x: x / n, y: y / n, z: z / n)
    }

    public static func * (a: Quaternion, b: Quaternion) -> Quaternion {
        Quaternion(w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
                   x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
                   y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
                   z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w)
    }

    public init(w: Double = 1, x: Double = 0, y: Double = 0, z: Double = 0) {
        (self.w, self.x, self.y, self.z) = (w, x, y, z)
    }

    public init(rotationVector v: Vector3) {
        let angle = length(v)
        let scale = angle < 1e-9 ? 0.5 : sin(angle / 2) / angle
        self.init(w: cos(angle / 2), x: v.x * scale, y: v.y * scale, z: v.z * scale)
    }

    /// Wektor obrotu dla krótszego z dwóch równoważnych łuków.
    public var rotationVector: Vector3 {
        let sign = w < 0 ? -1.0 : 1.0
        let axis = Vector3(x, y, z) * sign
        let sine = length(axis)
        guard sine > 1e-12 else { return axis * 2 }
        return axis * (2 * atan2(sine, w * sign) / sine)
    }

    public func rotate(_ v: Vector3) -> Vector3 {
        let u = Vector3(x, y, z)
        let t = 2 * cross(u, v)
        return v + w * t + cross(u, t)
    }

    public static func slerp(_ a: Quaternion, _ b: Quaternion, _ t: Double) -> Quaternion {
        a * Quaternion(rotationVector: (a.inverse * b).rotationVector * t)
    }
}

/// Układ równań liniowych małego rozmiaru (eliminacja Gaussa z wyborem elementu głównego).
public func solveLinear(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
    let n = rhs.count
    var a = matrix, b = rhs
    for column in 0..<n {
        guard let pivot = (column..<n).max(by: { abs(a[$0][column]) < abs(a[$1][column]) }),
              abs(a[pivot][column]) > 1e-14 else { return nil }
        a.swapAt(column, pivot)
        b.swapAt(column, pivot)
        for row in column + 1..<max(n, column + 1) {
            let factor = a[row][column] / a[column][column]
            for k in column..<n { a[row][k] -= factor * a[column][k] }
            b[row] -= factor * b[column]
        }
    }
    for row in stride(from: n - 1, through: 0, by: -1) {
        for k in row + 1..<max(n, row + 1) { b[row] -= a[row][k] * b[k] }
        b[row] /= a[row][row]
    }
    return b
}

/// Obrót R minimalizujący sumę w|b - R a|² (metoda Horna, iteracja potęgowa na macierzy 4x4).
public func alignVectors(_ a: [Vector3], _ b: [Vector3], weights: [Double]? = nil) -> Quaternion {
    var s = [[Double]](repeating: [0, 0, 0], count: 3)
    for i in a.indices {
        let w = weights?[i] ?? 1
        for r in 0..<3 { for c in 0..<3 { s[r][c] += w * a[i][r] * b[i][c] } }
    }
    let n = [[s[0][0] + s[1][1] + s[2][2], s[1][2] - s[2][1], s[2][0] - s[0][2], s[0][1] - s[1][0]],
             [s[1][2] - s[2][1], s[0][0] - s[1][1] - s[2][2], s[0][1] + s[1][0], s[2][0] + s[0][2]],
             [s[2][0] - s[0][2], s[0][1] + s[1][0], s[1][1] - s[0][0] - s[2][2], s[1][2] + s[2][1]],
             [s[0][1] - s[1][0], s[2][0] + s[0][2], s[1][2] + s[2][1], s[2][2] - s[0][0] - s[1][1]]]
    // Przesunięcie widma, aby największa wartość własna była też największa co do modułu.
    let shift = n.map { $0.reduce(0) { $0 + abs($1) } }.max() ?? 1
    var best = [1.0, 0, 0, 0]
    var bestValue = -Double.infinity
    for start in 0..<4 {
        var v = [0.1, 0.1, 0.1, 0.1]
        v[start] = 1
        for _ in 0..<200 {
            var next = (0..<4).map { r in shift * v[r] + (0..<4).reduce(0) { $0 + n[r][$1] * v[$1] } }
            let norm = next.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard norm > 0 else { break }
            for i in 0..<4 { next[i] /= norm }
            v = next
        }
        let value = (0..<4).reduce(0) { sum, r in sum + v[r] * (0..<4).reduce(0) { $0 + n[r][$1] * v[$1] } }
        if value > bestValue { (best, bestValue) = (v, value) }
    }
    return Quaternion(w: best[0], x: best[1], y: best[2], z: best[3]).normalized
}

public func percentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int(p * Double(sorted.count - 1) + 0.5))]
}
