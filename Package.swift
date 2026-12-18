// swift-tools-version:5.10
import PackageDescription

var targets: [Target] = [
    .target(name: "NookCore"),
    .testTarget(name: "NookCoreTests", dependencies: ["NookCore"]),
]
var products: [Product] = [
    .library(name: "NookCore", targets: ["NookCore"]),
]

#if os(macOS)
// The app itself needs AppKit, so it only exists when building on a Mac.
// NookCore (pure logic) also builds and tests on Linux.
targets.append(.executableTarget(
    name: "ClaudeNook",
    dependencies: ["NookCore"],
    linkerSettings: [
        .linkedFramework("AppKit"),
        .linkedFramework("IOKit"),
        .linkedFramework("CoreAudio"),
        .linkedFramework("EventKit"),
        .linkedFramework("ServiceManagement"),
        .linkedFramework("WebKit"),
        .linkedFramework("Security"),
    ]
))
products.append(.executable(name: "ClaudeNook", targets: ["ClaudeNook"]))
#endif

let package = Package(
    name: "ClaudeNook",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
