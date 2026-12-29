// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AVFoundation
import KeelCore
import KeelEngine
import Observation

/// Jedno nagranie w kolejce razem z własnymi ustawieniami.
@MainActor @Observable
final class Clip: Identifiable {
    enum State {
        case waiting, analyzing(step: ClipAnalysis.Stage, fraction: Double), ready(ClipAnalysis), failed(Message)
    }

    /// To, co wiadomo o pliku przed analizą.
    enum Header { case unreadable, noTelemetry, described(ClipTelemetry) }

    nonisolated let id = UUID()
    let url: URL
    var state = State.waiting
    var settings = StabilizationSettings()
    /// Stabilizacja z samego obrazu, z pominięciem żyroskopu.
    var visionOnly = false
    /// Zaznaczenie do eksportu wielu plików.
    var isChosen = true
    /// Zakres od znacznika In do Out.
    var marks: Range<Int>?

    private(set) var thumbnail: CGImage?
    private(set) var header: Header?
    private(set) var hasLocation = false

    /// Plan do podglądu; podczas ruchu suwaka obejmuje tylko otoczenie bieżącej klatki.
    var plan: StabilizationPlan?
    /// Raport z ostatniego planu całego klipu.
    var report: PlanReport?
    var rates: RateSeries?
    /// Ustawienia, dla których `plan` obejmuje cały klip.
    @ObservationIgnored var planned: StabilizationSettings?
    @ObservationIgnored private let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
        Task { await look() }
    }

    func release() { if scoped { url.stopAccessingSecurityScopedResource() } }

    var name: String { url.lastPathComponent }
    var analysis: ClipAnalysis? { if case .ready(let analysis) = state { return analysis }; return nil }
    var isWaiting: Bool { if case .waiting = state { return true }; return false }

    /// Rozpoznany profil: model, tryb, klatkaż i wersja żyroskopu.
    var summary: String {
        if let a = analysis { return Self.describe(a.clip, a.revision, sensor: a.usesSensor) }
        switch header {
        case nil: return tr("header.reading")
        case .unreadable: return tr("header.unreadable")
        case .noTelemetry: return tr("header.noTelemetry")
        case .described(let clip): return Self.describe(clip, .fromSerials(module: clip.moduleSerial, unit: clip.unitSerial), sensor: true)
        }
    }

    private static func describe(_ clip: ClipTelemetry, _ revision: SensorRevision, sensor: Bool) -> String {
        let gyro = tr("gyro.\(!clip.hasSensor ? "none" : !sensor ? "unused" : revision.rawValue)")
        let model = clip.camera == .unknown ? tr("camera.unknown") : clip.camera.rawValue
        return "\(model) • \(Format.localized(CameraProfile.modeName(clip.width, clip.height))) • \(Format.rate(clip.frameRate)) • \(gyro)"
    }

    /// Miniatura i nagłówek pojawiają się od razu, zanim klip doczeka się analizy.
    private func look() async {
        let url = url
        header = await Task.runDetached {
            guard let container = try? MP4Container(url: url) else { return .unreadable }
            guard let clip = ClipTelemetry(headerOf: container) else { return .noTelemetry }
            return .described(clip)
        }
        hasLocation = await Exporter.hasLocation(url)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 192, height: 192)
        generator.appliesPreferredTrackTransform = true
        thumbnail = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
    }
}
