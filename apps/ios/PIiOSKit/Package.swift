// swift-tools-version: 5.9
import PackageDescription

// SSH 底座改用本地 vendored 的 swift-nio-ssh 分支（`Vendor/swift-nio-ssh`，Apache-2.0）：
// 上游 0.15.1 没有任何 RSA 支持，也没有可注入新密钥/签名类型的扩展点，
// 因此按「fork 上游 + 只加 RSA」的方式补齐 E6 的密钥矩阵。补丁清单见该目录下的 PATCHES.md。
let package = Package(
    name: "PIiOSKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "PIiOSCore", targets: ["PIiOSCore"]),
        .library(name: "PIiOSNet", targets: ["PIiOSNet"]),
        .library(name: "PIHistoryTestSupport", targets: ["PIHistoryTestSupport"]),
    ],
    dependencies: [
        // 本地 vendored 的 swift-nio-ssh 分支：上游 0.15.1 + RSA（RSA 用户密钥 / rsa-sha2-* 主机密钥）。
        .package(path: "Vendor/swift-nio-ssh"),
        // NIOSSH 的运行期依赖；传输层直接使用 NIOCore / NIOPosix。
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
    ],
    targets: [
        .target(
            name: "PIiOSCore",
            resources: [.process("Resources")],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "PIiOSNet",
            dependencies: [
                "PIiOSCore",
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(name: "PIHistoryTestSupport", path: "Tests/HistoryTestSupport"),
        .testTarget(
            name: "PIiOSCoreTests",
            dependencies: ["PIiOSCore", "PIHistoryTestSupport"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // 私钥 fixture 由 ssh-keygen 临时生成后放入 Fixtures/（不是真实密钥），见该目录 README。
        .testTarget(
            name: "PIiOSNetTests",
            dependencies: ["PIiOSNet", "PIHistoryTestSupport"],
            resources: [.process("Fixtures")]
        ),
    ]
)
