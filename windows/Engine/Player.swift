// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Dispatch
import Foundation
import KeelCore
import KeelNative

/// Odtwarza klip źródłowy: osobny wątek dekoduje kilka klatek naprzód, a podgląd bierze tę, na którą przyszedł czas.
public final class Player: @unchecked Sendable {
    public struct View {
        public var mode: UInt32 = 0
        /// Położenie linii podziału jako część szerokości widoku.
        public var divider = 0.5
        /// Piksele widoku na piksel obrazu; zero dopasowuje obraz do widoku.
        public var magnification = 0.0
        public var focus = SIMD2(0.5, 0.5)
        public var pixelsPerPoint = 1.0
        public var background = 0.055
        public init() {}
    }

    private let device: Device
    private let state = NSCondition()
    private var clip: ClipTelemetry?
    private var url: URL?
    private var generation = 0
    private var queue: [(index: Int, frame: Frame)] = []
    private var shown: (index: Int, frame: Frame)?
    private var target: Int?
    private var finished = false
    private var stopped = false
    private var playing = false
    private var position = 0
    private var range: Range<Int>?
    private var origin = (clock: 0.0, video: 0.0)
    /// Rośnie z każdą nową klatką albo zmianą klipu.
    private var version = 0
    private var drawn = -1
    private var problem: Error?

    public init() throws {
        device = try Device()
        let thread = Thread { [weak self] in self?.decode() }
        thread.stackSize = 4 << 20
        thread.start()
    }

    public func stop() {
        state.withLock { stopped = true; state.broadcast() }
    }

    public var deviceName: String { device.name }

    public func open(_ url: URL, _ clip: ClipTelemetry) {
        state.withLock {
            (self.url, self.clip, target, position, playing, range, problem) = (url, clip, 0, 0, false, nil, nil)
            clear()
        }
    }

    public func close() {
        state.withLock {
            (url, clip, target, position, playing, range) = (nil, nil, nil, 0, false, nil)
            clear()
        }
    }

    private func clear() {
        generation += 1
        version += 1
        (queue, shown, finished) = ([], nil, false)
        state.broadcast()
    }

    public var status: (frame: Int, count: Int, playing: Bool, failed: Bool) {
        state.withLock { (position, clip?.videoTimes.count ?? 0, playing, problem != nil) }
    }

    public func setLoop(_ range: Range<Int>?) { state.withLock { self.range = range } }

    public func play() {
        state.withLock {
            guard let clip else { return }
            let count = clip.videoTimes.count
            if let range, !range.contains(position) || position >= range.upperBound - 1 { request(range.lowerBound)
            } else if range == nil, position >= count - 2 { request(0) }
            playing = true
            origin = (Self.now, clip.videoTimes[position])
            state.broadcast()
        }
    }

    public func pause() { state.withLock { playing = false } }

    /// Podczas ciągnięcia suwaka liczy się tylko ostatnie życzenie.
    public func seek(_ frame: Int) {
        state.withLock {
            guard let clip else { return }
            request(min(max(frame, 0), clip.videoTimes.count - 1))
            origin = (Self.now, clip.videoTimes[position])
        }
    }

    private func request(_ frame: Int) {
        (target, position, finished) = (frame, frame, false)
        queue.removeAll()
        state.broadcast()
    }

    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    // MARK: Dekodowanie

    private func decode() {
        var reader: VideoReader?, opened = -1, last = -2
        while true {
            state.lock()
            while !stopped {
                let ahead = playing && queue.count < 4 && !finished && problem == nil
                if url == nil ? reader != nil : opened != generation || target != nil || ahead { break }
                state.wait()
            }
            if stopped { state.unlock(); return }
            guard let url, let clip else { opened = generation; state.unlock(); reader = nil; continue }
            let (wanted, current) = (target, generation)
            target = nil
            state.unlock()
            do {
                if opened != current || reader == nil {
                    (reader, opened, last) = (nil, current, -2)
                    reader = try VideoReader(url, device: device)
                }
                guard let reader else { continue }
                let times = clip.videoTimes, half = 0.5 / clip.frameRate
                // Krótki skok w przód jest szybszy bez przewijania do klatki kluczowej.
                if let wanted, wanted <= last || wanted > last + 20 { try reader.seek(times[wanted]) }
                while let time = try reader.next() {
                    let superseded = state.withLock { target != nil || generation != current || stopped }
                    let index = clip.frameIndex(at: time)
                    last = index
                    if superseded { break }
                    if let wanted, time < times[wanted] - half { continue }
                    let frame = try reader.frame()
                    state.withLock {
                        guard target == nil, generation == current else { return }
                        queue.append((index, frame))
                        state.broadcast()
                    }
                    break
                }
                if last >= times.count - 1 { state.withLock { if target == nil, generation == current { finished = true } } }
            } catch {
                state.withLock { if generation == current { (problem, playing, finished) = (error, false, true) } }
                (reader, last) = (nil, -2)
            }
        }
    }

