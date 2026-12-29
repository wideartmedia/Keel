// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Dispatch
import Foundation
import KeelCore

/// Obraz, który widziałaby kamera w czasie lotu: ziemia z fakturą, niebo i linia horyzontu, razem z rolling shutter i dystorsją.
public final class Scenery: @unchecked Sendable {
    private let flight: SyntheticFlight
    private let rays: [SIMD3<Float>]

    public init(_ flight: SyntheticFlight) {
        self.flight = flight
        let lens = flight.lens, width = flight.width
        rays = (0..<width * flight.height).map { n in
            let ray = lens.ray(SIMD2(Double(n % width), Double(n / width)))
            return SIMD3(Float(ray.x), Float(ray.y), Float(ray.z))
        }
    }

    /// Klatka NV12 w zakresie wideo.
    public func draw(_ frame: Int, _ output: UnsafeMutablePointer<UInt8>) {
        let (width, height) = (flight.width, flight.height)
        nonisolated(unsafe) let pixels = output
        DispatchQueue.concurrentPerform(iterations: height / 2) { pair in
            for row in pair * 2..<pair * 2 + 2 {
                let time = Double(frame) / flight.frameRate + flight.offset + flight.readout * ((Double(row) + 0.5) / Double(height) - 0.5)
                let camera = flight.camera(at: time)
                let axes = [Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, 1)].map { v -> SIMD3<Float> in
                    let r = camera.rotate(v)
                    return SIMD3(Float(r.x), Float(r.y), Float(r.z))
                }
                for x in 0..<width {
                    let ray = rays[row * width + x], point = axes[0] * ray.x + axes[1] * ray.y + axes[2] * ray.z
                    let color = Self.color(point)
                    pixels[row * width + x] = UInt8(16 + 219 * min(max(color.x, 0), 1))
                    guard row % 2 == 0, x % 2 == 0 else { continue }
                    let at = width * height + pair * width + x
                    pixels[at] = UInt8(128 + 224 * color.y)
                    pixels[at + 1] = UInt8(128 + 224 * color.z)
                }
            }
        }
    }

    /// Jasność, Cb i Cr dla kierunku w świecie; oś z wskazuje niebo.
    private static func color(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let coarse = noise(p * 14), fine = noise(p * 45 + 100)
        guard p.z < 0.02 * (coarse - 0.5) else {
            return SIMD3(0.72 - 0.25 * p.z + 0.10 * (fine - 0.5), 0.06 + 0.06 * p.z, -0.05)
        }
        return SIMD3(0.12 + 0.35 * coarse + 0.35 * fine, -0.07 - 0.04 * coarse, 0.02 + 0.04 * fine)
    }

    /// Gładki szum z sześciennej siatki losowych wartości.
    private static func noise(_ p: SIMD3<Float>) -> Float {
        let base = p.rounded(.down), f = p - base, w = f * f * (3 - 2 * f)
        let (x, y, z) = (Int32(base.x), Int32(base.y), Int32(base.z))
        func value(_ i: Int32, _ j: Int32, _ k: Int32) -> Float {
            var h = UInt32(bitPattern: (x + i) &* 73_856_093 ^ (y + j) &* 19_349_663 ^ (z + k) &* 83_492_791)
            h = (h ^ h >> 13) &* 0x5BD1_E995
            return Float((h ^ h >> 15) & 1023) / 1023
        }
        func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
        let near = mix(mix(value(0, 0, 0), value(1, 0, 0), w.x), mix(value(0, 1, 0), value(1, 1, 0), w.x), w.y)
        let far = mix(mix(value(0, 0, 1), value(1, 0, 1), w.x), mix(value(0, 1, 1), value(1, 1, 1), w.x), w.y)
        return mix(near, far, w.z)
    }
}
