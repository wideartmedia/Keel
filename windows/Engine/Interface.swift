// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore
import KeelNative

// Funkcje dla programu z windows/App. Napisy i JSON to UTF-8; tekst zwrócony przez silnik zwalnia keel_free.
// Błędy wracają jako klucze tłumaczeń, dzięki czemu zmieniają się razem z językiem.

struct Problem: Codable {
    var key: String
    var values: [String] = []
    /// Klucz powodu wstawianego jako ostatnia wartość.
    var reason: String?

    init(_ error: Error) {
        switch error {
        case is CancellationError: key = "cancelled"
        case ClipError.unreadable: key = "error.unreadable"
        case ClipError.notMP4: key = "error.notMP4"
        case ClipError.noTelemetry: key = "error.noTelemetry"
        case ClipError.damaged(let what): (key, reason) = ("error.damaged", "damage.\(String(describing: what))")
        case EngineError.noGPU: key = "error.noGPU"
        case EngineError.renderFailed: key = "error.renderFailed"
        case EngineError.noDecoder: key = "error.noDecoder"
        case EngineError.noEncoder: key = "error.noEncoder"
        case EngineError.folderNotWritable: key = "error.folderNotWritable"
        case EngineError.cannotReplaceSource: key = "error.cannotReplaceSource"
        case EngineError.noSpace(let needed): (key, values) = ("error.noSpace", ["\(needed / 1_000_000_000 + 1)"])
        case EngineError.exportFailed(let why): (key, reason) = ("error.exportFailed", "failure.\(why.rawValue)")
        default: (key, values) = ("error.other", [error.localizedDescription])
        }
    }
}

struct ProfileKey: Codable {
    var model: String
    var width: Int
    var height: Int
    var profile: CameraProfile? { CameraProfile.catalog.first { $0.model.rawValue == model && $0.width == width && $0.height == height } }
}

struct SettingsInput: Codable {
    var intensity = 0.5, responsiveness = 0.5, horizonLock = 0.0
    var maxCrop: Double?
    var lensEnabled = true, lensStrength = 1.0
    var profile: ProfileKey?
    var focalScale = 1.0, distortionScale = 1.0, readoutScale = 1.0

    var settings: StabilizationSettings {
        var s = StabilizationSettings()
        (s.intensity, s.responsiveness, s.horizonLock, s.maxCrop) = (intensity, responsiveness, horizonLock, maxCrop)
        (s.lensEnabled, s.lensStrength, s.profile) = (lensEnabled, lensStrength, profile?.profile)
        (s.focalScale, s.distortionScale, s.readoutScale) = (focalScale, distortionScale, readoutScale)
        return s
    }
}

private struct AnalysisInput: Codable {
    var visionOnly = false
    var profile: ProfileKey?
}

private struct ExportInput: Codable {
    var preset: String
    var from: Int?
    var to: Int?
    var labels: [String]?

    var settings: ExportSettings {
        var s = ExportSettings(ExportSettings.Preset(rawValue: preset) ?? .original)
        if let from, let to, from < to { s.frames = from..<to }
        s.labels = labels
        return s
    }
}

private struct ProfileOutput: Codable {
    var model: String, mode: String, origin: String
    var width: Int, height: Int
    var fieldOfView: Double, focal: Double, readout: Double
    var distortion: [Double]

    init(_ p: CameraProfile) {
        (model, mode, origin, width, height) = (p.model.rawValue, p.mode, p.origin.rawValue, p.width, p.height)
        (fieldOfView, focal, readout, distortion) = (p.fieldOfView, p.focal, p.readoutTime, p.distortion)
    }
}

private struct HeaderOutput: Codable {
    var status: String
    var model = "", mode = "", gyro = ""
    var frameRate = 0.0
}

private struct AnalysisOutput: Codable {
    struct Point: Codable { var time: Double, offset: Double, sigma: Double }

    var profile: ProfileOutput
    var camera: String, model: String, firmware: String, moduleSerial: String, unitSerial: String, mode: String
    var width: Int, height: Int, frames: Int, samples: Int
    var frameRate: Double, duration: Double, focal: Double, readout: Double
    var hasSensor: Bool, usesSensor: Bool, faulty: Bool, syncReliable: Bool
    var revision: String
    var pulsesPerMinute: Double, sampleRate: Double, longestGap: Double, removedRotation: Double
    var gaps: Int, windowsRepaired: Int, windowsKept: Int, framesFromImage: Int
    var syncOffset: Double, syncSigma: Double, syncDrift: Double
    var syncPoints: [Point]
    /// Zaznaczone usterki dla każdej osi: kolejne pary początek, koniec.
    var faults: [[Int]]

