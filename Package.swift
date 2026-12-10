// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenPaste",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "OpenPasteCore",
            targets: ["OpenPasteCore"]
        ),
        .executable(
            name: "OpenPaste",
            targets: ["OpenPaste"]
        )
    ],
    dependencies: [
        // Pin to 1.15.0: >=1.16.0 uses Xcode-only #Preview macro (PreviewsMacros) not present in CommandLineTools
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts.git", exact: "1.15.0"),
        .package(url: "https://github.com/Clipy/Sauce.git", from: "2.4.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        .target(
            name: "OpenPasteCore",
            dependencies: [
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Sauce", package: "Sauce"),
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("LinkPresentation"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "OpenPaste",
            dependencies: [
                "OpenPasteCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .executableTarget(
            name: "OpenPasteSelfTest",
            dependencies: ["OpenPasteCore"]
        )
    ],
    swiftLanguageModes: [.v5]
)