    /// Klatka na teraz. Gdy dekoder nie nadąża, zegar czeka na obraz zamiast przeskakiwać.
    private func advance() {
        guard let clip else { return }
        guard let first = queue.first else {
            if finished, playing {
                if let range { request(range.lowerBound); origin = (Self.now, clip.videoTimes[position]) } else { playing = false }
            }
            return
        }
        guard playing, shown != nil else {
            // Zatrzymany podgląd pokazuje od razu to, do czego przewinięto.
            if !playing || shown == nil { show(first); queue.removeFirst(); origin = (Self.now, clip.videoTimes[first.index]) }
            return
        }
        let now = Self.now, time = origin.video + now - origin.clock
        if time > clip.videoTimes[first.index] + 0.2 { origin = (now, clip.videoTimes[first.index]) }
        let due = origin.video + now - origin.clock + 0.25 / clip.frameRate
        while let next = queue.first, clip.videoTimes[next.index] <= due {
            show(next)
            queue.removeFirst()
            if let range, next.index >= range.upperBound - 1 {
                request(range.lowerBound)
                origin = (now, clip.videoTimes[position])
                break
            }
        }
        state.broadcast()
    }

    private func show(_ item: (index: Int, frame: Frame)) {
        (shown, version) = (item, version + 1)
        if target == nil { position = item.index }
    }

    // MARK: Rysowanie

    /// Rysuje bieżącą klatkę do pamięci BGRA; fałsz oznacza, że nie ma nic nowego.
    public func render(_ plan: StabilizationPlan?, _ view: View, force: Bool, width: Int, height: Int, stride: Int, to output: UnsafeMutablePointer<UInt8>) throws -> Bool {
        let item: (index: Int, frame: Frame)? = state.withLock {
            advance()
            guard force || version != drawn else { return nil }
            drawn = version
            return shown
        }
        guard let item, let plan, width > 0, height > 0 else { return false }
        var info = KNView()
        let layout = PreviewLayout(sideBySide: view.mode == 3, view: SIMD2(Double(width), Double(height)), image: SIMD2(Double(plan.width), Double(plan.height)),
                                   gap: 8 * view.pixelsPerPoint, magnification: view.magnification, focus: view.focus)
        (info.before, info.after, info.before_cell, info.after_cell) = (layout.before.tuple, layout.after.tuple, layout.beforeCell.tuple, layout.afterCell.tuple)
        info.divider = Float(Double(width) * view.divider)
        info.background = Float(view.background)
        info.line = Float(0.75 * view.pixelsPerPoint)
        info.mode = view.mode
        let outline = view.mode == 4 ? plan.outline(frame: item.index).flatMap { [Float($0.x), Float($0.y)] } : []
        let warp = WarpParameters(plan, frame: item.index, width: plan.width, height: plan.height, sourceTenBit: false, tenBit: false)
        try warp.use { warp in
            try check(Int32(kn_view_render(device.handle, item.frame.handle, warp, &info, outline, Int32(outline.count / 2),
                                           Int32(width), Int32(height), output, Int32(stride))))
        }
        return true
    }
}

/// Położenie obrazów w widoku: całe obrazy i części widoku, w których są widoczne. Te same reguły co na macOS.
public struct PreviewLayout {
    public struct Box {
        public var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        var tuple: (Float, Float, Float, Float) { (Float(x), Float(y), Float(width), Float(height)) }
    }

    public var before = Box(), after = Box(), beforeCell = Box(), afterCell = Box()

    public init(sideBySide: Bool, view: SIMD2<Double>, image: SIMD2<Double>, gap: Double, magnification: Double, focus: SIMD2<Double>) {
        let cell = SIMD2(max(sideBySide ? (view.x - gap) / 2 : view.x, 1), max(view.y, 1))
        let scale = magnification > 0 ? magnification : min(cell.x / image.x, cell.y / image.y)
        let size = image * scale
        func start(_ room: Double, _ length: Double, _ focus: Double) -> Double {
            length <= room ? (room - length) / 2 : min(max(room / 2 - focus * length, room - length), 0)
        }
        var box = Box(x: start(cell.x, size.x, focus.x), y: start(cell.y, size.y, focus.y), width: size.x, height: size.y)
        // Przy dopasowaniu oba obrazy stoją obok siebie na środku, a nie na środkach swoich połówek.
        if sideBySide, magnification <= 0 { box.x = cell.x - size.x }
        (before, after) = (box, box)
        beforeCell = Box(x: 0, y: 0, width: cell.x, height: cell.y)
        afterCell = beforeCell
        if sideBySide {
            after.x = cell.x + gap + (magnification > 0 ? box.x : 0)
            afterCell.x = cell.x + gap
        }
    }
}
