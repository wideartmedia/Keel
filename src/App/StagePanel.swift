// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AppKit
import KeelCore
import KeelEngine
import SwiftUI

/// Dolny panel z tym, co potrzebne na bieżącym etapie.
struct StagePanel: View {
    @Bindable var session: Session

    var body: some View {
        HStack(alignment: .center, spacing: 26) {
            switch session.stage {
            case .load: loadStage
            case .stabilize: if session.analysis != nil { stabilizeStage } else { pending }
            case .compare: if session.analysis != nil { compareStage } else { pending }
            case .export: exportStage
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 156)
        .background(Theme.panel)
    }

    private var pending: some View {
        Text(tr("pending")).foregroundStyle(Theme.secondary)
    }

    private func next(_ title: String, _ stage: Session.Stage) -> some View {
        Button(title) { session.stage = stage }.buttonStyle(ActionButtonStyle(prominent: true))
    }

    // MARK: 1. Import

    @ViewBuilder private var loadStage: some View {
        if let clip = session.active {
            Fact(title: tr("fact.clip"), value: clip.name)
            if let analysis = clip.analysis {
                Fact(title: tr("fact.image"), value: "\(analysis.clip.width) × \(analysis.clip.height), \(Format.rate(analysis.clip.frameRate))")
                Fact(title: tr("fact.length"), value: Format.time(analysis.duration))
                Fact(title: tr("fact.lens"), value: tr("optics.profile.value", analysis.profile.modelName, analysis.profile.originName))
                Fact(title: tr("fact.gyro"), value: gyro(analysis))
            } else {
                Fact(title: tr("fact.detected"), value: clip.summary)
            }
        }
        Spacer(minLength: 0)
        next(tr("next.stabilize"), .stabilize)
    }

    private func gyro(_ analysis: ClipAnalysis) -> String {
        guard analysis.usesSensor else { return tr("fact.gyro.skipped") }
        return tr(analysis.faults.isFaulty ? "fact.gyro.repaired" : "fact.gyro.healthy", tr("fact.gyro.\(analysis.revision.rawValue)"))
    }

    // MARK: 2. Stabilizacja

    @ViewBuilder private var stabilizeStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            ChoiceRow(options: Degree.allCases.map { ($0.rawValue, $0.title) }, selection: $session.settings.intensity)
            SliderRow(title: tr("intensity"), value: $session.settings.intensity, display: Format.percent(session.settings.intensity))
        }
        .frame(width: 344)
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 7) {
                Toggle(tr("lens.enabled"), isOn: $session.settings.lensEnabled).toggleStyle(NeutralToggleStyle())
                profileMenu
            }
            SliderRow(title: tr("lens.strength"), value: $session.settings.lensStrength, display: Format.percent(session.settings.lensStrength))
                .disabled(!session.settings.lensEnabled)
                .opacity(session.settings.lensEnabled ? 1 : 0.4)
        }
        .frame(minWidth: 240, maxWidth: 330)
        VStack(alignment: .leading, spacing: 14) {
            SliderRow(title: tr("horizon"), value: $session.settings.horizonLock,
                      display: session.settings.horizonLock > 0 ? Format.percent(session.settings.horizonLock) : tr("off"))
            margin
        }
        .frame(minWidth: 180, maxWidth: 240)
        .disabled(session.settings.intensity == 0)
        .opacity(session.settings.intensity == 0 ? 0.4 : 1)
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 10) {
            CropFact(report: session.active?.report)
            Button(tr("applyToAll")) { session.applyToAll() }.buttonStyle(ActionButtonStyle()).disabled(session.clips.count < 2)
            next(tr("next.compare"), .compare)
        }
    }

    private var margin: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(tr("zoom.limit")).foregroundStyle(Theme.secondary)
                Spacer()
                Toggle(tr("zoom.auto"), isOn: Binding(get: { session.settings.maxCrop == nil }, set: { session.settings.maxCrop = $0 ? nil : 0.25 }))
                    .toggleStyle(NeutralToggleStyle(checkbox: true))
                if let limit = session.settings.maxCrop { Text(Format.percent(limit)).monospacedDigit() }
            }
            .font(.system(size: 12))
            LevelSlider(value: Binding(get: { session.settings.maxCrop ?? 0.25 }, set: { session.settings.maxCrop = $0 }), range: 0.05...0.6)
                .disabled(session.settings.maxCrop == nil)
                .opacity(session.settings.maxCrop == nil ? 0.4 : 1)
                .accessibilityLabel(tr("zoom.limit"))
        }
    }

    private var profileMenu: some View {
        Menu {
            if let own = session.analysis?.profile {
                Button(tr("lens.automatic", label(own, own.origin == .file ? nil : own.originName))) { session.choose(nil) }
            }
            ForEach([CameraModel.pro, .lite, .wide], id: \.self) { model in
                Section(model.rawValue) {
                    ForEach(CameraProfile.catalog.filter { $0.model == model }) { profile in
                        Button(label(profile, nil)) { session.choose(profile) }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(current).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 12))
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 24)
            .background(Theme.control, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(tr("lens.profile"))
        .accessibilityLabel(tr("lens.profile"))
    }

    private var current: String {
        guard let analysis = session.analysis else { return "" }
        if let chosen = session.settings.profile { return label(chosen, tr("lens.manual")) }
        return label(analysis.profile, "\(Format.rate(analysis.clip.frameRate))")
    }

    private func label(_ profile: CameraProfile, _ note: String?) -> String {
        [profile.modelName, profile.modeText, "\(Format.number(profile.fieldOfView, 0))°", note].compactMap { $0 }.joined(separator: " • ")
    }

    // MARK: 3. Porównaj

    @ViewBuilder private var compareStage: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChoiceRow(options: Session.Comparison.allCases.map { ($0, $0.title) }, selection: $session.comparison)
            HStack(spacing: 12) {
                Text(session.comparison.hint).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                if session.comparison == .toggle {
                    Button(session.showsOriginal ? tr("compare.showResult") : tr("compare.showOriginal")) { session.showsOriginal.toggle() }
                        .buttonStyle(ActionButtonStyle())
                }
            }
            .frame(height: 28)
        }
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 12) {
            CropFact(report: session.active?.report)
            HStack {
                Button(tr("compare.change")) { session.stage = .stabilize }.buttonStyle(ActionButtonStyle())
                next(tr("next.export"), .export)
            }
        }
    }

    // MARK: 4. Eksport

    @ViewBuilder private var exportStage: some View {
        if session.exports.isRunning {
            // Czas pozostały odświeża się także wtedy, gdy postęp chwilowo stoi.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    Text(progressText).monospacedDigit()
                    ProgressLine(fraction: session.exports.fraction)
                }
            }
            Button(session.exports.isPaused ? tr("export.resume") : tr("export.pause")) { session.exports.togglePause() }.buttonStyle(ActionButtonStyle())
            Button(tr("export.cancel")) { session.exports.cancel() }.buttonStyle(ActionButtonStyle())
        } else {
            options
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 10) {
                outcome
                HStack {
                    Button(tr("export.comparison")) { session.exportComparison() }.buttonStyle(ActionButtonStyle()).disabled(session.analysis == nil)
                        .help(tr("export.comparison.hint"))
                    Button(count > 1 ? tr("export.startMany", "\(count)") : tr("export.start")) { session.export() }
                        .buttonStyle(ActionButtonStyle(prominent: true))
                        .disabled(count == 0)
                }
            }
        }
    }

    private var count: Int { session.targets(session.scope).count }

    private var progressText: String {
        let queue = session.exports, done = queue.jobs.filter { $0.fraction == 1 }.count
        let name = queue.jobs.first { if case .running = $0.state { return true }; return false }?.name ?? ""
        let total = Format.percent(queue.fraction)
        let text = queue.jobs.count > 1 ? tr("export.progressMany", "\(min(done + 1, queue.jobs.count))", "\(queue.jobs.count)", name, total)
            : tr("export.progress", name, total)
        return queue.isPaused ? tr("export.paused", text) : queue.remaining.map { tr("export.remaining", text, Format.duration($0)) } ?? text
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 9) {
            option(tr("export.files")) {
                ChoiceRow(options: [(.active, tr("scope.active")), (.chosen, tr("scope.chosen", "\(session.targets(.chosen).count)")),
                                    (.all, tr("scope.all", "\(session.targets(.all).count)"))], selection: $session.scope)
            }
            option(tr("export.quality")) {
                ChoiceRow(options: ExportSettings.Preset.allCases.map { ($0, tr("preset.\($0.rawValue)")) }, selection: $session.preset)
                Text(tr("preset.\(session.preset.rawValue).text")).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2)
            }
            option(tr("export.folder")) {
                Button(session.folder?.lastPathComponent ?? tr("export.chooseFolder")) { session.chooseFolder() }.buttonStyle(ActionButtonStyle(compact: true))
                if session.targets(session.scope).contains(where: \.hasLocation) {
                    Toggle(tr("export.keepLocation"), isOn: $session.keepsLocation).toggleStyle(NeutralToggleStyle(checkbox: true))
                }
            }
        }
    }

    private func option(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(width: 54, alignment: .leading)
            content()
        }
    }

    @ViewBuilder private var outcome: some View {
        let queue = session.exports
        if let failure = queue.failures.first {
            Text(tr("export.failure", failure.name, failure.reason.text)).font(.system(size: 12)).multilineTextAlignment(.trailing).lineLimit(3)
                .frame(maxWidth: 300, alignment: .trailing)
        } else if let last = queue.finished.last {
            HStack {
                Text(queue.finished.count == 1 ? tr("export.saved", last.lastPathComponent) : tr("export.savedMany", "\(queue.finished.count)"))
                    .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Button(tr("export.reveal")) { NSWorkspace.shared.activateFileViewerSelecting(queue.finished) }.buttonStyle(ActionButtonStyle(compact: true))
            }
        } else {
            Text(tr("export.size", Format.size(session.expectedSize))).font(.system(size: 12)).foregroundStyle(Theme.secondary).monospacedDigit()
        }
    }
}

private struct Fact: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            Text(value).lineLimit(2).truncationMode(.middle)
        }
    }
}

private struct CropFact: View {
    let report: PlanReport?

    var body: some View {
        if let report {
            Text(tr("zoom.used", Format.percent(report.meanCrop), Format.percent(report.maxCrop)))
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.trailing).frame(width: 190, alignment: .trailing).fixedSize(horizontal: false, vertical: true)
        }
    }
}
