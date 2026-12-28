// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "JetpackAPI",
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.26.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.0.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.0.0"),
    ],
    targets: [
        .target(
            name: "CArgon2",
            linkerSettings: [
                .linkedLibrary(":libargon2.so.1", .when(platforms: [.linux])),
                .linkedLibrary("argon2", .when(platforms: [.macOS])),
            ]
        ),
        .target(
            name: "CSodium",
            linkerSettings: [
                .linkedLibrary(":libsodium.so.23", .when(platforms: [.linux])),
                .linkedLibrary("sodium", .when(platforms: [.macOS])),
            ]
        ),
        .executableTarget(
            name: "JetpackAPI",
            dependencies: [
                "CArgon2", "CSodium",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ],
            resources: [.copy("verify.py")]
        ),
        .testTarget(
            name: "JetpackAPITests",
            dependencies: [
                "JetpackAPI",
                .product(name: "HummingbirdTesting", package: "hummingbird"),
            ]
        ),
    ]
)