    init(_ a: ClipAnalysis) {
        let clip = a.clip, start = clip.frames.first?.captureTime ?? 0, statistics = a.rawTrack.statistics
        profile = ProfileOutput(a.profile)
        (camera, model, firmware, moduleSerial, unitSerial) = (clip.camera.rawValue, clip.model, clip.firmware, clip.moduleSerial, clip.unitSerial)
        (mode, width, height, frames) = (CameraProfile.modeName(clip.width, clip.height), clip.width, clip.height, clip.videoTimes.count)
        (frameRate, duration, focal, readout) = (clip.frameRate, a.duration, clip.focalLength, clip.readoutTime)
        (hasSensor, usesSensor, faulty, syncReliable) = (clip.hasSensor, a.usesSensor, a.faults.isFaulty, a.sync.isReliable)
        (revision, pulsesPerMinute, sampleRate) = (a.revision.rawValue, a.faults.pulsesPerMinute, statistics.sampleRate)
        (longestGap, removedRotation, gaps) = (statistics.longestGap, a.fusion.removedRotation, statistics.filledGaps)
        (windowsRepaired, windowsKept, framesFromImage) = (a.fusion.windowsRepaired, a.fusion.windowsKept, a.fusion.framesFromImage)
        // JSON nie zna nieskończoności, a taką niepewność ma synchronizacja bez pomiaru.
        (syncOffset, syncSigma, syncDrift) = (a.sync.offset, a.sync.sigma.isFinite ? a.sync.sigma : 0, a.sync.drift)
        syncPoints = a.sync.points.map { Point(time: $0.time - start, offset: $0.offset, sigma: $0.sigma.isFinite ? $0.sigma : 0) }
        faults = a.faults.windows.map { $0.flatMap { [$0.lowerBound, $0.upperBound] } }
        samples = a.rawTrack.attitudes.count
    }
}

private struct PlanOutput: Codable {
    var meanCrop: Double, maxCrop: Double, limitedFrames: Int
    var fieldOfView: Double, focal: Double
    var distortion: [Double]
}

private struct ExportOutput: Codable {
    /// Koder tego komputera nie przyjął 10 bitów, więc wynik ma 8.
    var depthReduced: Bool
}

private struct SystemOutput: Codable {
    var graphics: String?
    var hevcDecoder: Bool, hevcEncoder: Bool
}

private struct Output<T: Codable>: Codable {
    var value: T?
    var error: Problem?
}

/// Klip po stronie silnika. Wywołania przychodzą z różnych wątków, dlatego stan chroni blokada.
final class ClipSession: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var stop = Cancellation()
    private var result: ClipAnalysis?
    private var rates: (raw: [Vector3], repaired: [Vector3], positions: [Int32])?
    private var current: (plan: StabilizationPlan, order: Int)?

    init(_ url: URL) { self.url = url }

    var analysis: ClipAnalysis? { lock.withLock { result } }
    var plan: StabilizationPlan? { lock.withLock { current?.plan } }
    func cancel() { lock.withLock { stop.cancel() } }

    func analyze(_ visionOnly: Bool, _ profile: CameraProfile?, _ progress: @escaping (ClipAnalysis.Stage, Double) -> Void) throws -> ClipAnalysis {
        let stop = Cancellation()
        lock.withLock { (self.stop, result, rates, current) = (stop, nil, nil, nil) }
        let analysis = try ClipAnalysis.run(url: url, visionOnly: visionOnly, profile: profile, stop: stop, progress: progress)
        let positions = analysis.clip.frames.map { Int32(analysis.rawTrack.index(at: analysis.sync.time($0.captureTime))) }
        let series = (analysis.rawTrack.rates(), analysis.track.rates(), positions)
        try stop.check()
        lock.withLock { (result, rates) = (analysis, series) }
        return analysis
    }

    /// Szybkie i pełne plany liczą się równolegle. Zostaje ten z nowszych ustawień, a przy tych samych pełny.
    func replan(_ settings: StabilizationSettings, around frame: Int?, revision: Int) throws -> StabilizationPlan {
        guard let analysis else { throw EngineError.renderFailed }
        let plan = analysis.plan(settings, around: frame), order = revision * 2 + (frame == nil ? 1 : 0)
        lock.withLock {
            if result != nil, order >= current?.order ?? 0 { current = (plan, order) }
        }
        return plan
    }

    func series(_ axis: Int, repaired: Bool, into buffer: UnsafeMutablePointer<Float>, count: Int) -> Int {
        guard let rates = lock.withLock({ rates }), (0..<3).contains(axis) else { return 0 }
        let source = repaired ? rates.repaired : rates.raw
        for i in 0..<min(count, source.count) { buffer[i] = Float(source[i][axis] * 180 / .pi) }
        return min(count, source.count)
    }

    func positions(into buffer: UnsafeMutablePointer<Int32>, count: Int) -> Int {
        guard let positions = lock.withLock({ rates?.positions }) else { return 0 }
        for i in 0..<min(count, positions.count) { buffer[i] = positions[i] }
        return min(count, positions.count)
    }
}

