// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

/// Minimalny dekoder formatu binarnego Protocol Buffers (publiczna specyfikacja wire format).
public struct ProtoMessage {
    public enum Value {
        case varint(UInt64)
        case fixed32(UInt32)
        case fixed64(UInt64)
        case bytes(ArraySlice<UInt8>)
    }

    public private(set) var fields: [(number: Int, value: Value)] = []

    public init(_ data: ArraySlice<UInt8>) throws {
        var position = data.startIndex

        func varint() throws -> UInt64 {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while position < data.endIndex, shift < 64 {
                let byte = data[position]
                position += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return value }
                shift += 7
            }
            throw ClipError.damaged(.telemetry)
        }

        func little(_ count: Int) throws -> UInt64 {
            guard data.endIndex - position >= count else { throw ClipError.damaged(.telemetry) }
            defer { position += count }
            return data[position..<position + count].reversed().reduce(0) { $0 << 8 | UInt64($1) }
        }

        while position < data.endIndex {
            let key = try varint()
            guard let number = Int(exactly: key >> 3), number > 0 else {
                throw ClipError.damaged(.telemetry)
            }
            switch key & 7 {
            case 0: fields.append((number, .varint(try varint())))
            case 1: fields.append((number, .fixed64(try little(8))))
            case 5: fields.append((number, .fixed32(UInt32(try little(4)))))
            case 2:
                let length = try varint()
                guard length <= UInt64(data.endIndex - position) else {
                    throw ClipError.damaged(.telemetry)
                }
                let end = position + Int(length)
                fields.append((number, .bytes(data[position..<end])))
                position = end
            default: throw ClipError.damaged(.telemetry)
            }
        }
    }

    public func value(_ path: Int...) -> Value? {
        var message = self
        for (depth, number) in path.enumerated() {
            guard let value = message.fields.first(where: { $0.number == number })?.value else { return nil }
            if depth == path.count - 1 { return value }
            guard case .bytes(let data) = value, let next = try? ProtoMessage(data) else { return nil }
            message = next
        }
        return nil
    }
}

extension ProtoMessage.Value {
    public var integer: Int64? { if case .varint(let v) = self { return Int64(bitPattern: v) }; return nil }
    public var float: Double? { if case .fixed32(let v) = self { return Double(Float(bitPattern: v)) }; return nil }
    public var data: ArraySlice<UInt8>? { if case .bytes(let v) = self { return v }; return nil }
    public var text: String? { data.map { String(decoding: $0, as: UTF8.self) } }

    /// Spakowana tablica liczb float32.
    public var floats: [Double]? {
        guard let data, data.count % 4 == 0 else { return nil }
        let raw = Array(data)
        return stride(from: 0, to: raw.count, by: 4).map { i in
            Double(Float(bitPattern: UInt32(raw[i]) | UInt32(raw[i + 1]) << 8 | UInt32(raw[i + 2]) << 16
                | UInt32(raw[i + 3]) << 24))
        }
    }
}

public struct TelemetryFrame {
    /// Zegar sensora na początku paczki próbek [s].
    public var timestamp: Double
    /// Chwila klatki w zegarze sensora; różni się od `timestamp`, gdy paczka jest powtórzona.
    public var captureTime = 0.0
    public var counter: Int64
    public var attitudes: [Quaternion]
}

public struct ClipTelemetry {
    public var model = ""
    public var firmware = ""
    public var unitSerial = ""
    public var moduleSerial = ""
    public var width = 0
    public var height = 0
    public var frameRate = 0.0
    public var attitudeRate = 0.0
    public var focalLength = 0.0
    public var distortion: [Double] = []
    public var readoutTime = 0.0
    /// Czy plik zawiera próbki żyroskopu.
    public var hasSensor = true
    /// Czy parametry obiektywu pochodzą z pliku.
    public var hasLens = true
    public var frames: [TelemetryFrame] = []
    /// Czas prezentacji każdej klatki wideo [s].
    public var videoTimes: [Double] = []

    public init(container: MP4Container) throws {
        guard let track = container.tracks.first(where: { $0.format == "djmd" }), !track.sizes.isEmpty else {
            throw ClipError.noTelemetry
        }
        frames.reserveCapacity(track.sizes.count)
        var damaged = 0
        for index in track.sizes.indices {
            let bytes = try container.sample(index, of: track)
            // Nagłówek jest niezbędny; pojedyncza uszkodzona paczka staje się luką, którą uzupełnia AttitudeTrack.
            if index == 0 { readHeader(try ProtoMessage(bytes[...])) }
            if let message = try? ProtoMessage(bytes[...]) {
                frames.append(Self.readFrame(message))
            } else {
                damaged += 1
                frames.append(TelemetryFrame(timestamp: 0, counter: 0, attitudes: []))
            }
        }
        guard damaged * 10 <= frames.count else { throw ClipError.damaged(.telemetry) }
        guard frames.contains(where: { !$0.attitudes.isEmpty }) else { throw ClipError.noTelemetry }
        guard let video = container.tracks.first(where: { $0.handler == "vide" }), video.timescale > 0 else {
            throw ClipError.damaged(.noVideo)
        }
        videoTimes = video.times.map { Double($0) / Double(video.timescale) }
        guard abs(videoTimes.count - frames.count) <= 2, frames.count > 1 else {
            throw ClipError.damaged(.telemetryMismatch)
        }
        if !frameRate.isFinite || !(10...1000).contains(frameRate) { frameRate = Self.rate(videoTimes) }
        guard (16...16384).contains(width), (16...16384).contains(height), (10...1000).contains(frameRate),
              (100...20000).contains(attitudeRate), (0..<0.1).contains(readoutTime) else {
            throw ClipError.damaged(.camera)
        }
        hasLens = focalLength > 50 && focalLength < 20000 && distortion.count == 4 && distortion.allSatisfy { abs($0) < 10 }
        let period = 1 / frameRate
        frames[0].captureTime = frames[0].timestamp
        var lost = 0.0
        for i in 1..<frames.count {
            // Znaczniki muszą rosnąć; cofnięcie to uszkodzona klatka, a nie nowa oś czasu.
            var interval = frames[i].timestamp + lost - frames[i - 1].timestamp
            if !(interval >= 0 && interval < 10) { interval = period; lost = 0 }
            let skipped = frames[i].counter - frames[i - 1].counter - 1
            // Na końcu nagrania licznik przeskakuje o paczkę, a znacznik nie: próbki są o tyle późniejsze.
            if (1...5).contains(skipped), interval < 1.5 * period { interval += Double(skipped) * period; lost += Double(skipped) * period }
            frames[i].captureTime = frames[i - 1].captureTime + (interval > 0.25 * period && skipped <= 0 ? interval : period)
            frames[i].timestamp = frames[i - 1].timestamp + interval
        }
    }

