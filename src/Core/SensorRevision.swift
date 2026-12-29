// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

public enum SensorRevision: String {
    case old
    case new
    case unknown

    /// Znaki 5-6 numeru seryjnego to rok i miesiąc produkcji: N = 2025, P = 2026 (litery O i I pominięte),
    /// miesiąc 1-9, A, B, C. Zmianę żyroskopu datuje się na przełom 2025/2026, styczeń 2026 jest niepewny.
    /// Ważniejszy jest kod modułu kamery, bo to w nim siedzi żyroskop.
    public static func fromSerials(module: String, unit: String) -> SensorRevision {
        for serial in [module, unit] {
            let code = Array(serial.uppercased().dropFirst(4).prefix(2))
            guard serial.count >= 10, code.count == 2,
                  let year = Array("KLMNPQRSTUVWXYZ").firstIndex(of: code[0]).map({ 2022 + $0 }),
                  let month = Array("123456789ABC").firstIndex(of: code[1]).map({ $0 + 1 }) else { continue }
            let production = year * 12 + month
            if production < 2026 * 12 + 1 { return .old }
            if production > 2026 * 12 + 1 { return .new }
        }
        return .unknown
    }
}
