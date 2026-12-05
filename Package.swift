// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "DiskSizeTracer",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "DiskSizeCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "DiskSizeTracer",
            dependencies: ["DiskSizeCore"]
        ),
        // Xcode 없이(CLT만) 동작하는 검증 러너: `swift run CoreChecks`
        .executableTarget(
            name: "CoreChecks",
            dependencies: ["DiskSizeCore"]
        ),
    ]
)
