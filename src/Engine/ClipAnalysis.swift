// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AVFoundation
import KeelCore

/// Wynik automatycznej analizy klipu: naprawiony żyroskop i synchronizacja, bez udziału użytkownika.
public struct ClipAnalysis {
    public enum Stage: String {
        case telemetry
        case sync
        case repair
        case vision
    }

    public let url: URL
    public let clip: ClipTelemetry
    public let profile: CameraProfile
    public let revision: SensorRevision
    public let repair: RepairProfile
    public let faults: SensorFaults
    public let rawTrack: AttitudeTrack
    public let track: AttitudeTrack
    public let sync: SyncResult
    public let horizon: HorizonTrack
    public let fusion: FusionReport
    /// Fałsz oznacza stabilizację z samego obrazu.
    public let usesSensor: Bool
    public let fileSize: Int64

    public var duration: Double { Double(clip.videoTimes.count) / clip.frameRate }

    /// Typowe przesunięcie dla O4 Pro, używane, gdy obraz nie pozwala go zmierzyć (np. nieruchomy klip).
    private static let typicalOffset = 0.0027

    /// `visionOnly` pomija żyroskop; `profile` zastępuje parametry obiektywu z pliku.
    public static func run(url: URL, visionOnly: Bool = false, profile chosen: CameraProfile? = nil,
                           progress: @escaping (Stage, Double) -> Void = { _, _ in }) async throws -> ClipAnalysis {
        progress(.telemetry, 0)
        let container = try MP4Container(url: url)
        var clip = try await load(url, container)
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
        let repair = RepairProfile.forRevision(revision)
        try Task.checkCancellation()

        guard clip.hasSensor, !visionOnly else {
            var reader = try await VideoMotionReader(url: url, clip: clip)
            var matches = try await reader.matches(split(clip.frames.count - 1)) { progress(.vision, $0) }.flatMap { $0 }
            if chosen == nil, !clip.hasLens {
                let scale = LensFit.focalScale(matches, profile: clip.profile)
                if scale != 1 {
                    clip.focalLength *= scale
                    origin = .image
                    reader = try await VideoMotionReader(url: url, clip: clip)
                    matches = try await reader.matches(split(clip.frames.count - 1)) { progress(.vision, $0) }.flatMap { $0 }
                }
            }
            let track = VisionTrack.build(clip: clip, matches: matches)
            let level = try await HorizonReader.sightings(url: url, clip: clip, track: track, sync: SyncResult())
            let raw = clip.hasSensor ? try AttitudeTrack(clip) : track
            return ClipAnalysis(url: url, clip: clip, profile: named(clip, origin), revision: revision, repair: repair, faults: SensorFaults(),
                                rawTrack: raw, track: track, sync: SyncResult(),
                                horizon: HorizonTrack(clip: clip, track: track, sync: SyncResult(), sightings: level), fusion: FusionReport(), usesSensor: false, fileSize: size)
        }

        let raw = try AttitudeTrack(clip)
        let faults = SensorRepair.findFaults(raw, profile: repair)
        let windows = AutoSync.chooseWindows(clip: clip, track: raw, faults: faults)
        async let level = HorizonReader.sightings(url: url, clip: clip, track: raw, sync: SyncResult())
        var reader = try await VideoMotionReader(url: url, clip: clip)
        var matches = try await reader.matches(windows) { progress(.sync, $0) }
        if chosen == nil, !clip.hasLens {
            let scale = LensFit.focalScale(matches.flatMap { $0 }, profile: clip.profile)
            if scale != 1 {
                clip.focalLength *= scale
                origin = .image
                reader = try await VideoMotionReader(url: url, clip: clip)
                matches = try await reader.matches(windows) { progress(.sync, $0) }
            }
        }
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
        let seen = try await reader.matches(whole ? split(clip.frames.count - 1) : needed) { progress(.repair, $0) }.flatMap { $0 }
        var (track, fusion) = MotionFusion.fuse(clip: clip, track: raw, faults: faults, profile: repair, sync: sync,
                                                matches: seen.filter { m in needed.contains { $0.contains(m.frame) } })
        if whole {
            let dense = MotionFusion.unexplained(raw, faults, repair)
            track = MotionFusion.polish(clip: clip, track: track, faults: dense, sync: sync, matches: seen)
        }
        let horizon = HorizonTrack(clip: clip, track: track, sync: sync, sightings: try await level)
        progress(.repair, 1)
        return ClipAnalysis(url: url, clip: clip, profile: named(clip, origin), revision: revision, repair: repair, faults: faults,
                            rawTrack: raw, track: track, sync: sync, horizon: horizon, fusion: fusion, usesSensor: true, fileSize: size)
    }

    /// Klip bez telemetrii DJI też da się ustabilizować, tylko z samego obrazu.
    private static func load(_ url: URL, _ container: MP4Container) async throws -> ClipTelemetry {
        do {
            return try ClipTelemetry(container: container)
        } catch ClipError.noTelemetry {
            guard let video = container.tracks.first(where: { $0.handler == "vide" }), video.timescale > 0,
                  let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else { throw ClipError.unreadable }
            let size = try await track.load(.naturalSize)
            guard size.width.isFinite, size.height.isFinite else { throw ClipError.unreadable }
            return try ClipTelemetry(videoTimes: video.times.map { Double($0) / Double(video.timescale) }, width: Int(size.width), height: Int(size.height))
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
