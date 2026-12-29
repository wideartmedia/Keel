// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import KeelCore
import KeelEngine
import SwiftUI

/// Prędkości obrotu [°/s] przed naprawą i po niej, na wspólnej siatce 1 ms.
struct RateSeries {
    let raw: [[Float]]
    let repaired: [[Float]]
    let faults: [[Range<Int>]]
    /// Numer próbki dla środka każdej klatki.
    let positions: [Int]

    init(_ analysis: ClipAnalysis) {
        func columns(_ track: AttitudeTrack) -> [[Float]] {
            let rates = track.rates()
            return (0..<3).map { axis in rates.map { Float($0[axis] * 180 / .pi) } }
        }
        (raw, repaired) = (columns(analysis.rawTrack), columns(analysis.track))
        faults = analysis.faults.windows
        positions = analysis.clip.frames.map { analysis.rawTrack.index(at: analysis.sync.time($0.captureTime)) }
    }
}

struct DiagnosticsDrawer: View {
    @Bindable var session: Session
    @State private var axis = 1
    @State private var span = 2.0
    @State private var used = WorkDirectory.usedBytes
    @State private var cleaned = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let analysis = session.analysis {
                    if let rates = session.active?.rates { chart(rates, analysis) }
                    advanced
                    optics(analysis)
                    if analysis.usesSensor { sync(analysis) }
                    sensor(analysis)
                } else {
                    Text(tr("chart.empty")).foregroundStyle(Theme.secondary)
                }
                files
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.panel)
    }

    private func heading(_ text: String) -> some View { Text(text).font(.system(size: 13, weight: .semibold)) }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(Theme.secondary)
            Spacer()
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .font(.system(size: 12))
    }

    // MARK: Wykres

    private func chart(_ rates: RateSeries, _ analysis: ClipAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(tr("chart.title"))
            HStack {
                ChoiceRow(options: (0..<3).map { ($0, tr("axis.\($0)")) }, selection: $axis)
                Spacer()
            }
            HStack {
                ChoiceRow(options: [(0.5, Format.number(0.5) + " s"), (2.0, "2 s"), (10.0, "10 s"), (0, tr("chart.whole"))], selection: $span)
                Spacer()
            }
            RateChart(rates: rates, axis: axis, span: span, player: session.player).frame(height: 170)
        }
    }

    // MARK: Ustawienia

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(tr("advanced.title"))
            SliderRow(title: tr("advanced.response"), value: $session.settings.responsiveness,
                      display: Format.percent(session.settings.responsiveness))
            if let clip = session.active {
                Toggle(tr("advanced.vision"), isOn: Binding(get: { clip.visionOnly }, set: { clip.visionOnly = $0; session.analyzeAgain(clip) }))
                    .toggleStyle(NeutralToggleStyle())
                    .disabled(session.exports.isRunning || session.analysis?.clip.hasSensor == false)
                Text(tr("advanced.vision.text"))
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
        }
    }

    // MARK: Obiektyw

    private func optics(_ analysis: ClipAnalysis) -> some View {
        let clip = analysis.clip, settings = session.settings
        let profile = settings.profile ?? analysis.profile
        let focal = profile.scaled(toWidth: clip.width) * settings.focalScale
        var shown = profile
        shown.focal = profile.focal * settings.focalScale
        shown.distortion = profile.distortion.map { $0 * settings.distortionScale }
        return VStack(alignment: .leading, spacing: 12) {
            heading(tr("optics.title"))
            row(tr("optics.profile"), tr("optics.profile.value", profile.modelName, profile.originName))
            row(tr("optics.angle"), "\(Format.number(shown.fieldOfView, 0))°")
            row(tr("optics.coefficients"), shown.distortion.map { Format.number($0, 3) }.joined(separator: "  "))
            SliderRow(title: tr("optics.focal"), value: $session.settings.focalScale, range: 0.8...1.25, display: "\(Format.number(focal, 0)) px")
            SliderRow(title: tr("optics.distortion"), value: $session.settings.distortionScale, range: 0...2, display: Format.percent(settings.distortionScale))
            if clip.readoutTime > 0 {
                SliderRow(title: tr("optics.readout"), value: $session.settings.readoutScale, range: 0...2,
                          display: "\(Format.number(clip.readoutTime * settings.readoutScale * 1000, 2)) ms")
            } else {
                Text(tr("optics.noReadout"))
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
            Button(tr("optics.reset")) {
                (session.settings.focalScale, session.settings.distortionScale, session.settings.readoutScale) = (1, 1, 1)
            }
            .buttonStyle(ActionButtonStyle())
        }
    }

    // MARK: Raport

    private func sync(_ analysis: ClipAnalysis) -> some View {
        let sync = analysis.sync, start = analysis.clip.frames.first?.captureTime ?? 0
        return VStack(alignment: .leading, spacing: 7) {
            heading(tr("sync.title"))
            row(tr("sync.offset"), "\(Format.number(sync.offset * 1000, 2)) ms")
            row(tr("sync.sigma"), sync.isReliable ? "± \(Format.number(sync.sigma * 1000, 2)) ms" : tr("sync.typical"))
            row(tr("sync.drift"), "\(Format.number(sync.drift * 1e6)) ppm")
            if !sync.points.isEmpty {
                Grid(alignment: .trailing, horizontalSpacing: 26, verticalSpacing: 4) {
                    GridRow { Text(tr("sync.time")); Text(tr("sync.offset")); Text(tr("sync.error")) }.foregroundStyle(Theme.secondary)
                    ForEach(sync.points.indices, id: \.self) { i in
                        let point = sync.points[i]
                        GridRow {
                            Text(Format.time(point.time - start))
                            Text("\(Format.number(point.offset * 1000, 2)) ms")
                            Text("\(Format.number(point.sigma * 1000, 2)) ms")
                        }
                    }
                }
                .font(.system(size: 12)).monospacedDigit().padding(.top, 5)
            }
        }
    }

    private func sensor(_ analysis: ClipAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            heading(tr("sensor.title"))
            row(tr("sensor.camera"), analysis.clip.model.isEmpty ? tr("sensor.noTelemetry") : analysis.clip.model)
            if analysis.clip.hasSensor { row(tr("sensor.version"), tr("fact.gyro.\(analysis.revision.rawValue)")) }
            row(tr("sensor.source"), tr(analysis.usesSensor ? "sensor.source.both" : "sensor.source.image"))
            if analysis.usesSensor {
                row(tr("sensor.pulses"), Format.number(analysis.faults.pulsesPerMinute))
                row(tr("sensor.windows"), "\(analysis.fusion.windowsRepaired)")
                row(tr("sensor.removed"), "\(Format.number(analysis.fusion.removedRotation * 180 / .pi))°")
                row(tr("sensor.rate"), "\(Format.number(analysis.rawTrack.statistics.sampleRate, 0)) Hz")
            }
            Button(tr("report.save")) { session.saveReport() }.buttonStyle(ActionButtonStyle()).padding(.top, 5)
            Text(tr("report.text"))
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 9) {
            heading(tr("files.title"))
            row(tr("files.used"), Format.size(used))
            Button(tr("files.clear")) {
                WorkDirectory.purge(own: true)
                (used, cleaned) = (WorkDirectory.usedBytes, true)
            }
            .buttonStyle(ActionButtonStyle())
            .disabled(session.exports.isRunning)
            Text(tr(session.exports.isRunning ? "files.busy" : cleaned ? "files.cleared" : "files.text"))
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
        .onChange(of: session.exports.isRunning) { (used, cleaned) = (WorkDirectory.usedBytes, false) }
    }
}

