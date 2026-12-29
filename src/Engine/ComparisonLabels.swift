// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import CoreText
import CoreVideo
import Foundation

/// Napisy przed i po w filmie porównawczym, nakładane wprost na lumę gotowej klatki.
final class ComparisonLabels {
    private struct Label {
        var mask: [UInt8]
        var width: Int
        var height: Int
    }

    private let texts: [String]
    private var labels: [Label] = []

    init(_ texts: [String]) { self.texts = texts }

    func draw(on image: CVPixelBuffer) {
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        if labels.isEmpty { labels = texts.map { Self.make($0, size: Double(height) / 24) } }
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(image, 0), let chroma = CVPixelBufferGetBaseAddressOfPlane(image, 1) else { return }
        let rows = (CVPixelBufferGetBytesPerRowOfPlane(image, 0), CVPixelBufferGetBytesPerRowOfPlane(image, 1))
        let inset = height / 30 & ~1, deep = image.isTenBit
        for (side, label) in labels.enumerated() {
            let left = side * width / 2 + inset
            for y in 0..<min(label.height, height - inset) {
                for x in 0..<min(label.width, width / 2 - inset) {
                    // Tło przyciemnia obraz do 35%, litery mają jasność 90%.
                    let text = Double(label.mask[y * label.width + x]) / 255
                    func mix(_ old: Double) -> Double { (16 + (old - 16) * 0.35) * (1 - text) + 213 * text }
                    let column = left + x, row = inset + y
                    if deep {
                        let p = (luma + row * rows.0).assumingMemoryBound(to: UInt16.self)
                        p[column] = UInt16(min(max(mix(Double(p[column]) / 256), 0), 255) * 256) & 0xFFC0
                    } else {
                        let p = (luma + row * rows.0).assumingMemoryBound(to: UInt8.self)
                        p[column] = UInt8(min(max(mix(Double(p[column])), 0), 255))
                    }
                    guard row % 2 == 0 else { continue }
                    if deep {
                        let p = (chroma + row / 2 * rows.1).assumingMemoryBound(to: UInt16.self)
                        let center = 32768.0
                        p[column] = UInt16(center + (Double(p[column]) - center) * 0.35 * (1 - text)) & 0xFFC0
                    } else {
                        let p = (chroma + row / 2 * rows.1).assumingMemoryBound(to: UInt8.self)
                        p[column] = UInt8(128 + (Double(p[column]) - 128) * 0.35 * (1 - text))
                    }
                }
            }
        }
    }

    private static func make(_ text: String, size: Double) -> Label {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return Label(mask: [], width: 0, height: 0) }
        let line = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let length = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let width = Int(length + size) & ~1, height = Int(ascent + descent + size * 0.5) & ~1
        var mask = [UInt8](repeating: 0, count: width * height)
        mask.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.textPosition = CGPoint(x: size / 2, y: descent + size * 0.25)
            CTLineDraw(line, context)
        }
        return Label(mask: mask, width: width, height: height)
    }
}
