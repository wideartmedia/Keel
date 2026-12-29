// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore
import KeelEngine

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
Usage:   keelinspect clip.MP4                      device, sensor, lens and sync analysis
         keelinspect clip.MP4 --compare            sensor error against the image, before and after repair
         keelinspect video.mp4 --measure           quality of a finished video; with --plan, of the result for a clip
         keelinspect video.mp4 --projection clip.MP4  lens correction and zoom of a video from the same camera
         keelinspect clip.MP4 --export result.mp4  export; --preset original|editing|social, --sidebyside
Options: --from s, --to s, --raw (no repair), --vision (no gyro),
         --intensity, --horizon, --lens, --crop, --response 0...1
"""
let degrees = 180 / Double.pi
let arguments = Array(CommandLine.arguments.dropFirst())

func text(_ value: Double, _ digits: Int = 2) -> String { String(format: "%.\(digits)f", value) }
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}
func number(_ name: String, _ fallback: Double) -> Double { option(name).flatMap(Double.init) ?? fallback }

func report(_ a: ClipAnalysis) {
    let p = a.profile
    print("profile: \(p.model.rawValue) \(p.mode) \(text(a.clip.frameRate, 0)) fps, \(text(p.fieldOfView, 0))° (\(p.origin.rawValue)), sensor readout \(text(a.clip.readoutTime * 1000)) ms")
    guard a.usesSensor else { print("motion measured from the image"); return }
    print("gyro: \(a.revision.rawValue), faulty: \(a.faults.isFaulty ? "yes" : "no") (\(text(a.faults.pulsesPerMinute, 1)) bursts/min),"
        + " samples \(text(a.rawTrack.statistics.sampleRate, 1)) Hz, gaps \(a.rawTrack.statistics.filledGaps)")
    print("sync: \(text(a.sync.offset * 1000)) ± \(text(a.sync.sigma * 1000)) ms, drift \(text(a.sync.drift * 1e6, 1)) ppm,"
        + " windows \(a.sync.points.count), \(a.sync.isReliable ? "reliable" : "typical value")")
    print("repair: windows \(a.fusion.windowsRepaired), confirmed by image \(a.fusion.windowsKept),"
        + " frames from image \(a.fusion.framesFromImage), false rotation removed \(text(a.fusion.removedRotation * degrees, 1))°")
}

/// Niezależny pomiar ruchu w równych próbkach całego klipu (co czwarta sekunda).
func compare(_ a: ClipAnalysis) async throws {
    let reader = try await VideoMotionReader(url: a.url, clip: a.clip)
    let size = Int(a.clip.frameRate)
    let ranges = stride(from: 1, to: a.clip.frames.count - size - 4, by: 4 * size).map { $0..<$0 + size }
    let matches = try await reader.matches(ranges).flatMap { $0 }
    for (name, track) in [("before", a.rawTrack), ("after", a.track)] {
        let seen = MotionEstimator.rotations(matches, clip: a.clip, track: track, sync: a.sync)
        let errors = zip(matches, seen).compactMap { m, s -> Vector3? in
            guard let s, s.isReliable else { return nil }
            return (MotionEstimator.predicted(m.frame, clip: a.clip, track: track, sync: a.sync) - s.rotation) * degrees
        }
        for (axis, label) in ["pitch", "yaw", "roll"].enumerated() {
            let v = errors.map { abs($0[axis]) }
            print("  \(name) \(label): p50/p95/p99 \([0.5, 0.95, 0.99].map { text(percentile(v, $0), 3) }.joined(separator: " / ")) °/frame")
        }
    }
}

func printQuality(_ q: ImageQuality, _ rate: Double) {
    func triple(_ v: [Double]) -> String { [0.5, 0.95, 0.99].map { text(percentile(v, $0)) }.joined(separator: " / ") }
    print("shake p50/p95/p99 \(triple(q.jerk)) px, acceleration \(triple(q.acceleration)) px")
    print("motion by band 0.5-2 / 2-6 / 6-12 / >12 Hz: \([(0.5, 2), (2, 6), (6, 12), (12, rate)].map { text(q.band($0.0, $0.1, rate)) }.joined(separator: " / ")) px")
    print("sharpness \(text(percentile(q.sharpness, 0.5), 1)), adjacent frame fidelity \(text(q.fidelity.reduce(0, +) / Double(max(q.fidelity.count, 1)), 1)) dB, samples \(q.jerk.count)")
}

guard let path = arguments.first, !path.hasPrefix("--") else { print(usage); exit(2) }
do {
    WorkDirectory.purge()
    let source = URL(fileURLWithPath: path)
    if let other = option("--projection") {
        let clip = try ClipTelemetry(container: MP4Container(url: URL(fileURLWithPath: other)))
        let times = stride(from: number("--from", 5), to: number("--to", 190), by: 6).map { $0 }
        for f in try await Measure.projection(source, lens: clip, times: times).prefix(6) {
            print("correction \(text(f.correction, 1)), zoom \(text(f.zoom)), residual \(text(f.residual, 3)) px")
        }
        exit(0)
    }
    if arguments.contains("--measure"), !arguments.contains("--plan") {
        let (quality, rate) = try await Measure.video(source, from: number("--from", 0), to: number("--to", 1e9))
        printQuality(quality, rate)
        exit(0)
    }
    var begin = Date()
    let analysis = try await ClipAnalysis.run(url: source, visionOnly: arguments.contains("--vision"))
    print("analysis \(text(Date().timeIntervalSince(begin), 1)) s")
    report(analysis)
    if arguments.contains("--compare") { try await compare(analysis) }
    if option("--export") != nil || arguments.contains("--measure") {
        var settings = StabilizationSettings()
        settings.intensity = number("--intensity", settings.intensity)
        settings.responsiveness = number("--response", settings.responsiveness)
        settings.horizonLock = number("--horizon", settings.horizonLock)
        settings.lensStrength = number("--lens", settings.lensStrength)
        settings.maxCrop = option("--crop").flatMap(Double.init)
        begin = Date()
        let track = arguments.contains("--raw") ? analysis.rawTrack : analysis.track
        let plan = StabilizationPlan(clip: analysis.clip, track: track, sync: analysis.sync, horizon: analysis.horizon, settings: settings)
        print("plan \(text(Date().timeIntervalSince(begin), 2)) s: base zoom \(text(plan.report.staticZoom, 3)),"
            + " crop mean \(text(plan.report.meanCrop * 100, 1))%, max \(text(plan.report.maxCrop * 100, 1))%,"
            + " frames at limit \(plan.report.limitedFrames)")
        if arguments.contains("--measure") {
            let (quality, rate) = try await Measure.video(source, from: number("--from", 0), to: number("--to", 1e9), plan: (plan, analysis.clip))
            printQuality(quality, rate)
            exit(0)
        }
        let presets: [String: ExportSettings.Preset] = ["editing": .editing, "social": .social]
        var export = ExportSettings(presets[option("--preset") ?? ""] ?? .original)
        export.comparison = arguments.contains("--sidebyside")
        if option("--from") != nil || option("--to") != nil {
            let from = analysis.clip.frameIndex(at: number("--from", 0))
            export.frames = from..<max(analysis.clip.frameIndex(at: number("--to", 1e9)), from + 1)
        }
        begin = Date()
        try await Exporter.export(analysis, plan: plan, settings: export, to: URL(fileURLWithPath: option("--export")!))
        let count = export.frames?.count ?? analysis.clip.frames.count
        print("export \(text(Double(count) / Date().timeIntervalSince(begin), 0)) fps")
    }
} catch {
    print("Error: \(error)")
    exit(1)
}