    /// Klip bez telemetrii: zegarem ruchu są czasy klatek wideo.
    public init(videoTimes: [Double], width: Int, height: Int) throws {
        guard videoTimes.count > 30, (16...16384).contains(width), (16...16384).contains(height) else {
            throw ClipError.damaged(.tooShort)
        }
        (self.videoTimes, self.width, self.height) = (videoTimes, width, height)
        frameRate = Self.rate(videoTimes)
        guard (10...1000).contains(frameRate) else { throw ClipError.damaged(.structure) }
        (hasSensor, hasLens) = (false, false)
        frames = videoTimes.enumerated().map { TelemetryFrame(timestamp: $1, captureTime: $1, counter: Int64($0), attitudes: []) }
    }

    /// Sam nagłówek: model, rozdzielczość i klatkaż bez czytania całego klipu.
    public init?(headerOf container: MP4Container) {
        guard let track = container.tracks.first(where: { $0.format == "djmd" }), !track.sizes.isEmpty,
              let bytes = try? container.sample(0, of: track), let message = try? ProtoMessage(bytes[...]) else { return nil }
        readHeader(message)
        guard (16...16384).contains(width), (16...16384).contains(height), (10...1000).contains(frameRate) else { return nil }
    }

    private static func rate(_ times: [Double]) -> Double {
        guard let first = times.first, let last = times.last, last > first else { return 0 }
        return Double(times.count - 1) / (last - first)
    }

    public var camera: CameraModel { CameraModel(telemetryName: model) }

    /// Profil użyty do analizy; jego pochodzenie widać w `origin`.
    public var profile: CameraProfile {
        CameraProfile(model: camera, width: width, height: height, focal: focalLength, distortion: distortion,
                      readoutTime: readoutTime, origin: hasLens ? .file : .image)
    }

    public mutating func use(_ profile: CameraProfile) {
        (focalLength, distortion) = (profile.scaled(toWidth: width), profile.distortion)
        if profile.readoutTime > 0 { readoutTime = profile.readoutTime }
    }

    public func frameIndex(at time: Double) -> Int {
        var low = 0, high = videoTimes.count
        while low < high {
            let middle = (low + high) / 2
            if videoTimes[middle] < time - 0.25 / frameRate { low = middle + 1 } else { high = middle }
        }
        return min(low, videoTimes.count - 1)
    }

    private mutating func readHeader(_ message: ProtoMessage) {
        unitSerial = message.value(1, 1, 5)?.text ?? ""
        firmware = message.value(1, 1, 6)?.text ?? ""
        model = message.value(1, 1, 10)?.text ?? ""
        distortion = message.value(1, 3, 1)?.floats ?? []
        readoutTime = Double(message.value(1, 4, 1)?.integer ?? 0) * 1e-9
        focalLength = message.value(1, 8, 1)?.float ?? 0
        attitudeRate = Double(message.value(1, 10, 1)?.integer ?? 0)
        frameRate = message.value(1, 11, 1)?.float ?? 0
        moduleSerial = message.value(2, 2, 3, 1)?.text ?? ""
        width = Int(message.value(2, 3, 1)?.integer ?? 0)
        height = Int(message.value(2, 3, 2)?.integer ?? 0)
    }

    private static func readFrame(_ message: ProtoMessage) -> TelemetryFrame {
        var frame = TelemetryFrame(timestamp: 0, counter: 0, attitudes: [])
        guard let data = message.value(3, 3, 2)?.data, let imu = try? ProtoMessage(data) else { return frame }
        frame.timestamp = Double(imu.value(1)?.integer ?? 0) * 1e-6
        frame.counter = imu.value(2)?.integer ?? 0
        for field in imu.fields where field.number == 3 {
            guard let raw = field.value.data, let q = try? ProtoMessage(raw) else { continue }
            let attitude = Quaternion(w: q.value(1)?.float ?? 0, x: q.value(2)?.float ?? 0,
                                      y: q.value(3)?.float ?? 0, z: q.value(4)?.float ?? 0)
            let norm = attitude.norm
            guard norm.isFinite, abs(norm - 1) < 0.05 else { continue }
            frame.attitudes.append(attitude)
        }
        return frame
    }
}
