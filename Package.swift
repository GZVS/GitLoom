// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GitLoom",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "GitLoomCore",
            targets: ["GitLoomCore"]
        ),
        .library(
            name: "GitLoomUI",
            targets: ["GitLoomUI"]
        ),
        .executable(
            name: "GitLoomApp",
            targets: ["GitLoomApp"]
        )
    ],
    targets: [
        .target(
            name: "GitLoomCore"
        ),
        .target(
            name: "GitLoomUI",
            dependencies: ["GitLoomCore"]
        ),
        .executableTarget(
            name: "GitLoomApp",
            dependencies: ["GitLoomCore", "GitLoomUI"]
        ),
        .target(
            name: "GitLoomTestSupport",
            dependencies: ["GitLoomCore"]
        ),
        .testTarget(
            name: "GitLoomGitTests",
            dependencies: ["GitLoomCore", "GitLoomTestSupport"]
        ),
        .testTarget(
            name: "GitLoomUITests",
            dependencies: ["GitLoomCore", "GitLoomUI", "GitLoomTestSupport"]
        ),
        .testTarget(
            name: "GitLoomReportTests",
            dependencies: ["GitLoomCore", "GitLoomTestSupport"]
        )
    ]
)
