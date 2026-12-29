// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AppKit
import KeelCore
import KeelEngine
import Observation
import UniformTypeIdentifiers

/// Stopień stabilizacji wybierany jednym kliknięciem.
enum Degree: Double, CaseIterable {
    case off = 0, light = 0.25, standard = 0.5, strongest = 1

    @MainActor var title: String {
        switch self {
        case .off: return tr("degree.off")
        case .light: return tr("degree.light")
        case .standard: return tr("degree.standard")
        case .strongest: return tr("degree.strongest")
        }
    }
}

@MainActor @Observable
final class Session {
    enum Stage: Int, CaseIterable, Identifiable {
        case load = 1, stabilize, compare, export
        var id: Int { rawValue }
        @MainActor var title: String { tr("stage.\(String(describing: self))") }
    }

    enum Comparison: Hashable, CaseIterable {
        case split, sideBySide, toggle, crop
        @MainActor var title: String { tr("compare.\(String(describing: self))") }
        @MainActor var hint: String { tr("compare.\(String(describing: self)).hint") }
    }

    enum Scope: Hashable { case active, chosen, all }

    let player = ClipPlayer()
    let exports = ExportQueue()
    private(set) var clips: [Clip] = []
    private(set) var active: Clip?
    var problem: Message?

    var stage = Stage.load { didSet { showsOriginal = false } }
    var comparison = Comparison.split
    var divider = 0.5
    var showsOriginal = false
    var showsDiagnostics = false
    var showsQuickSettings = false
    /// Podgląd piksel w piksel i punkt obrazu na jego środku.
    var isMagnified = false
    var focus = CGPoint(x: 0.5, y: 0.5)

    var scope = Scope.active
    var preset = ExportSettings.Preset.original
    var folder: URL?
    var keepsLocation = false

    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var working: Clip?
    @ObservationIgnored private var quickPlan: Task<Void, Never>?
    @ObservationIgnored private var fullPlan: Task<Void, Never>?

    var analysis: ClipAnalysis? { active?.analysis }

    var settings: StabilizationSettings {
        get { active?.settings ?? StabilizationSettings() }
        set {
            guard let active, active.settings != newValue else { return }
            active.settings = newValue
            replan()
        }
    }

    var previewMode: PreviewMode {
        switch stage {
        case .load: return .before
        case .stabilize, .export: return .after
        case .compare:
            switch comparison {
            case .split: return .split
            case .sideBySide: return .sideBySide
            case .crop: return .crop
            case .toggle: return showsOriginal ? .before : .after
            }
        }
    }

    var canMagnify: Bool { stage != .compare || comparison != .crop }

    // MARK: Kolejka klipów

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = true
        panel.message = tr("panel.open.message")
        panel.prompt = tr("panel.open.button")
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func add(_ urls: [URL]) {
        let known = Set(clips.map(\.url.standardizedFileURL))
        let fresh = urls.filter { $0.isFileURL && ["mp4", "mov"].contains($0.pathExtension.lowercased()) && !known.contains($0.standardizedFileURL) }
        guard !fresh.isEmpty else {
            if !urls.contains(where: { known.contains($0.standardizedFileURL) }) { problem = Message("error.wrongType") }
            return
        }
        let added = fresh.map(Clip.init)
        clips += added
        if active == nil { activate(added[0]) }
        pump()
    }

    func activate(_ clip: Clip) {
        guard clip !== active else { return }
        [quickPlan, fullPlan].forEach { $0?.cancel() }
        (quickPlan, fullPlan) = (nil, nil)
        player.close()
        (active, showsOriginal, focus) = (clip, false, CGPoint(x: 0.5, y: 0.5))
        show()
        pump()
    }

    func remove(_ clip: Clip) {
        guard !exports.isRunning, let index = clips.firstIndex(where: { $0 === clip }) else { return }
        clips.remove(at: index)
        if working === clip { worker?.cancel() }
        if active === clip {
            player.close()
            active = nil
            if clips.isEmpty { stage = .load } else { activate(clips[min(index, clips.count - 1)]) }
        }
        clip.release()
    }

