// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Loomaion",
    platforms: [.macOS("15.0")],
    targets: [
        .executableTarget(
            name: "Loomaion",
            path: "Sources/Loomaion",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ]
)
