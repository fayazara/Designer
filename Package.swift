// swift-tools-version: 6.2
import PackageDescription

// Compile the app's actual render and export sources without launching the document UI.
let package = Package(
    name: "DesignerRendering",
    platforms: [.macOS("27.2")],
    targets: [
        .target(name: "DesignerRendering", path: "Designer",
                exclude: ["Assets.xcassets", "Canvas", "Editor", "UI", "DesignerApp.swift"],
                swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "RenderingTests", dependencies: ["DesignerRendering"], path: "Tests",
                    swiftSettings: [.defaultIsolation(MainActor.self)])
    ],
    swiftLanguageModes: [.v5]
)
