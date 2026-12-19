// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MovieBuffServer",
    platforms: [
        .macOS(.v13),
        // Not deployed to iOS; declared so Xcode's iOS-destination index builds
        // satisfy APNSCore's iOS 16 minimum.
        .iOS(.v16),
    ],
    dependencies: [
        .package(url: "https://github.com/vapor/vapor.git", from: "4.92.0"),
        .package(url: "https://github.com/vapor/fluent.git", from: "4.9.0"),
        .package(url: "https://github.com/vapor/fluent-sqlite-driver.git", from: "4.6.0"),
        .package(url: "https://github.com/vapor/fluent-postgres-driver.git", from: "2.8.0"),
        .package(url: "https://github.com/vapor/apns.git", from: "4.0.0"),
        .package(url: "https://github.com/apple/app-store-server-library-swift.git", from: "6.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "App",
            dependencies: [
                .product(name: "Vapor", package: "vapor"),
                .product(name: "Fluent", package: "fluent"),
                .product(name: "FluentSQLiteDriver", package: "fluent-sqlite-driver"),
                .product(name: "FluentPostgresDriver", package: "fluent-postgres-driver"),
                .product(name: "VaporAPNS", package: "apns"),
                .product(name: "AppStoreServerLibrary", package: "app-store-server-library-swift"),
            ],
            resources: [
                // Apple Root CA — G3, used to validate the App Store JWS signing chain.
                .copy("Certs/AppleRootCA-G3.cer"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("DisallowInputAndLatinScriptEscape"),
                .enableUpcomingFeature("ExistentialAny"),
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ]
)
