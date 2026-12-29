// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelNative

/// Jedyne miejsce na pliki robocze. Katalog eksportu znika razem z obiektem, a pozostałości po awarii usuwa następne uruchomienie.
public final class WorkDirectory {
    /// Ustawiane raz przy starcie: %LOCALAPPDATA%\Keel\Temp albo folder obok programu w wersji przenośnej.
    nonisolated(unsafe) public static var root = FileManager.default.temporaryDirectory.appendingPathComponent("Keel", isDirectory: true)

    public let url: URL

    public init() throws {
        // Czas startu obok numeru procesu, bo Windows szybko używa tych samych numerów ponownie.
        let name = "\(kn_process_id())-\(kn_process_start(kn_process_id()))-\(UUID().uuidString)"
        url = Self.root.appendingPathComponent(name, isDirectory: true)
        guard kn_private_directory(Self.root.path) == 0, kn_private_directory(url.path) == 0 else { throw EngineError.exportFailed(.writing) }
    }

    deinit { remove() }

    public func remove() { try? FileManager.default.removeItem(at: url) }

    /// Usuwa katalogi, których proces już nie działa; z `own` także katalogi tego procesu.
    @discardableResult
    public static func purge(own: Bool = false) -> Int {
        items.reduce(0) { removed, item in
            let parts = item.lastPathComponent.split(separator: "-")
            let owner = parts.first.flatMap { UInt32($0) } ?? 0, started = parts.dropFirst().first.flatMap { UInt64($0) } ?? 0
            let alive = owner != 0 && started != 0 && kn_process_start(owner) == started
            guard !alive || (own && owner == kn_process_id()) else { return removed }
            return removed + ((try? FileManager.default.removeItem(at: item)) == nil ? 0 : 1)
        }
    }

    /// Miejsce zajęte przez pliki robocze w bajtach.
    public static var usedBytes: Int64 {
        items.reduce(0) { sum, item in
            let files = (try? FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)) ?? []
            return files.reduce(sum) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.path))?[.size] as? NSNumber)?.int64Value ?? 0) }
        }
    }

    private static var items: [URL] {
        (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    }
}