    /// Ponowna analiza po zmianie, od której zależy pomiar ruchu.
    func analyzeAgain(_ clip: Clip) {
        if working === clip { worker?.cancel() }
        if clip === active { player.close() }
        (clip.state, clip.plan, clip.planned, clip.report, clip.rates) = (.waiting, nil, nil, nil, nil)
        pump()
    }

    /// Bieżący klip ma pierwszeństwo, reszta kolejki idzie w tle po jednym, bo analiza zajmuje cały dekoder.
    private func pump() {
        guard worker == nil else { return }
        guard let clip = active.flatMap({ $0.isWaiting ? $0 : nil }) ?? clips.first(where: \.isWaiting) else { return }
        working = clip
        worker = Task {
            await analyze(clip)
            (worker, working) = (nil, nil)
            pump()
        }
    }

    private func analyze(_ clip: Clip) async {
        clip.state = .analyzing(step: .telemetry, fraction: 0)
        let awake = Self.keepAwake(tr("activity.analysis"))
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let url = clip.url, vision = clip.visionOnly, profile = clip.settings.profile
        do {
            let result = try await Task.runDetached { [self] in
                try await ClipAnalysis.run(url: url, visionOnly: vision, profile: vision ? profile : nil) { step, fraction in
                    Task { @MainActor in self.report(clip, step, fraction) }
                }
            }
            let settings = clip.settings
            let plan = await Task.runDetached { result.plan(settings) }
            let rates = await Task.runDetached { RateSeries(result) }
            try Task.checkCancellation()
            (clip.plan, clip.report, clip.planned, clip.rates) = (plan, plan.report, settings, rates)
            clip.state = .ready(result)
            if clip === active {
                show()
                if stage == .load, clips.first === clip { stage = .stabilize }
            }
        } catch {
            // Anulowany klip mógł już wrócić do kolejki.
            if !Task.isCancelled { clip.state = .failed(Message(error)) }
        }
    }

    private func report(_ clip: Clip, _ step: ClipAnalysis.Stage, _ fraction: Double) {
        guard case .analyzing(_, let last) = clip.state else { return }
        // Orientacyjny udział etapów w czasie całej analizy.
        let part: (start: Double, share: Double) = switch step {
        case .telemetry: (0, 0.05)
        case .sync: (0.05, 0.3)
        case .repair: (0.35, 0.65)
        case .vision: (0.05, 0.95)
        }
        clip.state = .analyzing(step: step, fraction: max(last, part.start + part.share * fraction))
    }

    private func show() {
        guard let active, let analysis = active.analysis else { return }
        player.load(active.url, analysis.clip, loop: active.marks)
        if active.planned != active.settings { replan() }
    }

    // MARK: Stabilizacja

