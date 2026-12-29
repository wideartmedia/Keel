// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AppKit
import KeelEngine
import SwiftUI

@main
struct KeelApp: App {
    init() { Localizer.prepare() }

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Keel", id: "main") {
            MainWindow(session: delegate.session).preferredColorScheme(.dark)
        }
        .defaultSize(width: 1280, height: 900)
        .commands { KeelCommands(session: delegate.session, language: Localizer.shared.language) }
        Window(tr("about.title"), id: "about") {
            AboutView().preferredColorScheme(.dark).navigationTitle(tr("about.title"))
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
    }
}

/// Menu systemowe zmienia język dopiero po ponownym starcie, dlatego program ma własne pozycje.
private struct KeelCommands: Commands {
    let session: Session
    /// Zmiana tej wartości buduje menu od nowa.
    let language: Language
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) { Button(tr("menu.about")) { openWindow(id: "about") } }
        CommandGroup(replacing: .appSettings) { Menu(tr("language")) { LanguagePicker() } }
        CommandGroup(replacing: .systemServices) {}
        CommandGroup(replacing: .appVisibility) {
            Button(tr("menu.hide")) { NSApp.hide(nil) }.keyboardShortcut("h")
            Button(tr("menu.hideOthers")) { NSApp.hideOtherApplications(nil) }.keyboardShortcut("h", modifiers: [.command, .option])
            Button(tr("menu.showAll")) { NSApp.unhideAllApplications(nil) }
        }
        CommandGroup(replacing: .appTermination) { Button(tr("menu.quit")) { NSApp.terminate(nil) }.keyboardShortcut("q") }
        CommandGroup(replacing: .newItem) { FileCommands(session: session) }
        CommandGroup(replacing: .saveItem) { Button(tr("menu.close")) { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w") }
        CommandGroup(replacing: .undoRedo) {}
        CommandGroup(replacing: .pasteboard) {}
        CommandGroup(replacing: .windowSize) { WindowCommands() }
        Group {
            CommandGroup(replacing: .windowList) {}
            CommandGroup(replacing: .windowArrangement) {}
            CommandGroup(replacing: .singleWindowList) {}
            CommandGroup(replacing: .help) {}
            CommandMenu(tr("menu.preview")) { PreviewCommands(session: session) }
        }
    }
}

private struct WindowCommands: View {
    var body: some View {
        Button(tr("menu.minimize")) { NSApp.keyWindow?.performMiniaturize(nil) }.keyboardShortcut("m")
        Button(tr("menu.zoom")) { NSApp.keyWindow?.performZoom(nil) }
    }
}

private struct FileCommands: View {
    let session: Session

    var body: some View {
        Button(tr("menu.add")) { session.chooseFiles() }.keyboardShortcut("o")
        Button(tr("menu.export")) { session.stage = .export; session.export() }
            .keyboardShortcut("e")
            .disabled(session.targets(session.scope).isEmpty || session.exports.isRunning)
    }
}

private struct PreviewCommands: View {
    let session: Session

    var body: some View {
        Group {
            Button(session.player.isPlaying ? tr("transport.pause") : tr("transport.play")) { session.player.toggle() }.keyboardShortcut(.space, modifiers: [])
            Button(tr("menu.nextFrame")) { session.player.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button(tr("menu.previousFrame")) { session.player.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Divider()
            Button(session.showsOriginal ? tr("compare.showResult") : tr("compare.showOriginal")) {
                let original = session.showsOriginal
                (session.stage, session.comparison) = (.compare, .toggle)
                session.showsOriginal = !original
            }
            .keyboardShortcut("b", modifiers: [])
            Button(session.isMagnified ? tr("menu.fit") : tr("menu.magnify")) { session.isMagnified.toggle() }.keyboardShortcut("z", modifiers: [])
            Divider()
            Button(tr("menu.in")) { session.mark(start: true) }.keyboardShortcut("i", modifiers: [])
            Button(tr("menu.out")) { session.mark(start: false) }.keyboardShortcut("o", modifiers: [])
            Button(tr("transport.clear")) { session.clearMarks() }.keyboardShortcut("x", modifiers: []).disabled(session.active?.marks == nil)
        }
        .disabled(session.analysis == nil)
        Divider()
        Button(session.showsDiagnostics ? tr("diagnostics.hide") : tr("diagnostics.show")) { session.showsDiagnostics.toggle() }
            .keyboardShortcut("d")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = Session()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // Pozostałości po poprzednim uruchomieniu przerwanym awarią.
        WorkDirectory.purge()
    }

    /// Menu najwyższego poziomu tworzy system w języku ze startu programu. Tytuły podążają za wyborem użytkownika,
    /// a puste menu Edycja, Widok i Pomoc są ukryte.
    func applicationDidUpdate(_ notification: Notification) {
        guard let items = NSApp.mainMenu?.items, items.count > 4 else { return }
        for (n, item) in items.enumerated() where n > 0 {
            let title = n == 1 ? tr("menu.file") : item.submenu === NSApp.windowsMenu ? tr("menu.window") : nil
            if let title, item.title != title {
                item.title = title
                item.submenu?.title = title
            }
            let hidden = title == nil && item.title != tr("menu.preview")
            if item.isHidden != hidden { item.isHidden = hidden }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        session.add(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if session.exports.isRunning {
            let alert = NSAlert()
            alert.messageText = tr("quit.title")
            alert.informativeText = tr("quit.text")
            alert.addButton(withTitle: tr("quit.continue"))
            alert.addButton(withTitle: tr("quit.confirm"))
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        Task {
            await session.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
