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
        .executableTarget(name: "keelinspect", dependencies: ["KeelCore", "KeelEngine"], path: "tools/KeelInspect")
    ],
    swiftLanguageModes: [.v5]
)
