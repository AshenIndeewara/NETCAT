// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NETCAT",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "NETCAT", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "NETCATTests", dependencies: ["NETCAT"]),
    ]
)