/// Wykres wokół bieżącej klatki. Każda kolumna pikseli pokazuje najmniejszą i największą próbkę, więc impuls 1 ms nie znika.
private struct RateChart: View {
    let rates: RateSeries
    let axis: Int
    let span: Double
    let player: ClipPlayer
    @State private var pointer: CGFloat?

    private var range: Range<Int> {
        let count = rates.raw[axis].count
        guard span > 0 else { return 0..<count }
        let width = Int(span / AttitudeTrack.step)
        let center = rates.positions.indices.contains(player.frame) ? rates.positions[player.frame] : 0
        return center - width / 2..<center - width / 2 + width
    }

    var body: some View {
        let range = range
        VStack(alignment: .leading, spacing: 6) {
            Canvas { context, size in draw(&context, size, range) }
                .background(Theme.window)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let point) = phase { pointer = point.x } else { pointer = nil }
                }
                .overlay {
                    GeometryReader { area in
                        Color.clear.preference(key: WidthKey.self, value: area.size.width)
                    }
                }
                .onPreferenceChange(WidthKey.self) { width = $0 }
            HStack(spacing: 14) {
                legend(tr("chart.raw"), Theme.rawSeries, value(rates.raw[axis], range))
                legend(tr("chart.repaired"), Theme.repairedSeries, value(rates.repaired[axis], range))
            }
        }
        .accessibilityElement(children: .combine)
    }

    @State private var width: CGFloat = 1

    /// Wartość pod kursorem, a bez kursora w bieżącej klatce.
    private func value(_ series: [Float], _ range: Range<Int>) -> String {
        let index: Int
        if let pointer {
            index = range.lowerBound + Int(Double(pointer / max(width, 1)) * Double(range.count))
        } else {
            index = rates.positions.indices.contains(player.frame) ? rates.positions[player.frame] : 0
        }
        return series.indices.contains(index) ? "\(Format.number(Double(series[index]), 0)) °/s" : "-"
    }

    private func legend(_ name: String, _ color: Color, _ value: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 14, height: 3)
            Text(name).foregroundStyle(Theme.secondary)
            Text(value).monospacedDigit()
        }
        .font(.system(size: 12))
    }

    private func envelope(_ series: [Float], _ range: Range<Int>, _ columns: Int) -> [(low: Float, high: Float)?] {
        (0..<columns).map { c in
            let from = range.lowerBound + range.count * c / columns
            let to = max(range.lowerBound + range.count * (c + 1) / columns, from + 1)
            let part = (from..<to + 1).clamped(to: series.indices)
            guard !part.isEmpty else { return nil }
            var low = Float.infinity, high = -Float.infinity
            for i in part { low = min(low, series[i]); high = max(high, series[i]) }
            return (low, high)
        }
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize, _ range: Range<Int>) {
        let columns = max(Int(size.width), 1)
        let raw = envelope(rates.raw[axis], range, columns), fixed = envelope(rates.repaired[axis], range, columns)
        let peak = (raw + fixed).reduce(Float(1)) { m, v in v.map { max(m, abs($0.low), abs($0.high)) } ?? m }
        let scale = [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000].first { $0 >= Double(peak) * 1.05 } ?? 20000
        func y(_ v: Double) -> CGFloat { size.height * (0.5 - 0.5 * v / scale) }

        for window in rates.faults[axis] where window.overlaps(range) {
            let a = CGFloat(window.lowerBound - range.lowerBound) / CGFloat(range.count) * size.width
            let b = CGFloat(window.upperBound - range.lowerBound) / CGFloat(range.count) * size.width
            context.fill(Path(CGRect(x: a, y: 0, width: max(b - a, 1), height: size.height)), with: .color(Theme.control))
        }
        for level in [-0.5, 0, 0.5] {
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y(level * scale))); $0.addLine(to: CGPoint(x: size.width, y: y(level * scale))) },
                           with: .color(Theme.line), lineWidth: 1)
        }
        for (series, color, thickness) in [(raw, Theme.rawSeries, 1.5), (fixed, Theme.repairedSeries, 2.0)] {
            var path = Path()
            for (c, v) in series.enumerated() {
                guard let v else { continue }
                let x = CGFloat(c) + 0.5
                let top = CGPoint(x: x, y: y(Double(v.high))), bottom = CGPoint(x: x, y: y(Double(v.low)))
                if c == 0 || series[c - 1] == nil { path.move(to: top) } else { path.addLine(to: top) }
                path.addLine(to: bottom)
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: thickness, lineJoin: .round))
        }
        for level in [-0.5, 0.5] {
            context.draw(Text("\(Format.number(level * scale, 0)) °/s").font(.system(size: 10)).foregroundStyle(Theme.secondary),
                         at: CGPoint(x: 4, y: y(level * scale) - 2), anchor: .bottomLeading)
        }
        let here = rates.positions.indices.contains(player.frame) ? rates.positions[player.frame] : 0
        let marker = pointer ?? CGFloat(here - range.lowerBound) / CGFloat(range.count) * size.width
        context.stroke(Path { $0.move(to: CGPoint(x: marker, y: 0)); $0.addLine(to: CGPoint(x: marker, y: size.height)) },
                       with: .color(Theme.secondary), lineWidth: 1)
    }

    private struct WidthKey: PreferenceKey {
        static let defaultValue: CGFloat = 1
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }
}
