// swift-tools-version:5.9
import PackageDescription
import Foundation
let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Vendor/webp").path
let package = Package(
    name: "QingXiu",
    platforms: [.macOS("26.0")],
    targets: [
        // WebP 编码使用 Google 的 libwebp（BSD 许可，见 Vendor/webp/COPYING），静态链接进应用
        .target(name: "CWebP", path: "Sources/CWebP", linkerSettings: [.unsafeFlags(["-L\(vendor)"]), .linkedLibrary("webp"), .linkedLibrary("sharpyuv")]),
        .target(name: "Core", dependencies: ["CWebP"], path: "Sources/Core"),
        .executableTarget(name: "QingXiu", dependencies: ["Core"], path: "Sources/App"),
        .executableTarget(name: "qxcli", dependencies: ["Core"], path: "Sources/qxcli"),
    ]
)
