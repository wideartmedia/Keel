// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore

/// Automatyczna analiza klipu. Kolejność kroków i progi są takie same jak na macOS, a cała matematyka pochodzi ze wspólnego rdzenia.
public struct ClipAnalysis {
    public enum Stage: Int32, Sendable { case telemetry, sync, repair, vision }

    public var url: URL
    public var clip: ClipTelemetry
    public var profile: CameraProfile
    public var revision: SensorRevision
    public var faults = SensorFaults()
    public var rawTrack: AttitudeTrack
    public var track: AttitudeTrack
    public var sync = SyncResult()
    public var horizon: HorizonTrack
    public var fusion = FusionReport()
    /// Fałsz oznacza stabilizację z samego obrazu.
    public var usesSensor: Bool
    public var fileSize: Int64

    public var duration: Double { Double(clip.videoTimes.count) / clip.frameRate }

    /// Typowe przesunięcie dla O4 Pro, używane, gdy obraz nie pozwala go zmierzyć (np. nieruchomy klip).
    private static let typicalOffset = 0.0027

    public static func run(url: URL, visionOnly: Bool = false, profile chosen: CameraProfile? = nil, stop: Cancellation = Cancellation(),
                           progress: @escaping (Stage, Double) -> Void = { _, _ in }) throws -> ClipAnalysis {
        progress(.telemetry, 0)
        let container = try MP4Container(url: url)
        var clip = try load(url, container)
        var origin = CameraProfile.Origin.file
        if let chosen {
            clip.use(chosen)
            origin = chosen.origin
        } else if !clip.hasLens {
            clip.use(.calculated(clip.camera, width: clip.width, height: clip.height))
            origin = .specification
        }
        let size = Int64(container.fileSize)
        let revision = SensorRevision.fromSerials(module: clip.moduleSerial, unit: clip.unitSerial)
        try stop.check()

        /// Ruch z obrazu; gdy plik nie opisuje obiektywu, najpierw dopasowuje ogniskową.
        func measure(_ ranges: [Range<Int>], _ stage: Stage) throws -> [[FrameMatches]] {
            let found = try MotionReader(url: url, clip: clip, stop: stop).matches(ranges) { progress(stage, $0) }
            guard chosen == nil, !clip.hasLens, origin != .image else { return found }
            let scale = LensFit.focalScale(found.flatMap { $0 }, profile: clip.profile)
            guard scale != 1 else { return found }
            clip.focalLength *= scale
            origin = .image
            return try MotionReader(url: url, clip: clip, stop: stop).matches(ranges) { progress(stage, $0) }
        }

        guard clip.hasSensor, !visionOnly else {
            let matches = try measure(split(clip.frames.count - 1), .vision).flatMap { $0 }
            let track = VisionTrack.build(clip: clip, matches: matches)
            let level = try HorizonReader.sightings(url: url, clip: clip, track: track, sync: SyncResult(), stop: stop)
            return ClipAnalysis(url: url, clip: clip, profile: named(clip, origin), revision: revision,
                                rawTrack: clip.hasSensor ? try AttitudeTrack(clip) : track, track: track,
                                horizon: HorizonTrack(clip: clip, track: track, sync: SyncResult(), sightings: level), usesSensor: false, fileSize: size)
        }

        let repair = RepairProfile.forRevision(revision)
        let raw = try AttitudeTrack(clip)
        let faults = SensorRepair.findFaults(raw, profile: repair)
        let windows = AutoSync.chooseWindows(clip: clip, track: raw, faults: faults)
        let matches = try measure(windows, .sync)
        var sync = AutoSync.solve(clip: clip, track: raw, windows: matches)
        if !sync.isReliable {
            let points = sync.points
            sync = SyncResult()
            sync.offset = typicalOffset
            sync.points = points
        }

        // Usterkowy sensor porównywany jest z obrazem w całym klipie, sprawny tylko w podejrzanych miejscach.
        let needed = MotionFusion.framesNeedingImage(clip: clip, track: raw, faults: faults, sync: sync)
        let whole = faults.isFaulty
        let seen = try MotionReader(url: url, clip: clip, stop: stop).matches(whole ? split(clip.frames.count - 1) : needed) { progress(.repair, $0) }
            .flatMap { $0 }
        var (track, fusion) = MotionFusion.fuse(clip: clip, track: raw, faults: faults, profile: repair, sync: sync,
                                                matches: seen.filter { m in needed.contains { $0.contains(m.frame) } })
        if whole {
            track = MotionFusion.polish(clip: clip, track: track, faults: MotionFusion.unexplained(raw, faults, repair), sync: sync, matches: seen)
        }
        let level = try HorizonReader.sightings(url: url, clip: clip, track: raw, sync: SyncResult(), stop: stop)
        progress(.repair, 1)
        return ClipAnalysis(url: url, clip: clip, profile: named(clip, origin), revision: revision, faults: faults, rawTrack: raw, track: track,
                            sync: sync, horizon: HorizonTrack(clip: clip, track: track, sync: sync, sightings: level), fusion: fusion,
                            usesSensor: true, fileSize: size)
    }

    /// Klip bez telemetrii DJI też da się ustabilizować, tylko z samego obrazu.
    private static func load(_ url: URL, _ container: MP4Container) throws -> ClipTelemetry {
        do {
            return try ClipTelemetry(container: container)
        } catch ClipError.noTelemetry {
            guard let video = container.tracks.first(where: { $0.handler == "vide" }), video.timescale > 0 else { throw ClipError.unreadable }
            let info = try VideoReader(url, device: Device()).info
            return try ClipTelemetry(videoTimes: video.times.map { Double($0) / Double(video.timescale) }, width: Int(info.width), height: Int(info.height))
        }
    }

    private static func named(_ clip: ClipTelemetry, _ origin: CameraProfile.Origin) -> CameraProfile {
        var profile = clip.profile
        profile.origin = origin
        return profile
    }

    /// Cały klip w częściach po ok. 300 klatek dla równoległych dekoderów.
    private static func split(_ count: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: 300).map { $0..<min($0 + 300, count) }
    }

    public func plan(_ settings: StabilizationSettings, around frame: Int? = nil) -> StabilizationPlan {
        StabilizationPlan(clip: clip, track: track, sync: sync, horizon: horizon, settings: settings, around: frame)
    }
}