    /// Ruch suwaka od razu przelicza otoczenie bieżącej klatki, a po chwili spokoju cały klip.
    private func replan() {
        guard let clip = active, let analysis = clip.analysis else { return }
        fullPlan?.cancel()
        fullPlan = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let wanted = clip.settings
            let plan = await Task.runDetached { analysis.plan(wanted) }
            guard !Task.isCancelled, clip.settings == wanted, clip.analysis?.url == analysis.url else { return }
            (clip.plan, clip.report, clip.planned) = (plan, plan.report, wanted)
        }
        guard quickPlan == nil else { return }
        quickPlan = Task {
            var shown: StabilizationSettings?
            while !Task.isCancelled, clip.settings != shown, clip.settings != clip.planned {
                let wanted = clip.settings, frame = player.frame
                let plan = await Task.runDetached { analysis.plan(wanted, around: frame) }
                guard !Task.isCancelled else { return }
                if clip.planned != clip.settings { clip.plan = plan }
                shown = wanted
            }
            if !Task.isCancelled { quickPlan = nil }
        }
    }

    /// Kopiuje wygląd; naprawa żyroskopu, synchronizacja i ręczne poprawki obiektywu zostają przy swoich klipach.
    func applyToAll() {
        guard let active else { return }
        let source = active.settings
        for clip in clips where clip !== active {
            var next = source
            (next.focalScale, next.distortionScale, next.readoutScale) = (clip.settings.focalScale, clip.settings.distortionScale, clip.settings.readoutScale)
            // Ręczny profil pasuje tylko do nagrań z tej samej kamery i w tym samym trybie.
            let same = clip.analysis.map { a in analysis.map { $0.clip.model == a.clip.model && $0.clip.width == a.clip.width && $0.clip.height == a.clip.height } ?? false } ?? false
            if !same { next.profile = clip.settings.profile }
            clip.settings = next
        }
    }

    func choose(_ profile: CameraProfile?) {
        guard let active else { return }
        settings.profile = profile
        // Bez żyroskopu od ogniskowej zależy sam pomiar ruchu.
        if let analysis = active.analysis, !analysis.usesSensor, active.visionOnly || profile != nil {
            active.visionOnly = true
            analyzeAgain(active)
        }
    }

    // MARK: Zakres In/Out

    func mark(start: Bool) {
        guard let active, player.count > 1 else { return }
        var range = active.marks ?? 0..<player.count
        if start { range = player.frame..<max(range.upperBound, player.frame + 2)
        } else { range = min(range.lowerBound, max(player.frame - 1, 0))..<player.frame + 1 }
        if range.upperBound > player.count { range = max(player.count - 2, 0)..<player.count }
        active.marks = range
        player.loop = range
    }

    func clearMarks() {
        active?.marks = nil
        player.loop = nil
    }

    // MARK: Eksport

    var exportSettings: ExportSettings {
        var settings = ExportSettings(preset)
        settings.keepLocation = keepsLocation
        return settings
    }

    func targets(_ scope: Scope) -> [Clip] {
        switch scope {
        case .active: return active.map { $0.analysis == nil ? [] : [$0] } ?? []
        case .chosen: return clips.filter { $0.isChosen && $0.analysis != nil }
        case .all: return clips.filter { $0.analysis != nil }
        }
    }

    var expectedSize: Int64 { targets(scope).compactMap(\.analysis).reduce(0) { $0 + Exporter.expectedBytes($1, exportSettings) } }

    func chooseFolder() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.directoryURL = folder ?? active?.url.deletingLastPathComponent()
        panel.message = tr("panel.folder.message")
        panel.prompt = tr("panel.folder.button")
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }

    func export() { start(targets(scope), exportSettings) }

    /// Krótki film z obrazem przed i po: zakres In/Out, a bez niego 10 s od bieżącej klatki.
    func exportComparison() {
        guard let active, let clip = active.analysis?.clip else { return }
        var options = ExportSettings(.social)
        options.comparison = true
        options.labels = [tr("label.before"), tr("label.after")]
        let length = Int(10 * clip.frameRate), first = max(min(player.frame, clip.videoTimes.count - length), 0)
        options.frames = active.marks ?? first..<min(first + length, clip.videoTimes.count)
        start([active], options)
    }

    private func start(_ clips: [Clip], _ options: ExportSettings) {
        guard !clips.isEmpty, !exports.isRunning else { return }
        player.pause()
        if folder == nil { chooseFolder() }
        guard let folder else { return }
        exports.start(clips.compactMap { clip in
            clip.analysis.map { ExportQueue.Job(clip: clip.id, name: clip.name, analysis: $0, settings: clip.settings, options: options, folder: folder) }
        })
    }

    // MARK: Diagnostyka

    func saveReport() {
        guard let analysis else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "keel-report.txt"
        panel.prompt = tr("panel.report.button")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DiagnosticReport.text(analysis, plan: active?.plan).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            problem = Message("report.failed", [error.localizedDescription])
        }
    }

    /// Przerywa pracę i czeka, aż zadania posprzątają po sobie.
    func shutDown() async {
        worker?.cancel()
        exports.cancel()
        await worker?.value
        await exports.finish()
        player.close()
        WorkDirectory.purge(own: true)
    }

    /// Bez tego system spowalnia program zasłonięty innym oknem i może uśpić komputer w trakcie pracy.
    static func keepAwake(_ reason: String) -> NSObjectProtocol {
        ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
    }
}

extension Task where Failure == Never, Success == Never {
    /// Praca poza głównym wątkiem, która przejmuje anulowanie zadania wywołującego.
    static func runDetached<T>(_ work: @escaping @Sendable () async throws -> T) async rethrows -> T {
        let task = Task<T, Error>.detached(priority: .userInitiated) { try await work() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
