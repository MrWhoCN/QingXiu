// swift-tools-version:5.9
import PackageDescription
import Foundation
let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Vendor/webp").path
// AI 顾问：会把用户同意发送的缩小照片交给本机的 Codex 或 Claude Code。清空这一行就能编译出完全不联网分析的版本
let ai: [SwiftSetting] = [.define("QXAI")]
let package = Package(
    name: "QingXiu",
    platforms: [.macOS("26.0")],
    targets: [
        // WebP 编码使用 Google 的 libwebp（BSD 许可，见 Vendor/webp/COPYING），静态链接进应用
        .target(name: "CWebP", path: "Sources/CWebP", linkerSettings: [.unsafeFlags(["-L\(vendor)"]), .linkedLibrary("webp"), .linkedLibrary("sharpyuv")]),
        .target(name: "Core", dependencies: ["CWebP"], path: "Sources/Core", swiftSettings: ai),
        .executableTarget(name: "QingXiu", dependencies: ["Core"], path: "Sources/App", swiftSettings: ai),
        .executableTarget(name: "qxcli", dependencies: ["Core"], path: "Sources/qxcli", swiftSettings: ai),
    ]
)
