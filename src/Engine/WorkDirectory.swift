// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

/// Jedyne miejsce na pliki robocze. Katalog sesji znika razem z obiektem, a pozostałości po awarii
/// usuwa następne uruchomienie.
public final class WorkDirectory {
    public static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Keel", isDirectory: true)
    }

    public let url: URL

    public init() throws {
        let private700: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        let manager = FileManager.default
        try manager.createDirectory(at: Self.root, withIntermediateDirectories: true, attributes: private700)
        try manager.setAttributes(private700, ofItemAtPath: Self.root.path)
        url = Self.root.appendingPathComponent("\(getpid())-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: false, attributes: private700)
    }

    deinit { remove() }

    public func remove() { try? FileManager.default.removeItem(at: url) }

    /// Usuwa katalogi sesji, których proces już nie działa; z `own` także katalogi tego procesu.
    @discardableResult
    public static func purge(own: Bool = false) -> Int {
        var removed = 0
        for item in items {
            let owner = item.lastPathComponent.split(separator: "-").first.flatMap { pid_t($0) }
            let alive = owner.map { kill($0, 0) == 0 || errno == EPERM } ?? false
            guard !alive || (own && owner == getpid()) else { continue }
            if (try? FileManager.default.removeItem(at: item)) != nil { removed += 1 }
        }
        return removed
    }

    /// Miejsce zajęte przez pliki robocze w bajtach.
    public static var usedBytes: Int64 {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
        return (files?.allObjects as? [URL] ?? []).reduce(0) {
            $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }

    private static var items: [URL] {
        (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    }
}
