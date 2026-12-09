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
    targets: [
        .target(
            name: "OpenPasteCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "OpenPaste",
            dependencies: ["OpenPasteCore"],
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
