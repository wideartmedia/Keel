// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

public enum ClipError: Error, CustomStringConvertible {
    case unreadable
    case notMP4
    case damaged(Damage)
    case noTelemetry

    /// Wartości tekstowe służą narzędziom i logom; interfejs ma własne tłumaczenia.
    public enum Damage: String {
        case truncated = "the file ends too early"
        case noHeader = "the header is missing"
        case structure = "the file structure is invalid"
        case noVideo = "there is no video track"
        case telemetry = "the flight data cannot be read"
        case telemetryMismatch = "the flight data does not match the video"
        case camera = "the camera parameters are invalid"
        case tooShort = "there are too few frames"
        case decoding = "the video cannot be decoded"
    }

    public var description: String {
        switch self {
        case .unreadable: return "The file cannot be read."
        case .notMP4: return "This is not an MP4 or MOV file."
        case .damaged(let what): return "The file is damaged or incomplete: \(what.rawValue)."
        case .noTelemetry: return "The file has no DJI flight data."
        }
    }
}

/// Odczyt liczb big-endian z kontrolą zakresu. Każde wyjście poza bufor to błąd, nie crash.
public struct ByteReader {
    public let bytes: [UInt8]
    public var position = 0

    public init(_ bytes: [UInt8]) { self.bytes = bytes }

    public var remaining: Int { bytes.count - position }

    mutating func skip(_ count: Int) throws {
        guard count >= 0, count <= remaining else { throw ClipError.damaged(.truncated) }
        position += count
    }

    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw ClipError.damaged(.truncated) }
        defer { position += 4 }
        return bytes[position..<position + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func u64() throws -> UInt64 {
        let high = try u32()
        return UInt64(high) << 32 | UInt64(try u32())
    }
}

public struct MediaTrack {
    public var handler = ""
    public var format = ""
    public var timescale: UInt32 = 0
    public var sizes: [UInt32] = []
    public var offsets: [UInt64] = []
    public var times: [UInt64] = []
}

public final class MP4Container {
    private static let maxHeaderBox: UInt64 = 256 << 20
    private static let maxSamples = 4_000_000
    private static let maxDepth = 8

    public let fileSize: UInt64
    private let handle: FileHandle
    public private(set) var tracks: [MediaTrack] = []

    public init(url: URL) throws {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let end = try? handle.seekToEnd() else { throw ClipError.unreadable }
        self.handle = handle
        fileSize = end
        var foundType = false
        var foundMovie = false
        for box in try boxes(from: 0, to: fileSize, tolerant: true) {
            if box.type == "ftyp" { foundType = true }
            if box.type == "moov" {
                foundMovie = true
                try readMovie(box)
            }
        }
        guard foundType else { throw ClipError.notMP4 }
        guard foundMovie else { throw ClipError.damaged(.noHeader) }
    }

    deinit { try? handle.close() }

    public func sample(_ index: Int, of track: MediaTrack) throws -> [UInt8] {
        guard track.sizes.indices.contains(index), track.offsets.indices.contains(index) else {
            throw ClipError.damaged(.structure)
        }
        return try read(at: track.offsets[index], count: UInt64(track.sizes[index]))
    }

    private struct Box {
        let type: String
        let start: UInt64
        let end: UInt64
    }

