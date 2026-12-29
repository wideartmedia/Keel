// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore
import KeelFixtures
import KeelNative
import KeelTestMovie
import KeelWindows
import XCTest

/// Cała droga pliku na Windows: Media Foundation, Direct3D 11, eksport i sprzątanie. Na maszynie bez karty graficznej liczy sterownik WARP.
final class EngineTests: XCTestCase {
    nonisolated(unsafe) private static var clip = URL(fileURLWithPath: "")
    nonisolated(unsafe) private static var analysis: ClipAnalysis?
    nonisolated(unsafe) private static var folder = URL(fileURLWithPath: "")
    private static let flight = SyntheticFlight()

    /// KEEL_TEST_CLIP zostawia film dla testu interfejsu.
    override class func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("keel-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        WorkDirectory.root = folder.appendingPathComponent("Temp", isDirectory: true)
        clip = ProcessInfo.processInfo.environment["KEEL_TEST_CLIP"].map { URL(fileURLWithPath: $0) } ?? folder.appendingPathComponent("clip.mp4")
        let scenery = Scenery(flight)
        let status = kt_movie(clip.path, Int32(flight.width), Int32(flight.height), flight.frameRate, Int32(flight.frameCount), { frame, pixels, context in
            Unmanaged<Scenery>.fromOpaque(context!).takeUnretainedValue().draw(Int(frame), pixels!)
        }, Unmanaged.passUnretained(scenery).toOpaque())
        XCTAssertEqual(status, 0, "movie encoder: \(String(UInt32(bitPattern: status), radix: 16))")
        XCTAssertNoThrow(try MovieFile.addTelemetry(flight, to: clip))
    }

    override class func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func analyzed() throws -> ClipAnalysis {
        if let ready = Self.analysis { return ready }
        let result = try ClipAnalysis.run(url: Self.clip)
        Self.analysis = result
        return result
    }

    private func output(_ name: String) -> URL { Self.folder.appendingPathComponent(name) }

