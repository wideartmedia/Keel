// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import SwiftUI

/// Znak programu: otwarty kadr, linia horyzontu i stępka pod nią. Ta sama geometria co w docs/assets/logo-mark.svg.
struct KeelMark: View {
    var body: some View {
        Canvas { context, size in
            let unit = min(size.width, size.height) / 64
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
            var frame = Path()
            frame.addLines([at(8, 27), at(8, 8), at(56, 8), at(56, 27)])
            context.stroke(frame, with: .foreground, style: StrokeStyle(lineWidth: 7 * unit, lineJoin: .miter))
            context.fill(Path(CGRect(x: 4.5 * unit, y: 34 * unit, width: 55 * unit, height: 7 * unit)), with: .foreground)
            var keel = Path()
            keel.addLines([at(20, 47), at(44, 47), at(37, 60), at(27, 60)])
            keel.closeSubpath()
            context.fill(keel, with: .foreground)
        }
    }
}
