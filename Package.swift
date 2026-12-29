// swift-tools-version:6.0
// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import PackageDescription

let package = Package(
    name: "Keel",
    platforms: [.macOS(.v14)],
    targets: [
        // Rdzeń bez frameworków Apple: tylko Swift i Foundation, przenośny na Windows.
        .target(name: "KeelCore", path: "src/Core"),
        .target(name: "KeelEngine", dependencies: ["KeelCore"], path: "src/Engine"),
        .executableTarget(name: "Keel", dependencies: ["KeelCore", "KeelEngine"], path: "src/App"),
        .executableTarget(name: "keelinspect", dependencies: ["KeelCore", "KeelEngine"], path: "tools/KeelInspect"),
        .target(name: "KeelFixtures", dependencies: ["KeelCore"], path: "tests/Fixtures"),
        .testTarget(name: "KeelCoreTests", dependencies: ["KeelCore", "KeelFixtures"], path: "tests/Core")
    ],
    swiftLanguageModes: [.v5]
)

#if os(Windows)
// Na Windows ten sam rdzeń i testy, a zamiast warstwy macOS biblioteka DLL dla programu z windows/App.
let shared = ["KeelCore", "KeelFixtures", "KeelCoreTests"]
package.platforms = nil
package.products = [.library(name: "KeelEngine", type: .dynamic, targets: ["KeelWindows"])]
package.targets = package.targets.filter { shared.contains($0.name) } + [
    .target(name: "KeelNative", path: "windows/Native", cxxSettings: [.define("UNICODE"), .define("NOMINMAX"), .define("WIN32_LEAN_AND_MEAN")],
            linkerSettings: ["d3d11", "dxgi", "d3dcompiler", "mf", "mfplat", "mfreadwrite", "mfuuid", "ole32", "oleaut32", "propsys", "gdi32", "user32", "advapi32"]
                .map { .linkedLibrary($0) }),
    .target(name: "KeelWindows", dependencies: ["KeelCore", "KeelNative"], path: "windows/Engine"),
    .target(name: "KeelTestMovie", path: "windows/Tests/Movie", cxxSettings: [.define("UNICODE"), .define("NOMINMAX")]),
    .testTarget(name: "KeelWindowsTests", dependencies: ["KeelWindows", "KeelNative", "KeelFixtures", "KeelTestMovie"], path: "windows/Tests/Engine")
]
package.cxxLanguageStandard = .cxx17
#endif
