// swift-tools-version: 5.9
// This is a Skip (https://skip.dev) package,
// containing a Swift Package Manager project
// that will use the Skip build plugin to transpile the
// Swift Package, Sources, and Tests into an
// Android Gradle Project with Kotlin sources and JUnit tests.
import PackageDescription
import Foundation

// Set SKIP_ZERO=1 to build without Skip libraries
let zero = ProcessInfo.processInfo.environment["SKIP_ZERO"] != nil
let skipstone = !zero ? [Target.PluginUsage.plugin(name: "skipstone", package: "skip")] : []

let package = Package(
    name: "skip-bluetooth",
    defaultLocalization: "en",
    platforms: [.iOS(.v16), .macOS(.v13), .tvOS(.v16), .watchOS(.v9), .macCatalyst(.v16)],
    products: [
        .library(name: "SkipBluetooth", targets: ["SkipBluetooth"]),
    ],
    dependencies: [
        .package(url: "https://github.com/skiptools/skip.git", from: "1.2.32"),
        .package(url: "https://github.com/skiptools/skip-foundation.git", from: "1.2.18"),
    ],
    targets: [
        .target(
            name: "SkipBluetooth",
            dependencies: (zero ? [] : [
                .product(
                    name: "SkipFoundation",
                    package: "skip-foundation"
                ),
            ]
            ),
            resources: [.process("Resources")],
            plugins: skipstone
        ),
        .testTarget(name: "SkipBluetoothTests", dependencies: ["SkipBluetooth"] + (zero ? [] : [.product(name: "SkipTest", package: "skip")]), resources: [.process("Resources")], plugins: skipstone),
    ]
)

if ProcessInfo.processInfo.environment["SKIP_BRIDGE"] ?? "0" != "0" {
    package.dependencies += [.package(url: "https://github.com/skiptools/skip-bridge.git", "0.0.0"..<"2.0.0")]
    package.targets.forEach({ target in
        target.dependencies += [.product(name: "SkipBridge", package: "skip-bridge")]
    })
    // all library types must be dynamic to support bridging
    package.products = package.products.map({ product in
        guard let libraryProduct = product as? Product.Library else { return product }
        return .library(name: libraryProduct.name, type: .dynamic, targets: libraryProduct.targets)
    })
}

