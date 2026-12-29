// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

/// Składa pliki MP4 do testów: cały plik z pustym obrazem albo gotowy film z dopisaną telemetrią.
public enum MovieFile {
    /// Plik bez prawdziwego obrazu; wystarcza do testów odczytu telemetrii.
    public static func placeholder(_ flight: SyntheticFlight) -> [UInt8] {
        let type = box("ftyp", Array("isom".utf8) + u32(0) + Array("isommp42".utf8))
        let video = (0..<flight.frameCount).map { [UInt8](repeating: UInt8($0 & 255), count: 24) }
        let telemetry = flight.telemetry()
        let start = type.count + 8
        let (videoTrack, next) = track(1, "vide", "hvc1", video, rate: flight.frameRate, at: start)
        let (dataTrack, _) = track(2, "meta", "djmd", telemetry, rate: flight.frameRate, at: next)
        let movie = box("moov", header(flight) + videoTrack + dataTrack)
        return type + box("mdat", (video + telemetry).flatMap { $0 }) + movie
    }

    /// Dopisuje ścieżkę djmd na końcu filmu. Stary nagłówek zostaje na miejscu jako wolne miejsce, więc położenie obrazu się nie zmienia.
    public static func addTelemetry(_ flight: SyntheticFlight, to file: URL) throws {
        var bytes = [UInt8](try Data(contentsOf: file))
        var position = 0, movie: Range<Int>?
        while position + 8 <= bytes.count {
            var size = Int(value(bytes, position))
            if size == 1 { size = Int(value(bytes, position + 8)) << 32 | Int(value(bytes, position + 12)) }
            if size == 0 { size = bytes.count - position }
            guard size >= 8, position + size <= bytes.count else { break }
            if Array(bytes[position + 4..<position + 8]) == Array("moov".utf8) { movie = position..<position + size }
            position += size
        }
        guard let movie else { throw CocoaError(.fileReadCorruptFile) }
        let content = Array(bytes[movie.lowerBound + 8..<movie.upperBound])
        bytes.replaceSubrange(movie.lowerBound + 4..<movie.lowerBound + 8, with: Array("free".utf8))
        let telemetry = flight.telemetry()
        let (extra, _) = track(9, "meta", "djmd", telemetry, rate: flight.frameRate, at: bytes.count + 8)
        bytes += box("mdat", telemetry.flatMap { $0 }) + box("moov", content + extra)
        try Data(bytes).write(to: file)
    }

    private static func value(_ bytes: [UInt8], _ at: Int) -> UInt32 { bytes[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }
    private static func u32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - 8 * $0)) } }
    private static func box(_ type: String, _ content: [UInt8]) -> [UInt8] { u32(content.count + 8) + Array(type.utf8) + content }
    private static func full(_ type: String, _ content: [UInt8]) -> [UInt8] { box(type, u32(0) + content) }
    private static let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].flatMap(u32)

    private static func header(_ flight: SyntheticFlight) -> [UInt8] {
        full("mvhd", u32(0) + u32(0) + u32(1000) + u32(Int(flight.duration * 1000)) + u32(0x10000) + [1, 0, 0, 0] + u32(0) + u32(0)
            + matrix + [UInt8](repeating: 0, count: 24) + u32(3))
    }

    private static func track(_ id: Int, _ handler: String, _ format: String, _ samples: [[UInt8]], rate: Double, at start: Int) -> ([UInt8], Int) {
        let scale = 30000, step = Int((Double(scale) / rate).rounded()), length = step * samples.count
        let entry = box(format, [UInt8](repeating: 0, count: 6) + [0, 1] + (handler == "vide" ? [UInt8](repeating: 0, count: 70) : []))
        let table = full("stsd", u32(1) + entry) + full("stts", u32(1) + u32(samples.count) + u32(step))
            + full("stsc", u32(1) + u32(1) + u32(samples.count) + u32(1))
            + full("stsz", u32(0) + u32(samples.count) + samples.flatMap { u32($0.count) }) + full("stco", u32(1) + u32(start))
        let reference = box("dinf", full("dref", u32(1) + box("url ", [0, 0, 0, 1])))
        let kind = handler == "vide" ? box("vmhd", [0, 0, 0, 1] + [UInt8](repeating: 0, count: 8)) : full("nmhd", [])
        let media = full("mdhd", u32(0) + u32(0) + u32(scale) + u32(length) + [0x55, 0xC4, 0, 0])
            + full("hdlr", u32(0) + Array(handler.utf8) + [UInt8](repeating: 0, count: 13)) + box("minf", kind + reference + box("stbl", table))
        let head = box("tkhd", [0, 0, 0, 1] + u32(0) + u32(0) + u32(id) + u32(0) + u32(length * 1000 / scale) + [UInt8](repeating: 0, count: 16)
            + matrix + u32(0) + u32(0))
        return (box("trak", head + box("mdia", media)), start + samples.reduce(0) { $0 + $1.count })
    }
}
