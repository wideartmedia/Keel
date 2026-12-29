// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore
import KeelEngine
import Observation

/// Kolejka eksportu wielu plików z jednym czasem pozostałym dla całości.
@MainActor @Observable
final class ExportQueue {
    enum State: Equatable { case waiting, running(Double), finished(URL), failed(Message), cancelled }

    struct Job: Identifiable {
        let id = UUID()
        let clip: UUID
        let name: String
        let analysis: ClipAnalysis
        let settings: StabilizationSettings
        let options: ExportSettings
        let folder: URL
        var state = State.waiting

        /// Praca do wykonania w klatkach.
        var weight: Double { Double(options.frames?.count ?? analysis.clip.videoTimes.count) }
        var fraction: Double {
            switch state {
            case .waiting: return 0
            case .running(let fraction): return fraction
            case .finished, .failed, .cancelled: return 1
            }
        }
    }

    private(set) var jobs: [Job] = []
    private(set) var isRunning = false
    private(set) var isPaused = false
    @ObservationIgnored private var control = ExportControl()
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Czas pracy bez przerw.
    @ObservationIgnored private var worked = 0.0
    @ObservationIgnored private var resumed = Date()

    var fraction: Double {
        let total = jobs.reduce(0) { $0 + $1.weight }
        return total > 0 ? jobs.reduce(0) { $0 + $1.weight * $1.fraction } / total : 0
    }

    /// Szacowany czas do końca całej kolejki [s].
    var remaining: Double? {
        let elapsed = worked + (isPaused ? 0 : Date().timeIntervalSince(resumed))
        guard isRunning, elapsed > 2, fraction > 0.005 else { return nil }
        return elapsed * (1 - fraction) / fraction
    }

    var finished: [URL] { jobs.compactMap { if case .finished(let url) = $0.state { return url }; return nil } }
    var failures: [(name: String, reason: Message)] {
        jobs.compactMap { if case .failed(let reason) = $0.state { return ($0.name, reason) }; return nil }
    }

    func state(of clip: Clip) -> State? { jobs.last { $0.clip == clip.id }?.state }

    func start(_ jobs: [Job]) {
        guard !isRunning, !jobs.isEmpty else { return }
        (self.jobs, isRunning, isPaused, worked, resumed, control) = (jobs, true, false, 0, Date(), ExportControl())
        let limit = jobs.map { Exporter.parallelLimit($0.options.codec) }.min() ?? 1
        task = Task {
            let awake = Session.keepAwake(tr("activity.export"))
            defer { ProcessInfo.processInfo.endActivity(awake) }
            await withTaskGroup(of: Void.self) { group in
                var next = 0
                while next < jobs.count, !Task.isCancelled {
                    if next >= limit { await group.next() }
                    guard !Task.isCancelled else { break }
                    let index = next
                    group.addTask { await self.run(index) }
                    next += 1
                }
            }
            for i in self.jobs.indices where self.jobs[i].state == .waiting { self.jobs[i].state = .cancelled }
            (isRunning, isPaused) = (false, false)
        }
    }

    private func run(_ index: Int) async {
        let job = jobs[index]
        let target = Self.freeName(job, taken: Set(jobs.compactMap { if case .finished(let url) = $0.state { return url.path }; return nil }))
        jobs[index].state = .running(0)
        do {
            try await Task.runDetached { [control, self] in
                try await Exporter.export(job.analysis, plan: job.analysis.plan(job.settings), settings: job.options, to: target, control: control) { value in
                    Task { @MainActor in self.advance(index, job.id, value) }
                }
            }
            jobs[index].state = .finished(target)
        } catch {
            jobs[index].state = Task.isCancelled || error is CancellationError ? .cancelled : .failed(Message(error))
        }
    }

    private func advance(_ index: Int, _ id: UUID, _ value: Double) {
        guard jobs.indices.contains(index), jobs[index].id == id, case .running(let last) = jobs[index].state, value > last else { return }
        jobs[index].state = .running(value)
    }

    /// Istniejące pliki zostają nietknięte; kolejny wynik dostaje numer.
    private static func freeName(_ job: Job, taken: Set<String>) -> URL {
        let base = (job.name as NSString).deletingPathExtension + (job.options.comparison ? "_keel_compare" : "_keel")
        var url = job.folder.appendingPathComponent(base).appendingPathExtension(job.options.fileExtension), number = 2
        while FileManager.default.fileExists(atPath: url.path) || taken.contains(url.path) {
            url = job.folder.appendingPathComponent("\(base)_\(number)").appendingPathExtension(job.options.fileExtension)
            number += 1
        }
        return url
    }

    func togglePause() {
        guard isRunning else { return }
        if isPaused { resumed = Date() } else { worked += Date().timeIntervalSince(resumed) }
        isPaused.toggle()
        control.isPaused = isPaused
    }

    func cancel() { task?.cancel() }
    func finish() async { await task?.value }
}
