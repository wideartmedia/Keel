// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore
import KeelEngine
import Observation

enum Language: String, CaseIterable, Identifiable {
    case en, pl, de, es

    var id: String { rawValue }
    /// Nazwa języka zawsze w nim samym, żeby dało się go odnaleźć z każdego innego.
    var name: String { ["English", "Polski", "Deutsch", "Español"][Self.allCases.firstIndex(of: self)!] }
    var locale: Locale { Locale(identifier: ["en_US", "pl_PL", "de_DE", "es_ES"][Self.allCases.firstIndex(of: self)!]) }
}

/// Teksty interfejsu. Widok, który je czyta, odświeża się sam po zmianie języka.
@MainActor @Observable
final class Localizer {
    static let shared = Localizer()

    var language: Language {
        didSet {
            table = Self.load(language)
            UserDefaults.standard.set(language.rawValue, forKey: "language")
            Self.followInSystemPanels(language)
        }
    }
    private(set) var table: [String: String]
    @ObservationIgnored private let english = load(.en)

    private init() {
        let stored = UserDefaults.standard.string(forKey: "language").flatMap(Language.init) ?? .en
        (language, table) = (stored, Self.load(stored))
    }

    func text(_ key: String) -> String { table[key] ?? english[key] ?? key }

    /// Okna wyboru plików tłumaczy system; język czyta raz, przy starcie programu.
    private static func followInSystemPanels(_ language: Language) {
        UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
    }

    /// Wywoływane przed uruchomieniem interfejsu.
    static func prepare() {
        followInSystemPanels(UserDefaults.standard.string(forKey: "language").flatMap(Language.init) ?? .en)
    }

    private static func load(_ language: Language) -> [String: String] {
        guard let url = Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language.rawValue),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: String] ?? [:]
    }
}

/// Tekst w bieżącym języku; `{0}`, `{1}` to miejsca na wartości.
@MainActor func tr(_ key: String, _ values: String...) -> String { Message(key, values).text }

/// Komunikat zapamiętany bez języka, więc po jego zmianie nadal jest czytelny.
struct Message: Equatable {
    let key: String
    var values: [String] = []
    /// Klucz powodu wstawianego jako ostatnia wartość.
    var reason: String?

    init(_ key: String, _ values: [String] = [], reason: String? = nil) { (self.key, self.values, self.reason) = (key, values, reason) }

    init(_ error: Error) {
        switch error {
        case ClipError.unreadable: self.init("error.unreadable")
        case ClipError.notMP4: self.init("error.notMP4")
        case ClipError.noTelemetry: self.init("error.noTelemetry")
        case ClipError.damaged(let what): self.init("error.damaged", reason: "damage.\(String(describing: what))")
        case EngineError.noGPU: self.init("error.noGPU")
        case EngineError.renderFailed: self.init("error.renderFailed")
        case EngineError.folderNotWritable: self.init("error.folderNotWritable")
        case EngineError.cannotReplaceSource: self.init("error.cannotReplaceSource")
        case EngineError.noSpace(let needed): self.init("error.noSpace", ["\(needed / 1_000_000_000 + 1)"])
        case EngineError.exportFailed(.system(let text)): self.init("error.exportFailed", [text])
        case EngineError.exportFailed(let why): self.init("error.exportFailed", reason: "failure.\(String(describing: why))")
        default: self.init("error.other", [error.localizedDescription])
        }
    }

    @MainActor var text: String {
        let all = values + (reason.map { [Localizer.shared.text($0)] } ?? [])
        // Podział według znaczników, a nie kolejne zamiany: wartość może sama zawierać „{1}”.
        var parts = Localizer.shared.text(key).components(separatedBy: "{")
        for i in parts.indices.dropFirst() {
            let part = parts[i]
            if part.dropFirst().first == "}", let n = part.first?.wholeNumberValue, n < all.count { parts[i] = all[n] + part.dropFirst(2) }
            else { parts[i] = "{" + part }
        }
        return parts.joined()
    }
}

@MainActor extension CameraProfile {
    var modelName: String { model == .unknown ? tr("camera.unknown") : model.rawValue }
    var originName: String { tr("origin.\(origin.rawValue)") }
    var modeText: String { Format.localized(mode) }
}
