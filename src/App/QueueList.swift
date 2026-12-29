// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import SwiftUI

/// Lista nagrań po lewej stronie okna.
struct QueueList: View {
    @Bindable var session: Session

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(tr("queue.title")).font(.system(size: 13, weight: .semibold))
                Text("\(session.clips.count)").monospacedDigit().foregroundStyle(Theme.secondary)
                Spacer()
                Button(tr("queue.add")) { session.chooseFiles() }.buttonStyle(ActionButtonStyle())
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(session.clips) { clip in
                        ClipRow(clip: clip, session: session)
                            .contextMenu {
                                Button(tr("queue.remove")) { session.remove(clip) }.disabled(session.exports.isRunning)
                            }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
        }
        .frame(width: 268)
        .background(Theme.panel)
    }
}

private struct ClipRow: View {
    @Bindable var clip: Clip
    let session: Session

    var body: some View {
        let active = session.active === clip
        HStack(spacing: 10) {
            if session.stage == .export {
                Toggle(tr("queue.choose"), isOn: $clip.isChosen).toggleStyle(NeutralToggleStyle(checkbox: true, showsLabel: false))
                    .onChange(of: clip.isChosen) { session.scope = .chosen }
            }
            content(active)
        }
        .padding(8)
        .background(active ? Theme.control : .clear, in: RoundedRectangle(cornerRadius: 7))
        .help(clip.name)
    }

    private func content(_ active: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                if let image = clip.thumbnail {
                    Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Theme.control
                }
            }
            .frame(width: 68, height: 51)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 3) {
                Text(clip.name).font(.system(size: 12, weight: active ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                Text(clip.summary).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                status
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { session.activate(clip) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { session.activate(clip) }
    }

    @ViewBuilder private var status: some View {
        if let export = session.exports.state(of: clip), session.exports.isRunning || session.stage == .export {
            switch export {
            case .waiting: note(tr("state.exportWaiting"))
            case .running(let fraction): progress(tr("state.exporting"), fraction)
            case .finished: note(tr("state.exported"))
            case .failed: note(tr("state.exportFailed"))
            case .cancelled: note(tr("state.exportCancelled"))
            }
        } else {
            switch clip.state {
            case .waiting: note(tr("state.waiting"))
            case .analyzing(_, let fraction): progress(tr("state.analyzing"), fraction)
            case .ready: note(tr("state.ready"))
            case .failed: note(tr("state.failed"))
            }
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.system(size: 11)).foregroundStyle(Theme.text) }

    private func progress(_ title: String, _ fraction: Double) -> some View {
        HStack(spacing: 6) {
            ProgressLine(fraction: fraction)
            Text("\(title) \(Format.percent(fraction))").font(.system(size: 11)).monospacedDigit().fixedSize()
        }
    }
}
