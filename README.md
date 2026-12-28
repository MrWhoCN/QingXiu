# 轻修

轻量的 Mac 原生修图软件，人像和风景都能一键处理，目标是结果自然、看不出修过的痕迹。所有处理都在本机完成，不会改动原片。

## 主要功能

- **人像**：祛斑、磨皮、匀肤、黑眼圈、五官与身材微调、妆容、头发、衣物，按每张脸的实际情况决定力度
- **AI 打光**：根据照片原有光线自动布光，也可以手动拖动光源
- **风景**：去雾、还原颜色、塑造光影层次、天空与植被、自动白平衡、去污点
- **多张合成**：HDR、全景接片、去除路人、慢门、堆栈降噪、星轨
- **调色**：曲线（带直方图）、HSL、颜色分级、三原色、追色、LUT、示波器
- **局部调整**：人物、皮肤、天空等自动蒙版，画笔、渐变、亮度与颜色范围
- **批量**：参数同步、预设、AI 选片、联机拍摄、批量导出
- **格式**：佳能等主流相机 RAW，以及 JPEG、HEIC、PNG、TIFF、WebP、AVIF、PSD/PSB 等；可导出 12 种格式

## 环境要求

- Apple 芯片的 Mac，macOS 26 或更高版本
- 编译需要完整的 Xcode（不只是命令行工具）

## 编译

```bash
scripts/build.sh   # 编译并生成 dist/轻修.app
scripts/dmg.sh     # 打包成 dist/轻修-版本号.dmg
```

生成的程序使用临时签名，没有经过苹果公证。在别的 Mac 上第一次打开时，需要到“系统设置 → 隐私与安全性”里点“仍要打开”。

## 目录

| 位置 | 内容 |
|---|---|
| `Sources/App` | 界面（SwiftUI） |
| `Sources/Core` | 图像处理内核（Core Image、Metal、Vision） |
| `Sources/qxcli` | 命令行测试工具 |
| `Sources/CWebP`、`Vendor/webp` | WebP 编码库 |
| `scripts` | 编译、打包和回归检查 |

## 检查

```bash
swift build -c release --product qxcli
scripts/check.sh 人像照片.jpg      # 反复渲染，结果必须一致
scripts/collide.sh 照片.jpg        # 检查着色器是否冲突
```

界面自测代码在 `Sources/App/SelfTest.swift`，只有加上 `-Xswiftc -DQXTEST` 编译时才会包含。

## 第三方代码

WebP 编码使用 Google 的 [libwebp](https://chromium.googlesource.com/webm/libwebp)，许可见 `Vendor/webp/COPYING`。
