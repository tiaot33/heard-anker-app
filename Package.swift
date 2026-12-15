// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "HeardAnker",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "OpenBeanKit", targets: ["OpenBeanKit"]),
        .library(name: "HeardSyncKit", targets: ["HeardSyncKit"]),
        .executable(name: "openbean", targets: ["openbean"]),
    ],
    targets: [
        .target(name: "OpenBeanKit"),
        .target(name: "HeardSyncKit", dependencies: ["OpenBeanKit"]),
        .executableTarget(
            name: "openbean",
            dependencies: ["OpenBeanKit"],
            linkerSettings: [
                // macOS CLI without app bundle needs embedded Info.plist for CoreBluetooth usage description
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                              "-Xlinker", "__info_plist", "-Xlinker", "Support/Info.plist"],
                             .when(platforms: [.macOS])),
            ]
        ),
        .testTarget(name: "OpenBeanKitTests", dependencies: ["OpenBeanKit"]),
        .testTarget(name: "HeardSyncKitTests", dependencies: ["HeardSyncKit", "OpenBeanKit"]),
    ]
)
