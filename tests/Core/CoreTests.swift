// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore
import KeelFixtures
import XCTest

final class CoreTests: XCTestCase {
    private var file = URL(fileURLWithPath: "")

    override func setUpWithError() throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("keel-\(UUID().uuidString).mp4")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: file) }

    private func open(_ flight: SyntheticFlight) throws -> ClipTelemetry {
        try Data(MovieFile.placeholder(flight)).write(to: file)
        return try ClipTelemetry(container: MP4Container(url: file))
    }

    private func matches(_ flight: SyntheticFlight, _ clip: ClipTelemetry) -> [FrameMatches] {
        let lens = flight.lens, height = Double(flight.height)
        func time(_ frame: Int, _ y: Double) -> Double {
            Double(frame) / flight.frameRate + flight.offset + flight.readout * ((y + 0.5) / height - 0.5)
        }
        return (0..<flight.frameCount - 1).map { n in
            var found = FrameMatches(frame: n, from: [], to: [], fromRow: [], toRow: [], pixel: 3 / lens.focal)
            for y in stride(from: 40.0, to: height, by: 80) { for x in stride(from: 40.0, to: Double(flight.width), by: 80) {
                let ray = lens.ray(SIMD2(x, y)), world = flight.camera(at: time(n, y)).rotate(ray)
                var row = y
                var hit: SIMD2<Double>?
                for _ in 0..<4 {
                    hit = lens.project(flight.camera(at: time(n + 1, row)).inverse.rotate(world))
                    row = hit?.y ?? row
                }
                guard let hit, hit.x > 0, hit.y > 0, hit.x < Double(flight.width - 1), hit.y < height - 1 else { continue }
                found.from.append(ray)
                found.to.append(lens.ray(hit))
                found.fromRow.append((y + 0.5) / height)
                found.toRow.append((hit.y + 0.5) / height)
            } }
            return found
        }
    }

    /// Największy obrót między klatkami wbrew prawdziwemu ruchowi [°].
    private func worstError(_ track: AttitudeTrack, _ flight: SyntheticFlight, _ clip: ClipTelemetry) -> Double {
        let real = (0..<flight.frameCount).map { flight.camera(at: Double($0) / flight.frameRate) }
        let seen = clip.frames.map { track.attitude(at: $0.captureTime) * SyncResult.nominalMount.inverse }
        return (1..<flight.frameCount - 1).map { i in
            length(((seen[i - 1].inverse * seen[i]).inverse * (real[i - 1].inverse * real[i])).rotationVector) * 180 / .pi
        }.max() ?? .infinity
    }

    func testTelemetryIsReadBack() throws {
        let flight = SyntheticFlight(), clip = try open(flight)
        XCTAssertEqual(clip.width, flight.width)
        XCTAssertEqual(clip.frames.count, flight.frameCount)
        XCTAssertEqual(clip.frameRate, flight.frameRate, accuracy: 1e-6)
        XCTAssertEqual(clip.readoutTime, flight.readout, accuracy: 1e-9)
        XCTAssertEqual(clip.camera, .pro)
        XCTAssertTrue(clip.hasSensor && clip.hasLens)
        XCTAssertEqual(SensorRevision.fromSerials(module: clip.moduleSerial, unit: clip.unitSerial), .new)
        XCTAssertLessThan(worstError(try AttitudeTrack(clip), flight, clip), 0.02)
    }

    func testOldGyroIsRecognized() throws {
        var flight = SyntheticFlight()
        flight.serial = "1581N6TEST0001"
        let clip = try open(flight)
        XCTAssertEqual(SensorRevision.fromSerials(module: clip.moduleSerial, unit: clip.unitSerial), .old)
    }

    func testSyncFindsOffset() throws {
        let flight = SyntheticFlight(), clip = try open(flight), track = try AttitudeTrack(clip)
        let faults = SensorRepair.findFaults(track, profile: .forRevision(.new))
        let all = matches(flight, clip)
        let windows = AutoSync.chooseWindows(clip: clip, track: track, faults: faults)
        XCTAssertFalse(windows.isEmpty)
        let sync = AutoSync.solve(clip: clip, track: track, windows: windows.map { w in all.filter { w.contains($0.frame) } })
        XCTAssertTrue(sync.isReliable)
        XCTAssertEqual(sync.offset, flight.offset, accuracy: 0.0008)
    }

    /// Fałszywe impulsy nowego żyroskopu mają zniknąć, a prawdziwy ruch zostać.
    func testGlitchesAreRepaired() throws {
        var flight = SyntheticFlight()
        flight.pulses = stride(from: 0.4, to: 4.6, by: 0.31).map { ($0, 0.015) }
        let clip = try open(flight), raw = try AttitudeTrack(clip), profile = RepairProfile.forRevision(.new)
        let faults = SensorRepair.findFaults(raw, profile: profile)
        XCTAssertTrue(faults.isFaulty)
        var sync = SyncResult()
        sync.offset = flight.offset
        let (track, report) = MotionFusion.fuse(clip: clip, track: raw, faults: faults, profile: profile, sync: sync, matches: matches(flight, clip))
        XCTAssertGreaterThan(report.windowsRepaired, 5)
        XCTAssertGreaterThan(worstError(raw, flight, clip), 0.7)
        XCTAssertLessThan(worstError(track, flight, clip), 0.3)
    }

    func testPlanKeepsImageInside() throws {
        let flight = SyntheticFlight(), clip = try open(flight), track = try AttitudeTrack(clip)
        var settings = StabilizationSettings()
        let plan = StabilizationPlan(clip: clip, track: track, sync: SyncResult(), settings: settings)
        XCTAssertGreaterThan(plan.report.meanCrop, 0.001)
        XCTAssertLessThan(plan.report.maxCrop, 0.26)
        for frame in stride(from: 0, to: flight.frameCount, by: 10) {
            for point in plan.outline(frame: frame) {
                XCTAssertTrue((-0.002...1.002).contains(point.x) && (-0.002...1.002).contains(point.y))
            }
        }
        // Zero stabilizacji i wyłączona korekcja obiektywu oddają oryginał.
        (settings.intensity, settings.lensEnabled) = (0, false)
        let original = StabilizationPlan(clip: clip, track: track, sync: SyncResult(), settings: settings)
        XCTAssertEqual(original.warp(20).zoom, 1)
        XCTAssertTrue(original.warp(20).rows.allSatisfy { $0 == Quaternion() })
    }

    func testDamagedFilesGiveErrors() throws {
        var flight = SyntheticFlight()
        flight.frameCount = 60
        let good = MovieFile.placeholder(flight)
        var random = Generator(state: 7)
        var rejected = 0
        for round in 0..<200 {
            var bytes = good
            switch round % 5 {
            case 0: bytes.removeLast(Int.random(in: 1..<bytes.count, using: &random))
            case 1: for _ in 0..<40 { bytes[Int.random(in: 0..<bytes.count, using: &random)] = .random(in: 0...255, using: &random) }
            case 2:
                // Nagłówek leży na końcu, więc tu trafiają rozmiary i liczniki tablic.
                for _ in 0..<12 { bytes[Int.random(in: bytes.count - 3000..<bytes.count, using: &random)] = .random(in: 0...255, using: &random) }
            case 3:
                let at = Int.random(in: 0..<bytes.count - 64, using: &random)
                for i in at..<at + 64 { bytes[i] = 0xFF }
            default: bytes.removeSubrange(Int.random(in: 0..<bytes.count / 2, using: &random)..<bytes.count / 2 + 100)
            }
            try Data(bytes).write(to: file)
            do {
                let clip = try ClipTelemetry(container: MP4Container(url: file))
                let track = try AttitudeTrack(clip)
                _ = SensorRepair.findFaults(track, profile: .forRevision(.new))
            } catch is ClipError {
                rejected += 1
            }
        }
        XCTAssertGreaterThan(rejected, 70)
        for bytes in [[], [0, 0, 0, 8], Array("not a movie at all".utf8)] as [[UInt8]] {
            try Data(bytes).write(to: file)
            XCTAssertThrowsError(try MP4Container(url: file)) { XCTAssertTrue($0 is ClipError) }
        }
    }
}

/// Powtarzalne liczby losowe, żeby nieudany przypadek dało się odtworzyć.
private struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (state ^ state >> 29) &* 0xBF58476D1CE4E5B9
    }
}
