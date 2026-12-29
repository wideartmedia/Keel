// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import KeelCore
import KeelEngine
import SwiftUI

struct MainWindow: View {
    @Bindable var session: Session

    var body: some View {
        VStack(spacing: 0) {
            StageBar(session: session)
            Divider().overlay(Theme.line)
            HStack(spacing: 0) {
                if !session.clips.isEmpty {
                    QueueList(session: session)
                    Divider().overlay(Theme.line)
                }
                VStack(spacing: 0) {
                    PreviewArea(session: session)
                    if session.analysis != nil { Transport(session: session, player: session.player) }
                }
                if session.showsDiagnostics {
                    Divider().overlay(Theme.line)
                    DiagnosticsDrawer(session: session).frame(width: 372).transition(.move(edge: .trailing))
                }
            }
            if !session.clips.isEmpty {
                Divider().overlay(Theme.line)
                StagePanel(session: session)
            }
        }
        .background(Theme.window)
        .foregroundStyle(Theme.text)
        .font(.system(size: 13))
        .frame(minWidth: 1160, minHeight: 740)
        .dropDestination(for: URL.self) { urls, _ in
            session.add(urls)
            return true
        }
        .alert(tr("alert.title"), isPresented: Binding(get: { session.problem != nil }, set: { if !$0 { session.problem = nil } })) {
            Button(tr("alert.close"), role: .cancel) {}
        } message: {
            Text(session.problem?.text ?? "")
        }
    }
}

/// Pasek etapów: jedyna nawigacja programu.
private struct StageBar: View {
    @Bindable var session: Session