    private func leftovers() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: WorkDirectory.root.path)) ?? []).count }

    /// Klatki luminancji w podanych chwilach.
    private func luma(_ url: URL, _ frames: Range<Int>, _ width: Int, _ height: Int) throws -> [[UInt8]] {
        let reader = try VideoReader(url, device: Device()), half = 0.5 / Self.flight.frameRate
        try reader.seek(Double(frames.lowerBound) / Self.flight.frameRate)
        var result: [[UInt8]] = []
        while result.count < frames.count, let time = try reader.next() {
            if time > Double(frames.lowerBound) / Self.flight.frameRate - half { result.append(try reader.frame().luma(width, height)) }
        }
        return result
    }

    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(max(a.count, 1))
    }

    func testDecodedFrameMatchesScene() throws {
        let (width, height) = (Self.flight.width, Self.flight.height)
        var drawn = [UInt8](repeating: 0, count: width * height * 3 / 2)
        Scenery(Self.flight).draw(60, &drawn)
        let expected = drawn[0..<width * height].map { UInt8(min(max((Double($0) - 16) * 255 / 219, 0), 255)) }
        let decoded = try luma(Self.clip, 60..<61, width, height)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertLessThan(difference(expected, decoded[0]), 4)
    }

    func testAnalysisMatchesFlight() throws {
        let a = try analyzed()
        XCTAssertEqual(a.clip.videoTimes.count, Self.flight.frameCount)
        XCTAssertTrue(a.usesSensor && a.sync.isReliable)
        XCTAssertEqual(a.sync.offset, Self.flight.offset, accuracy: 0.0008)
        XCTAssertEqual(a.revision, .new)
        XCTAssertLessThan(a.plan(StabilizationSettings()).report.maxCrop, 0.3)
        // Sam obraz musi dać podobny ruch jak żyroskop.
        let vision = try ClipAnalysis.run(url: Self.clip, visionOnly: true)
        XCTAssertFalse(vision.usesSensor)
        XCTAssertGreaterThan(vision.plan(StabilizationSettings()).report.meanCrop, 0.001)
    }

    /// Wyłączona stabilizacja i korekcja obiektywu oddają obraz źródłowy, co sprawdza shader, odczyt z GPU i koder.
    func testUntouchedExportKeepsImage() throws {
        let a = try analyzed(), target = output("same.mp4")
        var none = StabilizationSettings()
        (none.intensity, none.lensEnabled) = (0, false)
        var options = ExportSettings(.social)
        options.frames = 100..<130
        try Exporter.export(a, plan: a.plan(none), settings: options, to: target)
        let (width, height) = (Self.flight.width, Self.flight.height)
        let result = try luma(target, 0..<30, width, height)
        XCTAssertEqual(result.count, 30)
        XCTAssertLessThan(difference(try luma(Self.clip, 110..<111, width, height)[0], result[10]), 5)
        XCTAssertEqual(leftovers(), 0)
    }

    /// Drgania klatka do klatki muszą po eksporcie wyraźnie zmaleć.
    func testExportStabilizes() throws {
        let a = try analyzed(), target = output("steady.mp4")
        var options = ExportSettings(.social)
        options.frames = 80..<160
        var reported = 0.0
        try Exporter.export(a, plan: a.plan(StabilizationSettings()), settings: options, to: target) { reported = $0 }
        XCTAssertEqual(reported, 1)
        let before = try shake(Self.clip, 80..<160), after = try shake(target, 0..<80)
        print("shake before \(before), after \(after) px")
        XCTAssertGreaterThan(before, 1)
        XCTAssertLessThan(after, before * 0.35)
        // Drugi eksport nie może zastąpić istniejącego pliku ani źródła.
        XCTAssertThrowsError(try Exporter.export(a, plan: a.plan(StabilizationSettings()), settings: options, to: target))
        XCTAssertThrowsError(try Exporter.export(a, plan: a.plan(StabilizationSettings()), settings: options, to: Self.clip)) {
            XCTAssertEqual($0 as? EngineError, .cannotReplaceSource)
        }
        XCTAssertEqual(leftovers(), 0)
    }

    /// Średnia zmiana prędkości ruchu obrazu między kolejnymi klatkami [px przy szerokości 720].
    private func shake(_ url: URL, _ frames: Range<Int>) throws -> Double {
        let (width, height) = (720, 540)
        let images = try luma(url, frames, width, height).map { bytes in
            bytes.withUnsafeBufferPointer { Pyramid(luma: $0.baseAddress!, stride: width, width: width, height: height, count: 4) }
        }
        let motion = zip(images, images.dropFirst()).map { a, b -> SIMD2<Float> in
            let moves = FeatureTracker.corners(a, cell: 56).compactMap { p in FeatureTracker.track(p, from: a, to: b).map { $0 - p } }
            guard !moves.isEmpty else { return SIMD2() }
            return SIMD2(moves.map(\.x).sorted()[moves.count / 2], moves.map(\.y).sorted()[moves.count / 2])
        }
        let changes = zip(motion, motion.dropFirst()).map { a, b in Double(((b - a) * (b - a)).sum().squareRoot()) }
        return changes.reduce(0, +) / Double(max(changes.count, 1))
    }

    func testComparisonClip() throws {
        let a = try analyzed(), target = output("compare.mp4")
        var options = ExportSettings(.social)
        options.frames = 0..<20
        options.labels = ["BEFORE", "PO KOREKCIE"]
        try Exporter.export(a, plan: a.plan(StabilizationSettings()), settings: options, to: target)
        let info = try VideoReader(target, device: Device()).info
        XCTAssertEqual(Int(info.width), 1440)
        XCTAssertEqual(Int(info.height), 540)
        // Napis przyciemnia róg obrazu i ma jasne litery.
        let image = try luma(target, 5..<6, 1440, 540)[0]
        let label = (20..<36).flatMap { y in image[y * 1440 + 20..<y * 1440 + 80] }
        XCTAssertGreaterThan(label.filter { $0 > 200 }.count, 40)
        XCTAssertGreaterThan(label.filter { $0 < 110 }.count, 200)
    }

    func testCancelledExportLeavesNothing() throws {
        let a = try analyzed(), target = output("cancelled.mp4"), stop = Cancellation()
        XCTAssertThrowsError(try Exporter.export(a, plan: a.plan(StabilizationSettings()), settings: ExportSettings(.social), to: target, stop: stop) { value in
            if value > 0.03 { stop.cancel() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(leftovers(), 0)
    }

    func testWorkDirectoryIsPrivateAndCleaned() throws {
        let own = try WorkDirectory(), start = kn_process_start(kn_process_id())
        XCTAssertGreaterThan(start, 0)
        try Data(count: 5000).write(to: own.url.appendingPathComponent("part.mp4"))
        for name in ["4294967290-5-dead", "\(kn_process_id())-\(start - 1)-reused", "nonsense"] {
            try FileManager.default.createDirectory(at: WorkDirectory.root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        XCTAssertEqual(WorkDirectory.usedBytes, 5000)
        XCTAssertEqual(WorkDirectory.purge(), 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: own.url.path))
        XCTAssertEqual(try accessEntries(own.url), 1)
        XCTAssertEqual(WorkDirectory.purge(own: true), 1)
        XCTAssertEqual(WorkDirectory.usedBytes, 0)
    }

    /// Liczba wpisów na liście dostępu katalogu; jeden to sam bieżący użytkownik.
    private func accessEntries(_ url: URL) throws -> Int {
        let tool = Process(), pipe = Pipe()
        tool.executableURL = URL(fileURLWithPath: "C:\\Windows\\System32\\icacls.exe")
        tool.arguments = [url.path.replacingOccurrences(of: "/", with: "\\")]
        tool.standardOutput = pipe
        try tool.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        tool.waitUntilExit()
        return text.components(separatedBy: ":(").count - 1
    }

    /// Uszkodzony film ma dać błąd albo wynik, ale nigdy nie zatrzymać programu.
    func testDamagedVideoIsRejected() throws {
        let good = [UInt8](try Data(contentsOf: Self.clip)), file = output("damaged.mp4")
        var rejected = 0
        for round in 0..<8 {
            var bytes = good
            switch round % 4 {
            case 0: bytes.removeLast(bytes.count / (round + 2))
            case 1: for i in stride(from: 4000 + round, to: bytes.count, by: 3001) { bytes[i] ^= 0xFF }
            case 2: for i in stride(from: bytes.count - 9000 + round, to: bytes.count, by: 97) { bytes[i] = 0xFF }
            default: bytes = Array(bytes[0..<20000 + round])
            }
            try Data(bytes).write(to: file)
            do {
                let reader = try VideoReader(file, device: Device())
                for _ in 0..<20 { if try reader.next() == nil { break } else { _ = try reader.frame() } }
                _ = try ClipTelemetry(container: MP4Container(url: file))
            } catch { rejected += 1 }
        }
        XCTAssertGreaterThan(rejected, 3)
    }

    func testPreviewDrawsEveryMode() throws {
        let a = try analyzed(), plan = a.plan(StabilizationSettings()), player = try Player()
        defer { player.stop() }
        player.open(Self.clip, a.clip)
        player.seek(90)
        let (width, height) = (960, 540)
        var pixels = [UInt8](repeating: 0, count: width * height * 4), seen: [[UInt8]] = []
        for mode in 0..<5 as Range<UInt32> {
            var view = Player.View()
            view.mode = mode
            var drawn = false
            for _ in 0..<200 where !drawn {
                drawn = try player.render(plan, view, force: true, width: width, height: height, stride: width * 4, to: &pixels)
                if !drawn { Thread.sleep(forTimeInterval: 0.02) }
            }
            XCTAssertTrue(drawn, "mode \(mode)")
            // Tło widoku ma jasność 14, a obraz 4:3 zajmuje środek.
            XCTAssertEqual(Int(pixels[(height / 2 * width + 4) * 4 + 1]), mode == 3 ? Int(pixels[(height / 2 * width + 4) * 4 + 1]) : 14)
            XCTAssertGreaterThan(Int(pixels[(height / 4 * width + width / 2 + 40) * 4 + 1]), 20)
            seen.append(pixels)
        }
        XCTAssertEqual(player.status.frame, 90)
        XCTAssertTrue(seen[0] != seen[1])
        XCTAssertTrue(seen[1] != seen[4])
    }

    /// Koder HEVC zależy od komputera, więc test korzysta z niego tylko wtedy, gdy jest.
    func testHEVCWhenAvailable() throws {
        var decoder: Int32 = 0, encoder: Int32 = 0
        kn_hevc_support(&decoder, &encoder)
        print("graphics: \(try Device().name), HEVC decoder \(decoder), encoder \(encoder)")
        let a = try analyzed(), target = output("hevc.mp4")
        var options = ExportSettings(.original)
        options.frames = 0..<20
        do {
            try Exporter.export(a, plan: a.plan(StabilizationSettings()), settings: options, to: target)
            print("HEVC export works")
            if decoder != 0 { XCTAssertEqual(try luma(target, 0..<20, 720, 540).count, 20) }
        } catch EngineError.noEncoder {
            print("no HEVC encoder on this machine")
        }
        XCTAssertEqual(leftovers(), 0)
    }
}
