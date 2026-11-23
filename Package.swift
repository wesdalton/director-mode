// swift-tools-version: 6.2
// Test harness for the platform-independent Director domain sources that also compile into the app target.
import PackageDescription

let package = Package(
    name: "DirectorDomain",
    platforms: [.macOS(.v15), .iOS(.v18)],
    targets: [
        .target(
            name: "DirectorDomain",
            path: "Director Mode/Domain",
            swiftSettings: [.define("DIRECTOR_DEMO")]
        ),
        .testTarget(
            name: "DirectorDomainTests",
            dependencies: ["DirectorDomain"],
            path: "Tests/DirectorDomainTests",
            swiftSettings: [.define("DIRECTOR_DEMO")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
