// swift-tools-version: 6.0
// SwiftPM manifest for building with xtool (https://xtool.sh) on Linux, Windows or macOS.
// Xcode users can open Argent.xcodeproj instead; both build the same sources.

import PackageDescription

let package = Package(
    name: "Argent",
    platforms: [
        .iOS("26.0"),
    ],
    products: [
        // xtool packs the package's single library product as the app.
        .library(name: "Argent", targets: ["Argent"]),
    ],
    targets: [
        .target(
            name: "Argent",
            path: "Argent",
            // Asset catalogs need Apple's actool, which xtool does not have; the icon comes from xtool.yml.
            exclude: ["Resources/Assets.xcassets"],
            // Apple's Metal compiler is not available either: the shader source ships as a resource and is
            // compiled on the phone at launch (FrameRenderer.makeShaderLibrary).
            resources: [.copy("Render/Shaders.metal")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