private typealias Text = UnsafeMutablePointer<CChar>

private func text(_ string: String) -> Text {
    let bytes = Array(string.utf8CString), copy = Text.allocate(capacity: bytes.count)
    copy.initialize(from: bytes, count: bytes.count)
    return copy
}

private func json<T: Codable>(_ value: T) -> Text {
    text((try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}")
}

private func answer<T: Codable>(_ work: () throws -> T) -> Text {
    do { return json(Output(value: try work(), error: nil)) } catch { return json(Output<T>(value: nil, error: Problem(error))) }
}

private func decode<T: Codable>(_ type: T.Type, _ input: UnsafePointer<CChar>) throws -> T {
    try JSONDecoder().decode(type, from: Data(String(cString: input).utf8))
}

private func object<T: AnyObject>(_ type: T.Type, _ handle: UnsafeMutableRawPointer) -> T { Unmanaged<T>.fromOpaque(handle).takeUnretainedValue() }
private func handle(_ object: AnyObject) -> UnsafeMutableRawPointer { Unmanaged.passRetained(object).toOpaque() }

// MARK: Program

@_cdecl("keel_start") public func keelStart(_ temporary: UnsafePointer<CChar>) {
    WorkDirectory.root = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
    WorkDirectory.purge()
}

@_cdecl("keel_free") public func keelFree(_ text: UnsafeMutablePointer<CChar>?) { text?.deallocate() }
@_cdecl("keel_release") public func keelRelease(_ handle: UnsafeMutableRawPointer) { Unmanaged<AnyObject>.fromOpaque(handle).release() }

@_cdecl("keel_system") public func keelSystem() -> UnsafeMutablePointer<CChar> {
    var decoder: Int32 = 0, encoder: Int32 = 0
    kn_hevc_support(&decoder, &encoder)
    return json(SystemOutput(graphics: (try? Device())?.name, hevcDecoder: decoder != 0, hevcEncoder: encoder != 0))
}

@_cdecl("keel_catalog") public func keelCatalog() -> UnsafeMutablePointer<CChar> { json(CameraProfile.catalog.map(ProfileOutput.init)) }
@_cdecl("keel_work_purge") public func keelWorkPurge() -> Int32 { Int32(WorkDirectory.purge(own: true)) }
@_cdecl("keel_work_used") public func keelWorkUsed() -> Int64 { WorkDirectory.usedBytes }

// MARK: Klip

@_cdecl("keel_clip") public func keelClip(_ path: UnsafePointer<CChar>) -> UnsafeMutableRawPointer {
    handle(ClipSession(URL(fileURLWithPath: String(cString: path))))
}

/// Model, tryb i klatkaż, znane od razu po dodaniu pliku.
@_cdecl("keel_clip_header") public func keelClipHeader(_ clip: UnsafeMutableRawPointer) -> UnsafeMutablePointer<CChar> {
    guard let container = try? MP4Container(url: object(ClipSession.self, clip).url) else { return json(HeaderOutput(status: "unreadable")) }
    guard let header = ClipTelemetry(headerOf: container) else { return json(HeaderOutput(status: "noTelemetry")) }
    return json(HeaderOutput(status: "described", model: header.camera.rawValue, mode: CameraProfile.modeName(header.width, header.height),
                             gyro: SensorRevision.fromSerials(module: header.moduleSerial, unit: header.unitSerial).rawValue, frameRate: header.frameRate))
}

/// Miniatura BGRA z pierwszej sekundy filmu; zero oznacza sukces.
@_cdecl("keel_clip_thumbnail") public func keelClipThumbnail(_ clip: UnsafeMutableRawPointer, _ width: Int32, _ height: Int32,
                                                             _ output: UnsafeMutablePointer<UInt8>) -> Int32 {
    do {
        let reader = try VideoReader(object(ClipSession.self, clip).url, device: Device())
        try reader.seek(1)
        guard try reader.next() != nil else { return -1 }
        let bytes = try reader.frame().color(Int(width), Int(height))
        output.update(from: bytes, count: bytes.count)
        return 0
    } catch { return -1 }
}

@_cdecl("keel_clip_analyze") public func keelClipAnalyze(_ clip: UnsafeMutableRawPointer, _ options: UnsafePointer<CChar>,
                                                         _ progress: @escaping @convention(c) (Int32, Double) -> Void) -> UnsafeMutablePointer<CChar> {
    answer {
        let input = try decode(AnalysisInput.self, options)
        return AnalysisOutput(try object(ClipSession.self, clip).analyze(input.visionOnly, input.profile?.profile) { progress($0.rawValue, $1) })
    }
}

@_cdecl("keel_clip_cancel") public func keelClipCancel(_ clip: UnsafeMutableRawPointer) { object(ClipSession.self, clip).cancel() }

/// `around` >= 0 liczy tylko otoczenie klatki, co wystarcza podczas ruchu suwaka. `revision` rośnie z każdą zmianą ustawień.
@_cdecl("keel_clip_plan") public func keelClipPlan(_ clip: UnsafeMutableRawPointer, _ settings: UnsafePointer<CChar>, _ around: Int32,
                                                   _ revision: Int32) -> UnsafeMutablePointer<CChar> {
    answer {
        let session = object(ClipSession.self, clip), input = try decode(SettingsInput.self, settings).settings
        let plan = try session.replan(input, around: around >= 0 ? Int(around) : nil, revision: Int(revision)), report = plan.report
        guard let analysis = session.analysis else { throw EngineError.renderFailed }
        var shown = input.profile ?? analysis.profile
        shown.focal *= input.focalScale
        shown.distortion = shown.distortion.map { $0 * input.distortionScale }
        return PlanOutput(meanCrop: report.meanCrop, maxCrop: report.maxCrop, limitedFrames: report.limitedFrames,
                          fieldOfView: shown.fieldOfView, focal: shown.scaled(toWidth: plan.width), distortion: shown.distortion)
    }
}

@_cdecl("keel_clip_rates") public func keelClipRates(_ clip: UnsafeMutableRawPointer, _ axis: Int32, _ repaired: Int32,
                                                     _ output: UnsafeMutablePointer<Float>, _ count: Int32) -> Int32 {
    Int32(object(ClipSession.self, clip).series(Int(axis), repaired: repaired != 0, into: output, count: Int(count)))
}

/// Numer próbki żyroskopu dla środka każdej klatki.
@_cdecl("keel_clip_positions") public func keelClipPositions(_ clip: UnsafeMutableRawPointer, _ output: UnsafeMutablePointer<Int32>, _ count: Int32) -> Int32 {
    Int32(object(ClipSession.self, clip).positions(into: output, count: Int(count)))
}

// MARK: Podgląd

@_cdecl("keel_player") public func keelPlayer() -> UnsafeMutableRawPointer? { (try? Player()).map(handle) }
@_cdecl("keel_player_stop") public func keelPlayerStop(_ player: UnsafeMutableRawPointer) { object(Player.self, player).stop() }

@_cdecl("keel_player_open") public func keelPlayerOpen(_ player: UnsafeMutableRawPointer, _ clip: UnsafeMutableRawPointer) {
    let session = object(ClipSession.self, clip)
    if let analysis = session.analysis { object(Player.self, player).open(session.url, analysis.clip) }
}

@_cdecl("keel_player_close") public func keelPlayerClose(_ player: UnsafeMutableRawPointer) { object(Player.self, player).close() }
@_cdecl("keel_player_play") public func keelPlayerPlay(_ player: UnsafeMutableRawPointer) { object(Player.self, player).play() }
@_cdecl("keel_player_pause") public func keelPlayerPause(_ player: UnsafeMutableRawPointer) { object(Player.self, player).pause() }
@_cdecl("keel_player_seek") public func keelPlayerSeek(_ player: UnsafeMutableRawPointer, _ frame: Int32) { object(Player.self, player).seek(Int(frame)) }

@_cdecl("keel_player_loop") public func keelPlayerLoop(_ player: UnsafeMutableRawPointer, _ from: Int32, _ to: Int32) {
    object(Player.self, player).setLoop(from >= 0 && to > from ? Int(from)..<Int(to) : nil)
}

/// Położenie obrazów w widoku w pikselach: obraz przed, obraz po i części widoku, w których je widać (po 4 liczby).
@_cdecl("keel_player_layout") public func keelPlayerLayout(_ clip: UnsafeMutableRawPointer, _ view: UnsafePointer<Double>, _ width: Double, _ height: Double,
                                                           _ output: UnsafeMutablePointer<Double>) {
    guard let plan = object(ClipSession.self, clip).plan else { return }
    let layout = PreviewLayout(sideBySide: view[0] == 3, view: SIMD2(width, height), image: SIMD2(Double(plan.width), Double(plan.height)),
                               gap: 8 * view[5], magnification: view[2], focus: SIMD2(view[3], view[4]))
    for (n, box) in [layout.before, layout.after, layout.beforeCell, layout.afterCell].enumerated() {
        for (i, value) in [box.x, box.y, box.width, box.height].enumerated() { output[n * 4 + i] = value }
    }
}

/// Bieżąca klatka; `flags`: 1 odtwarzanie, 2 błąd dekodowania.
@_cdecl("keel_player_status") public func keelPlayerStatus(_ player: UnsafeMutableRawPointer, _ flags: UnsafeMutablePointer<Int32>) -> Int32 {
    let status = object(Player.self, player).status
    flags.pointee = (status.playing ? 1 : 0) | (status.failed ? 2 : 0)
    return Int32(status.frame)
}

/// `view`: tryb, linia podziału, powiększenie, środek x i y, piksele na punkt. Zwraca 1 dla nowego obrazu, 0 bez zmian, -1 przy błędzie.
@_cdecl("keel_player_render") public func keelPlayerRender(_ player: UnsafeMutableRawPointer, _ clip: UnsafeMutableRawPointer, _ view: UnsafePointer<Double>,
                                                           _ force: Int32, _ width: Int32, _ height: Int32, _ stride: Int32,
                                                           _ output: UnsafeMutablePointer<UInt8>) -> Int32 {
    var options = Player.View()
    (options.mode, options.divider, options.magnification) = (UInt32(max(view[0], 0)), view[1], view[2])
    (options.focus, options.pixelsPerPoint) = (SIMD2(view[3], view[4]), view[5])
    let plan = object(ClipSession.self, clip).plan
    do {
        return try object(Player.self, player).render(plan, options, force: force != 0, width: Int(width), height: Int(height), stride: Int(stride), to: output) ? 1 : 0
    } catch { return -1 }
}

// MARK: Eksport

@_cdecl("keel_export_control") public func keelExportControl() -> UnsafeMutableRawPointer { handle(Cancellation()) }
@_cdecl("keel_export_pause") public func keelExportPause(_ control: UnsafeMutableRawPointer, _ paused: Int32) { object(Cancellation.self, control).isPaused = paused != 0 }
@_cdecl("keel_export_cancel") public func keelExportCancel(_ control: UnsafeMutableRawPointer) { object(Cancellation.self, control).cancel() }

@_cdecl("keel_export_size") public func keelExportSize(_ clip: UnsafeMutableRawPointer, _ options: UnsafePointer<CChar>) -> Int64 {
    guard let analysis = object(ClipSession.self, clip).analysis, let input = try? decode(ExportInput.self, options) else { return 0 }
    return Exporter.expectedBytes(analysis, input.settings)
}

@_cdecl("keel_export") public func keelExport(_ clip: UnsafeMutableRawPointer, _ settings: UnsafePointer<CChar>, _ options: UnsafePointer<CChar>,
                                              _ destination: UnsafePointer<CChar>, _ control: UnsafeMutableRawPointer,
                                              _ progress: @escaping @convention(c) (Int32, Double) -> Void) -> UnsafeMutablePointer<CChar> {
    answer {
        guard let analysis = object(ClipSession.self, clip).analysis else { throw EngineError.exportFailed(.start) }
        let input = try decode(SettingsInput.self, settings).settings, export = try decode(ExportInput.self, options).settings
        return ExportOutput(depthReduced: try Exporter.export(analysis, plan: analysis.plan(input), settings: export,
                                                              to: URL(fileURLWithPath: String(cString: destination)),
                                                              stop: object(Cancellation.self, control)) { progress(0, $0) })
    }
}
