// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AppUpdateKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(
            name: "AppUpdateKit",
            targets: ["AppUpdateKit"]
        ),
    ],
    targets: [
        .target(
            name: "AppUpdateKit",
            path: "Sources/AppUpdateKit"
        ),
        .testTarget(
            name: "AppUpdateKitTests",
            dependencies: ["AppUpdateKit"],
            path: "Tests/AppUpdateKitTests"
        ),
    ]
)
