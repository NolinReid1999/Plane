# LiteView (macOS)

原生 macOS（Swift / SwiftUI / AppKit / Liquid Glass）媒体查看、标注、高级修图、截图录屏、钉图与轻量视频剪辑工具。当前版本：**1.0.0**。

> **给 AI / 协作者的完整工程手册**：请优先阅读 [`DEVELOPMENT.md`](DEVELOPMENT.md)，内含全量 29 个源码文件索引、核心架构、已踩过的 macOS 26/27 关键坑与约束、以及一键构建/签名/打包流程。

## 快速命令

```bash
# 1. 构建并签名 Release 版 LiteView.app（输出到 dist/LiteView.app）
./scripts/build_app.sh

# 2. 打包当前版本号的 DMG 安装包（输出到 dist/LiteView-<version>.dmg）
./scripts/build_dmg.sh

# 3. 升级版本号并直接打包新版本 DMG（自动修改 Resources/Info.plist）
./scripts/build_dmg.sh 1.0.1

# 4. 更换主图标原图后重新生成 AppIcon.icns 与菜单栏灰度模板图标
swift scripts/build_icons.swift Resources/IconSource/AppIcon_Master.png Resources
```

## 目录结构

```text
.
├── Package.swift                 # SwiftPM 清单（macOS 26.0+，Swift 5 语言模式，零第三方依赖）
├── LiteView.xcodeproj/           # Xcode 工程（与 Sources/、Resources/ 同步）
├── Sources/LiteView/             # 29 个 Swift 源码文件（约 5.9 万行）
├── Resources/
│   ├── Info.plist                # 应用元数据、版本号、权限声明与支持的文件类型
│   ├── AppIcon.icns              # macOS HIG 图标包（824/1024 边距规范）
│   ├── MenuBarIconTemplate.png   # 菜单栏单色灰度模板图标（128x128）
│   └── IconSource/
│       └── AppIcon_Master.png    # 应用图标原始母图（用于后续迭代重新生成图标）
├── scripts/                      # 自动化构建、签名、图标生成与 DMG 打包脚本
└── DEVELOPMENT.md                # AI 快速接手与完整开发文档
```
