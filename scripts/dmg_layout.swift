// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.
//
// Zapisuje układ okna obrazu dysku (.DS_Store): tło, wielkość okna i położenie ikon. Dzięki temu budowanie
// nie steruje Finderem i nie wymaga dodatkowych uprawnień.
// Usage: swift dmg_layout.swift VOLUME BACKGROUND

import CoreServices
import Foundation

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

/// Stary format aliasu jest wciąż jedynym, który Finder czyta z ustawień widoku; Swift nie udostępnia już tej funkcji.
func alias(_ path: String) -> Data? {
    typealias Create = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>, UInt32, UnsafeMutablePointer<OpaquePointer?>, UnsafeMutablePointer<UInt8>?) -> Int16
    typealias Size = @convention(c) (OpaquePointer) -> Int
    guard let library = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY),
          let create = dlsym(library, "FSNewAliasFromPath"), let size = dlsym(library, "GetAliasSize") else { return nil }
    var handle: OpaquePointer?
    guard unsafeBitCast(create, to: Create.self)(nil, path, 0, &handle, nil) == 0, let handle else { return nil }
    let count = unsafeBitCast(size, to: Size.self)(handle)
    guard count > 0, let bytes = UnsafePointer<UnsafeRawPointer?>(handle).pointee else { return nil }
    return Data(bytes: bytes, count: count)
}

extension Data {
    mutating func append(_ value: Int) { Swift.withUnsafeBytes(of: UInt32(value).bigEndian) { append(contentsOf: $0) } }
    mutating func append(_ text: String) { append(contentsOf: Array(text.utf8)) }
    mutating func pad(to count: Int) { append(Data(count: Swift.max(count - self.count, 0))) }
}

func record(_ name: String, _ key: String, _ value: Data) -> Data {
    var data = Data()
    data.append(name.utf16.count)
    data.append(name.data(using: .utf16BigEndian)!)
    data.append(key + "blob")
    data.append(value.count)
    return data + value
}

func plist(_ values: [String: Any]) -> Data {
    guard let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0) else { fail("Cannot write the window layout") }
    return data
}

func place(_ x: Int, _ y: Int) -> Data {
    var data = Data()
    for value in [x, y, 0xffff_ffff, 0xffff_0000] { data.append(value) }
    return data
}

guard CommandLine.arguments.count == 3 else { fail("Usage: dmg_layout.swift VOLUME BACKGROUND") }
let volume = URL(fileURLWithPath: CommandLine.arguments[1]), background = URL(fileURLWithPath: CommandLine.arguments[2])
guard let picture = alias(background.path), let bookmark = try? background.bookmarkData() else { fail("Cannot reference the background") }

let window = plist(["WindowBounds": "{{360, 240}, {660, 428}}", "ShowSidebar": false, "ShowToolbar": false, "ShowStatusBar": false,
                    "ShowPathbar": false, "ShowTabView": false, "ContainerShowSidebar": false, "PreviewPaneVisibility": false])
let icons = plist(["viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": 112.0, "textSize": 13.0, "labelOnBottom": true,
                   "showItemInfo": false, "showIconPreview": false, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
                   "scrollPositionX": 0.0, "scrollPositionY": 0.0, "backgroundType": 2, "backgroundImageAlias": picture,
                   "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0])
// Wpisy muszą być posortowane po nazwie i kluczu.
let records = [record(".", "bwsp", window), record(".", "icvp", icons), record(".", "pBBk", bookmark),
               record("Applications", "Iloc", place(495, 190)), record("Keel.app", "Iloc", place(165, 190))]

// Drzewo z jednym liściem. Blok o rozmiarze 2^k leży pod adresem 2^k, więc lista wolnych bloków jest z góry znana.
var leaf = Data()
leaf.append(0)
leaf.append(records.count)
records.forEach { leaf.append($0) }
guard leaf.count <= 4096 else { fail("The window layout is too long") }
leaf.pad(to: 4096)

var tree = Data()
for value in [2, 0, records.count, 1, 4096] { tree.append(value) }
tree.pad(to: 32)

var root = Data()
root.append(3)
root.append(0)
for block in [2048 | 11, 32 | 5, 4096 | 12] { root.append(block) }
root.pad(to: 8 + 4 * 256)
root.append(1)
root.append(Data([4]))
root.append("DSDB")
root.append(1)
for power in 0..<32 {
    let free = (6...10).contains(power) || (13...30).contains(power)
    root.append(free ? 1 : 0)
    if free { root.append(1 << power) }
}
root.pad(to: 2048)

var file = Data()
file.append(1)
file.append("Bud1")
for value in [2048, 2048, 2048] { file.append(value) }
file.pad(to: 4 + 32)
file.append(tree)
file.pad(to: 4 + 2048)
file.append(root)
file.append(leaf)
do { try file.write(to: volume.appendingPathComponent(".DS_Store")) } catch { fail("Cannot write the window layout") }
