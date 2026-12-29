// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AVFoundation
import Observation
import KeelCore

/// Odtwarzanie klipu źródłowego. Klatki odbiera podgląd na GPU, dźwięk gra system.
@MainActor @Observable
final class ClipPlayer {
    private(set) var isPlaying = false
    private(set) var frame = 0
    private(set) var count = 0
    private(set) var rate = 60.0

    /// Powtarzany zakres klatek; nil odtwarza cały klip.
    var loop: Range<Int>?

    /// Zmienia się z każdym klipem, żeby podgląd nie pokazał klatki poprzedniego.
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private(set) var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var times: [Double] = []
    @ObservationIgnored private var clip: ClipTelemetry?
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var wanted: Int?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    init() {
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .pause
    }

    func load(_ url: URL, _ clip: ClipTelemetry, loop: Range<Int>?) {
        close()
        self.loop = loop
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        output.suppressesPlayerRendering = true
        let item = AVPlayerItem(url: url)
        item.add(output)
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        (self.clip, self.output, times, count, rate) = (clip, output, clip.videoTimes, clip.videoTimes.count, clip.frameRate)
        player.replaceCurrentItem(with: item)
        seek(loop?.lowerBound ?? 0)
    }

    func close() {
        pause()
        endObserver.map(NotificationCenter.default.removeObserver)
        (endObserver, output, clip, wanted, seeking) = (nil, nil, nil, nil, false)
        player.replaceCurrentItem(with: nil)
        (times, count, frame, loop) = ([], 0, 0, nil)
        generation += 1
    }

    func toggle() {
        guard count > 0 else { return }
        if isPlaying { pause(); return }
        if let loop { if !loop.contains(frame) || frame >= loop.upperBound - 1 { seek(loop.lowerBound) }
        } else if frame >= count - 2 { seek(0) }
        isPlaying = true
        player.play()
    }

    private func reachedEnd() {
        guard isPlaying, let loop else { isPlaying = false; return }
        seek(loop.lowerBound)
        player.play()
    }

    func pause() {
        isPlaying = false
        player.pause()
    }

    func step(_ delta: Int) {
        pause()
        seek(frame + delta)
    }

    /// Przewija do klatki; podczas ciągnięcia suwaka liczy się tylko ostatnie życzenie.
    func seek(_ target: Int) {
        guard count > 0 else { return }
        frame = min(max(target, 0), count - 1)
        wanted = frame
        guard !seeking else { return }
        chase()
    }

    private func chase() {
        guard let target = wanted, times.indices.contains(target) else { return }
        (wanted, seeking) = (nil, true)
        // Ćwierć klatki w głąb, żeby zaokrąglenie czasu nie wybrało klatki poprzedniej.
        let time = CMTime(seconds: times[target] + 0.25 / rate, preferredTimescale: 600_000)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.seeking = false
                self?.chase()
            }
        }
    }

    /// Nowa klatka do narysowania, jeśli od ostatniego pytania się pojawiła.
    func nextImage() -> (image: CVPixelBuffer, frame: Int)? {
        guard let output, let clip else { return nil }
        let now = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: now) else { return nil }
        var shown = CMTime.invalid
        guard let image = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &shown), shown.isValid else { return nil }
        let index = clip.frameIndex(at: shown.seconds)
        if isPlaying, wanted == nil, !seeking {
            if index != frame { frame = index }
            if let loop, index >= loop.upperBound - 1 { seek(loop.lowerBound) }
        }
        return (image, index)
    }
}