    var body: some View {
        ZStack {
            HStack(spacing: 10) {
                ForEach(Session.Stage.allCases) { stage in
                    let active = session.stage == stage
                    let open = stage == .load || !session.clips.isEmpty
                    if stage != .load {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.secondary)
                            .accessibilityHidden(true)
                    }
                    Button { session.stage = stage } label: {
                        Text("\(stage.rawValue). \(stage.title)")
                            .font(.system(size: 13, weight: active ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .foregroundStyle(active ? Theme.onSelected : Theme.text)
                            .background(active ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!open)
                    .opacity(open ? 1 : 0.4)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            HStack(spacing: 9) {
                KeelMark().frame(width: 20, height: 20).accessibilityHidden(true)
                Text("Keel").font(.system(size: 15, weight: .semibold))
                Spacer()
                LanguageMenu()
                Button(session.showsDiagnostics ? tr("diagnostics.hide") : tr("diagnostics.show")) {
                    withAnimation(.easeOut(duration: 0.18)) { session.showsDiagnostics.toggle() }
                }
                .buttonStyle(ActionButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Theme.panel)
    }
}

struct LanguagePicker: View {
    var body: some View {
        @Bindable var localizer = Localizer.shared
        Picker(tr("language"), selection: $localizer.language) {
            ForEach(Language.allCases) { Text($0.name).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

/// Skrót języka w górnym pasku; nazwy na liście są w swoich językach.
private struct LanguageMenu: View {
    var body: some View {
        let localizer = Localizer.shared
        Menu { LanguagePicker() } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe").font(.system(size: 12))
                Text(localizer.language.rawValue.uppercased()).font(.system(size: 12))
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Theme.control, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(tr("language"))
        .accessibilityLabel(tr("language"))
        .accessibilityValue(localizer.language.name)
    }
}

private struct PreviewArea: View {
    @Bindable var session: Session
    @Environment(\.displayScale) private var displayScale
    @State private var grabbed: CGPoint?
    @State private var movesDivider = false

    var body: some View {
        ZStack {
            Color(white: Theme.previewLevel)
            if let clip = session.active {
                switch clip.state {
                case .ready: if let plan = clip.plan { preview(plan) }
                case .waiting: Text(tr("preview.waiting")).foregroundStyle(Theme.secondary)
                case .analyzing(let step, let fraction):
                    VStack(spacing: 14) {
                        Text(tr("analysis.\(step.rawValue)")).font(.system(size: 15, weight: .medium))
                        ProgressLine(fraction: fraction).frame(width: 280)
                        Text(clip.name).foregroundStyle(Theme.secondary)
                    }
                case .failed(let reason):
                    VStack(spacing: 14) {
                        Text(tr("preview.failed")).font(.system(size: 15, weight: .medium))
                        Text(reason.text).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                        HStack {
                            Button(tr("preview.retry")) { session.analyzeAgain(clip) }.buttonStyle(ActionButtonStyle())
                            Button(tr("queue.remove")) { session.remove(clip) }.buttonStyle(ActionButtonStyle())
                        }
                    }
                }
            } else {
                DropPrompt(session: session)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private func preview(_ plan: StabilizationPlan) -> some View {
        GeometryReader { area in
            let zoom = session.isMagnified && session.canMagnify ? 1.0 : nil
            let image = CGSize(width: plan.width, height: plan.height)
            let layout = PreviewRenderer.layout(session.previewMode, view: area.size, image: image, gap: 8,
                                                magnification: zoom.map { $0 / displayScale }, focus: session.focus)
            ZStack(alignment: .topLeading) {
                PreviewView(player: session.player, plan: plan, mode: session.previewMode, divider: session.divider,
                            magnification: zoom, focus: session.focus)
                labels(layout)
                if session.stage == .compare { QuickSettings(session: session) }
            }
            .contentShape(Rectangle())
            .gesture(drag(area.size, layout))
        }
    }

    @ViewBuilder private func labels(_ layout: PreviewRenderer.Layout) -> some View {
        if session.stage == .compare {
            let before = layout.before.intersection(layout.cells.before), after = layout.after.intersection(layout.cells.after)
            switch session.previewMode {
            case .split:
                tag(tr("label.before"), at: CGPoint(x: before.minX, y: before.minY), leading: true)
                tag(tr("label.after"), at: CGPoint(x: before.maxX, y: before.minY), leading: false)
            case .sideBySide:
                tag(tr("label.before"), at: CGPoint(x: before.minX, y: before.minY), leading: true)
                tag(tr("label.after"), at: CGPoint(x: after.minX, y: after.minY), leading: true)
            case .before: tag(tr("label.before"), at: CGPoint(x: before.minX, y: before.minY), leading: true)
            case .after: tag(tr("label.after"), at: CGPoint(x: after.minX, y: after.minY), leading: true)
            case .crop: EmptyView()
            }
        }
    }

    private func tag(_ text: String, at corner: CGPoint, leading: Bool) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Color(white: 0, opacity: 0.6), in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
            .alignmentGuide(.leading) { size in leading ? -(corner.x + 10) : size.width + 10 - corner.x }
            .alignmentGuide(.top) { _ in -(corner.y + 10) }
            .allowsHitTesting(false)
    }

    /// Przeciąganie przesuwa linię podziału, a w powiększeniu także obraz.
    private func drag(_ area: CGSize, _ layout: PreviewRenderer.Layout) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                let magnified = session.isMagnified && session.canMagnify
                if grabbed == nil {
                    grabbed = session.focus
                    let split = session.stage == .compare && session.comparison == .split
                    movesDivider = split && (!magnified || abs(drag.startLocation.x - session.divider * area.width) < 24)
                    if session.stage == .compare, session.comparison == .toggle { session.showsOriginal = true }
                }
                if movesDivider {
                    let limits = layout.before.intersection(CGRect(origin: .zero, size: area))
                    session.divider = min(max(drag.location.x, limits.minX), limits.maxX) / area.width
                } else if magnified, let grabbed {
                    session.focus = CGPoint(x: min(max(grabbed.x - drag.translation.width / layout.before.width, 0), 1),
                                            y: min(max(grabbed.y - drag.translation.height / layout.before.height, 0), 1))
                }
            }
            .onEnded { _ in
                grabbed = nil
                if session.comparison == .toggle { session.showsOriginal = false }
            }
    }
}

/// Wysuwany panel z dwoma suwakami, dostępny podczas porównywania.
private struct QuickSettings: View {
    @Bindable var session: Session

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if session.showsQuickSettings {
                VStack(spacing: 14) {
                    SliderRow(title: tr("intensity"), value: $session.settings.intensity, display: Format.percent(session.settings.intensity))
                    SliderRow(title: tr("lens.enabled"), value: Binding(
                        get: { session.settings.lensEnabled ? session.settings.lensStrength : 0 },
                        set: { (session.settings.lensStrength, session.settings.lensEnabled) = ($0, $0 > 0) }),
                              display: session.settings.lensEnabled ? Format.percent(session.settings.lensStrength) : tr("off"))
                }
                .padding(14)
                .frame(width: 232)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
            }
            Button(session.showsQuickSettings ? tr("quick.hide") : tr("quick.show")) {
                withAnimation(.easeOut(duration: 0.18)) { session.showsQuickSettings.toggle() }
            }
            .buttonStyle(ActionButtonStyle())
        }
        .padding(10)
        // Dół podglądu, bo u góry leżą napisy przed i po.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }
}

private struct DropPrompt: View {
    let session: Session

    var body: some View {
        VStack(spacing: 16) {
            Text(tr("drop.title")).font(.system(size: 20, weight: .medium))
            Text(tr("drop.text"))
                .foregroundStyle(Theme.secondary)
            Button(tr("drop.button")) { session.chooseFiles() }.buttonStyle(ActionButtonStyle(prominent: true))
        }
        .padding(48)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.control, style: StrokeStyle(lineWidth: 1.5, dash: [7, 6])))
    }
}

struct ProgressLine: View {
    let fraction: Double

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule().fill(Theme.selected).frame(width: max(area.size.width * min(max(fraction, 0), 1), 4))
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel(tr("progress"))
        .accessibilityValue(Format.percent(fraction))
    }
}

private struct Transport: View {
    @Bindable var session: Session
    let player: ClipPlayer

    var body: some View {
        HStack(spacing: 12) {
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 14)).frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? tr("transport.pause") : tr("transport.play"))
            LevelSlider(value: Binding(get: { Double(player.frame) }, set: { player.seek(Int($0.rounded())) }),
                        range: 0...Double(max(player.count - 1, 1)),
                        highlight: player.loop.map { Double($0.lowerBound)...Double(max($0.upperBound - 1, $0.lowerBound + 1)) })
                .accessibilityLabel(tr("transport.position"))
            Text("\(Format.time(Double(player.frame) / player.rate)) / \(Format.time(Double(player.count) / player.rate))")
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondary).fixedSize()
            small("In", tr("transport.in")) { session.mark(start: true) }
            small("Out", tr("transport.out")) { session.mark(start: false) }
            if player.loop != nil { small(tr("transport.clear"), tr("transport.clear.hint")) { session.clearMarks() } }
            small(session.isMagnified ? tr("transport.fit") : Format.percent(1), tr("transport.zoom.hint")) { session.isMagnified.toggle() }
                .disabled(!session.canMagnify)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Theme.panel)
    }

    private func small(_ title: String, _ hint: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(ActionButtonStyle(compact: true)).help(hint).accessibilityHint(hint)
    }
}
