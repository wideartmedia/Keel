// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore
import KeelEngine

/// Raport tekstowy do zgłoszeń. Nie zawiera nazwy pliku, ścieżek, położenia ani pełnych numerów seryjnych.
@MainActor enum DiagnosticReport {
    static func text(_ a: ClipAnalysis, plan: StabilizationPlan?) -> String {
        func number(_ value: Double, _ digits: Int = 2) -> String { Format.number(value, digits) }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let clip = a.clip, statistics = a.rawTrack.statistics, profile = a.profile
        var lines = [
            "Keel \(AppInfo.version), macOS \(system.majorVersion).\(system.minorVersion)",
            "",
            tr("report.camera", clip.model, clip.firmware),
            tr("report.serials", masked(clip.moduleSerial), masked(clip.unitSerial)),
            tr("report.profile", profile.modelName, profile.modeText, number(profile.fieldOfView, 0) + "°", profile.originName),
            tr("report.source", tr(a.usesSensor ? "sensor.source.both" : "sensor.source.image")),
            tr("report.image", "\(clip.width)", "\(clip.height)", tr("unit.fps", number(clip.frameRate)), "\(clip.videoTimes.count)"),
            tr("report.optics", number(clip.readoutTime * 1000), number(clip.focalLength, 1)),
            "",
            tr(a.faults.isFaulty ? "report.gyro.faulty" : "report.gyro.healthy", tr("fact.gyro.\(a.revision.rawValue)"), number(a.faults.pulsesPerMinute, 1)),
            tr("report.samples", number(statistics.sampleRate, 1), "\(statistics.filledGaps)", number(statistics.longestGap * 1000, 0)),
            tr("report.windows", "\(a.fusion.windowsRepaired)", "\(a.fusion.windowsKept)", "\(a.fusion.framesFromImage)"),
            tr("report.removed", number(a.fusion.removedRotation * 180 / .pi, 1) + "°"),
            "",
            a.sync.isReliable ? tr("report.sync", number(a.sync.offset * 1000), number(a.sync.sigma * 1000)) : tr("report.sync.typical", number(a.sync.offset * 1000)),
            tr("report.drift", number(a.sync.drift * 1e6, 1))
        ]
        let start = clip.frames.first?.captureTime ?? 0
        lines += a.sync.points.map { "  " + tr("report.point", number($0.time - start, 1), number($0.offset * 1000), number($0.sigma * 1000)) }
        if let report = plan?.report {
            lines += ["", tr("report.crop", Format.percent(report.meanCrop, 1), Format.percent(report.maxCrop, 1), "\(report.limitedFrames)")]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Zostają znaki modelu i daty produkcji, bo z nich wynika wersja żyroskopu.
    private static func masked(_ serial: String) -> String {
        serial.isEmpty ? tr("report.none") : String(serial.prefix(6)) + String(repeating: "*", count: max(serial.count - 6, 0))
    }
}