    private func read(at offset: UInt64, count: UInt64) throws -> [UInt8] {
        guard count <= Self.maxHeaderBox, offset <= fileSize, count <= fileSize - offset else {
            throw ClipError.damaged(.truncated)
        }
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: Int(count)) ?? (count == 0 ? Data() : nil),
              data.count == Int(count) else { throw ClipError.damaged(.truncated) }
        return [UInt8](data)
    }

    private func boxes(from start: UInt64, to end: UInt64, tolerant: Bool = false) throws -> [Box] {
        var result: [Box] = []
        var position = start
        while end - position >= 8 {
            var reader = ByteReader(try read(at: position, count: min(16, end - position)))
            var size = UInt64(try reader.u32())
            let type = String(decoding: reader.bytes[4..<8], as: UTF8.self)
            try reader.skip(4)
            var header: UInt64 = 8
            if size == 1 {
                size = try reader.u64()
                header = 16
            } else if size == 0 {
                size = end - position
            }
            guard size >= header, size <= end - position else {
                if tolerant && !result.isEmpty { break }
                throw ClipError.damaged(.structure)
            }
            result.append(Box(type: type, start: position + header, end: position + size))
            position += size
        }
        return result
    }

    private func readMovie(_ movie: Box) throws {
        for box in try boxes(from: movie.start, to: movie.end) where box.type == "trak" {
            var track = MediaTrack()
            var chunkOffsets: [UInt64] = []
            var chunkRuns: [(first: Int, count: Int)] = []
            var timeRuns: [(count: Int, delta: UInt64)] = []
            try readTrack(box, depth: 0, &track, &chunkOffsets, &chunkRuns, &timeRuns)
            try layoutSamples(&track, chunkOffsets, chunkRuns, timeRuns)
            tracks.append(track)
        }
    }

    private func readTrack(_ parent: Box, depth: Int, _ track: inout MediaTrack, _ chunkOffsets: inout [UInt64],
                           _ chunkRuns: inout [(first: Int, count: Int)],
                           _ timeRuns: inout [(count: Int, delta: UInt64)]) throws {
        guard depth < Self.maxDepth else { throw ClipError.damaged(.structure) }
        for box in try boxes(from: parent.start, to: parent.end) {
            if ["mdia", "minf", "stbl"].contains(box.type) {
                try readTrack(box, depth: depth + 1, &track, &chunkOffsets, &chunkRuns, &timeRuns)
                continue
            }
            guard ["mdhd", "hdlr", "stsd", "stsz", "stco", "co64", "stsc", "stts"].contains(box.type) else { continue }
            // Ta sama nazwa hdlr występuje też w minf; liczy się pierwszy, z mdia.
            if box.type == "hdlr" && !track.handler.isEmpty { continue }
            var reader = ByteReader(try read(at: box.start, count: box.end - box.start))
            let version = reader.bytes.first ?? 0
            try reader.skip(4)
            switch box.type {
            case "mdhd":
                try reader.skip(version == 1 ? 16 : 8)
                track.timescale = try reader.u32()
            case "hdlr":
                try reader.skip(8)
                track.handler = String(decoding: reader.bytes[8..<12], as: UTF8.self)
            case "stsd":
                try reader.skip(12)
                track.format = String(decoding: reader.bytes[12..<16], as: UTF8.self)
            case "stsz":
                let fixed = try reader.u32()
                let count = try tableCount(&reader, entry: fixed == 0 ? 4 : 0)
                track.sizes = try (0..<count).map { _ in fixed == 0 ? try reader.u32() : fixed }
            case "stco":
                let count = try tableCount(&reader, entry: 4)
                chunkOffsets = try (0..<count).map { _ in UInt64(try reader.u32()) }
            case "co64":
                let count = try tableCount(&reader, entry: 8)
                chunkOffsets = try (0..<count).map { _ in try reader.u64() }
            case "stsc":
                let count = try tableCount(&reader, entry: 12)
                for _ in 0..<count {
                    let first = Int(try reader.u32())
                    let perChunk = Int(try reader.u32())
                    try reader.skip(4)
                    chunkRuns.append((first, perChunk))
                }
            default:
                let count = try tableCount(&reader, entry: 8)
                for _ in 0..<count {
                    let samples = Int(try reader.u32())
                    timeRuns.append((samples, UInt64(try reader.u32())))
                }
            }
        }
    }

    private func tableCount(_ reader: inout ByteReader, entry: Int) throws -> Int {
        let count = Int(try reader.u32())
        guard count <= Self.maxSamples, count * entry <= reader.remaining else {
            throw ClipError.damaged(.structure)
        }
        return count
    }

    private func layoutSamples(_ track: inout MediaTrack, _ chunkOffsets: [UInt64],
                               _ chunkRuns: [(first: Int, count: Int)],
                               _ timeRuns: [(count: Int, delta: UInt64)]) throws {
        let total = track.sizes.count
        track.offsets.reserveCapacity(total)
        for (run, entry) in chunkRuns.enumerated() {
            let last = run + 1 < chunkRuns.count ? chunkRuns[run + 1].first - 1 : chunkOffsets.count
            guard entry.first >= 1, last <= chunkOffsets.count, entry.first <= last + 1 else {
                throw ClipError.damaged(.structure)
            }
            for chunk in entry.first..<(last + 1) {
                var offset = chunkOffsets[chunk - 1]
                for _ in 0..<entry.count where track.offsets.count < total {
                    let size = UInt64(track.sizes[track.offsets.count])
                    guard offset <= fileSize, size <= fileSize - offset else {
                        throw ClipError.damaged(.truncated)
                    }
                    track.offsets.append(offset)
                    offset += size
                }
            }
        }
        guard track.offsets.count == total else { throw ClipError.damaged(.structure) }
        var time: UInt64 = 0
        track.times.reserveCapacity(total)
        for run in timeRuns {
            for _ in 0..<min(run.count, total - track.times.count) {
                track.times.append(time)
                time += run.delta
            }
        }
        guard track.times.count == total else { throw ClipError.damaged(.structure) }
    }
}
