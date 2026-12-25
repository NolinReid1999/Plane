# Plane（定界）开发与 AI 快速接手指南（v1.3.1）

> **目的**：帮助在另一台 Mac 上接手的开发者或 AI 助手以最小 Token 成本与时间准确理解代码结构、关键设计约束与打包发布流程，避免重复踩坑或引入回归。

---

## 1. 环境与技术栈

- **应用名称**：全局显示 `Plane`；仅在设置 → 关于信息页显示 `Plane - 定界`；版本号格式 `1.3.1`（不附带 build 号括号）。
- **官网与更新预留**：在 `Sources/LiteView/Views/SettingsWindowView.swift` 中的 `PlaneReleaseConfig` 填入 `officialWebsiteURLString` 与 `updateFeedURLString` 即可自动在「软件更新」页启用官网链接与更新源。
- **平台与 SDK**：macOS 26.0+（`LSMinimumSystemVersion = 26.0`，开发与验证环境为 macOS 27.3 `arm64` / Xcode macOS 27.2 SDK），启用原生 Liquid Glass（`UIDesignRequiresCompatibility = false`）。
- **语言与构建**：SwiftPM（`swift-tools-version: 6.0`，target `Plane` 使用 `.swiftLanguageMode(.v5)`，源码目录仍位于 `Sources/LiteView`）+ 同步维护的 `LiteView.xcodeproj`（`PRODUCT_NAME = Plane`）。
- **依赖**：**零第三方依赖**，全部基于系统框架（`SwiftUI`、`AppKit`、`CoreGraphics`、`CoreImage`、`CoreText`、`AVFoundation`、`ScreenCaptureKit`、`Photos`、`Vision`、`UniformTypeIdentifiers`）。
- **Bundle ID**：`com.nolin.Plane`（当前版本 `1.3.1`，`CFBundleVersion = 1.3.1`）。
- **默认语言**：中文简体 UI（`CFBundleDevelopmentRegion = zh_CN`）。

---

## 2. 目录与全量源码索引（32 个 Swift 文件，~70.4K 行）

定位功能或 Bug 时，直接按模块直达对应文件，无需全仓盲搜：

### 入口与生命周期
| 文件 | 行数 | 职责 |
|---|---:|---|
| `Sources/LiteView/LiteViewApp.swift` | 1,027 | App 启动、`NSApplicationDelegate`、窗口打开/关闭与后台 `.accessory` 模式切换、文件打开路由、全局快捷键与菜单栏控制器初始化 |

### 主视图与网格/画布（`Sources/LiteView/Views/`）
| 文件 | 行数 | 职责 |
|---|---:|---|
| `Views/MainView.swift` | 2,196 | 主窗口顶栏/底栏布局、单图与网格模式切换、底部左右对称圆钮（左下钉图 / 右下绿色恢复按钮）、标注与高级编辑容器 |
| `Views/SidebarAndGridViews.swift` | 1,657 | 侧边栏（文件夹 / 捕获历史 / 系统照片）、瀑布流与方形照片网格、`bottomToTop` 排布与顶部贴靠、`GridScrollPersistenceOverlay`、底部可折叠时间刻度尺（Timeline Ruler） |
| `Views/InteractiveCanvasView.swift` | 3,478 | 图片查看画布（缩放/平移/双击）、标注绘制交互、裁剪框交互与光标边界判定、文本输入编辑（TextKit 2） |
| `Views/AnnotationToolsView.swift` | 2,682 | 标注工具栏、箭头/图形原地展开二级弹窗、整数像素颜色选择器、字体/字号/加粗/斜体设置 |
| `Views/AdvancedEditPanelView.swift` | 3,736 | 高级编辑面板（调色、滤镜、裁剪旋转、拼图入口、导出） |
| `Views/SettingsWindowView.swift` | 3,743 | 独立设置窗口（通用、菜单栏定制含“收起横向缩略图”、快捷键、截图/录屏、保存路径、关于页） |
| `Views/PDFStudioView.swift` | 4,341 | 高级 PDF 多页排版与打印工作台视图（纸张/背景色、三向智能吸附、6 向对齐、页面排序、全页标注与单图精修） |
| `Views/OnboardingWindowView.swift` | 731 | 首次启动引导与权限配置窗口 |
| `Views/VideoPlayerView.swift` | 778 | 主窗口视频预览播放器与控制条 |

### 状态管理、模型与渲染管线
| 文件 | 行数 | 职责 |
|---|---:|---|
| `ViewModels/AppViewModel.swift` | 5,287 | 全局主状态机：文件夹/相册/捕获历史加载、`currentGridCollectionKey`、网格滚动记忆、撤销/恢复栈、`releaseHeavyMemoryForBackground()` 后台低内存释放 |
| `Models/EditModels.swift` | 1,951 | 标注元素模型、裁剪/调色参数、颜色预设、文字样式模型 |
| `Models/CollageEngine.swift` | 473 | 多图拼图布局与合成渲染引擎 |
| `Models/PDFStudioState.swift` | 2,575 | 高级 PDF 文档状态机、多页排版模型、撤销栈与 PDF 压缩/去元数据导出器 |
| `Services/ImagePipeline.swift` | 3,308 | 原图解码/缩略图缓存、CoreImage 滤镜与调色、标注离线烧录、CoreText 斜体剪切变换（`CTFontCreateCopyWithAttributes`） |

### 截图、录屏、钉图与菜单栏（`Sources/LiteView/Capture/`）
| 文件 | 行数 | 职责 |
|---|---:|---|
| `Capture/CaptureModelsAndSettings.swift` | 2,797 | `CapturePreferences` 持久化设置（`UserDefaults`）、`LiteViewBrandIcon` 品牌图标与菜单栏模板图标加载、`MenuBarIndependentActionKind`、快捷键与捕获历史模型 |
| `Capture/LiteViewMenuBarController.swift` | 2,132 | **原生 AppKit `NSStatusItem` + `NSMenu`（内嵌持久化 `NSHostingView`）** 菜单栏控制器、原地展开延时选择、`MenuBarHoverTracker`、紧凑底部历史按钮模式 |
| `Capture/CaptureSelectionOverlay.swift` | 3,529 | 全屏截图选区遮罩、窗口高亮吸附、截图标注工具栏与右侧“完成”动作面板 |
| `Capture/NativeCaptureEngine.swift` | 655 | 基于 `ScreenCaptureKit` 的区域/窗口/全屏静态截屏核心 |
| `Capture/ScrollingCaptureService.swift` | 797 | 滚动长截图采集与拼接服务 |
| `Capture/ScreenToolsOverlay.swift` | 472 | 屏幕取色器、标尺、OCR 等快捷工具浮层 |
| `Capture/NativeRecordingEngine.swift` | 2,243 | 录屏状态机、录制前配置栏 → 录制中控制栏（锚定同一中心点）、录音/摄像头开关 |
| `Capture/RecordingCorePipeline.swift` | 1,222 | `ScreenCaptureKit` + `AVAssetWriter` 视频/系统音频/麦克风实时编码管线 |
| `Capture/RecordingOverlaysAndCamera.swift` | 1,734 | 录屏选区边框、点击特效、按键回显、画中画摄像头浮窗 |
| `Capture/RecordingLiveAnnotationOverlay.swift` | 1,403 | 录屏实时标注浮层：画笔/形状/箭头、橡皮擦二级菜单（按像素隔离透明层擦除 / 按笔画擦除，仅作用于画笔）与清除工具（删除任意整条标注或清空全部） |
| `Capture/QuickAccessManager.swift` | 2,150 | 截图后快速悬浮预览卡与 `PinnedScreenshotWindow`（无边框钉图浮窗、后台边缘缩放光标、透明度与置顶管理） |

### 内置轻量视频剪辑器（`Sources/LiteView/VideoEditor/`）
| 文件 | 行数 | 职责 |
|---|---:|---|
| `VideoEditor/LiteVideoEditorView.swift` | 658 | 视频剪辑器主容器窗口 |
| `VideoEditor/VideoEditorState.swift` | 3,020 | 剪辑状态管理（片段裁剪、倍速、音频、画面调整、撤销重做） |
| `VideoEditor/VideoEditorModels.swift` | 1,275 | 剪辑时间线轨道与关键帧数据模型 |
| `VideoEditor/VideoEditorServices.swift` | 1,744 | `AVFoundation` 波形/缩略图提取与异步导出服务 |
| `VideoEditor/LiteVideoEditorTimelineView.swift` | 1,711 | 多轨时间轴交互视图 |
| `VideoEditor/LiteVideoEditorSidebarPanel.swift` | 1,584 | 右侧属性检查器与导出参数面板 |

---

## 3. 关键架构约束与已踩坑清单（改动前必读！）

以下 10 条均为实机调试后定型的核心不变量，**修改相关模块时切勿回退**：

1. **菜单栏必须保持原生 AppKit `NSStatusItem` + `NSMenu`（禁止改回 SwiftUI `MenuBarExtra(.window)`）**
   - SwiftUI `MenuBarExtra(.window)` 在 macOS 26/27 下点击桌面会触发系统“显示桌面”且切换其他菜单栏图标不流畅。
   - `LiteViewMenuBarController.swift` 使用持久化的 `NSMenuItem.view = NSHostingView`，且内部 `NSHostingView.sizingOptions = .intrinsicContentSize`（注意：在 macOS 27.3 上 `sizingOptions = []` 会导致 `fittingSize` 返回 `(0, 0)`）。
   - 菜单栏内的悬停追踪器 `MenuBarHoverTracker` 必须使用 `.activeAlways`；禁止在菜单栏按钮上加 `.help()`（气泡在 `NSMenu` 中会闪烁并破坏点击）。
   - 延时截图选项必须在菜单内原地展开 `[3s | 5s | 10s]`，不要弹出独立 popover。

2. **后台钉图边缘缩放光标依赖 `SetsCursorInBackground`**
   - 关闭主窗口后 App 处于 `.accessory` 后台模式（`NSApp.isActive == false`），普通 `NSCursor.set()` 会被系统忽略。
   - `QuickAccessManager.swift` 通过动态调用私有属性 `CGSSetConnectionProperty(..., "SetsCursorInBackground", kCFBooleanTrue)` 解决，且**仅在存在钉图窗口时开启**，并用 `NSWindow.windowNumber(at:belowWindowWithWindowNumber:) == windowNumber` 防止遮挡状态下误改光标。

3. **文字斜体必须用 CoreText 剪切矩阵（不要只依赖 `.italicFontMask`）**
   - 中文字体（如 PingFang SC）大多没有原生 Italic 字重，仅设置 `NSFontDescriptor` 斜体掩码对中文无效。
   - `ImagePipeline.swift` 使用 `CTFontCreateCopyWithAttributes` 注入 `shear = 0.24` 的仿射矩阵，同时兼容 TextKit 2（`NSTextView` / `NSTextField`）与翻转坐标系 `CGContext` 烧录。

4. **主窗口关闭自动退回低内存后台常驻**
   - 关闭主窗口（`LiteViewApp.swift`）会调用 `NSApp.setActivationPolicy(.accessory)` 隐藏 Dock 图标，并调用 `vm.releaseHeavyMemoryForBackground()` 释放原图 `CIImage`、大缓存与播放器实例；再次打开主窗口或双击图片时恢复 `.regular`。

5. **网格排布与底部占位规则**
   - 所有文件夹（含系统照片与捕获历史）的网格底部统一保留 `80 pt` 占位高度，确保底部悬浮控制条不遮挡最后一行内容。
   - `bottomToTop` 模式下，当内容不足一屏时使用 `.frame(minHeight: geo.size.height, alignment: .top)` 贴顶显示，避免短列表沉底。
   - `AppViewModel.currentGridCollectionKey` **不得**包含 `gridAspectMode`（原比例/方形切换时不得触发整棵视图重建与滚动跳动）。

6. **底栏左右按钮严格对称**
   - `MainView.swift` 中左下角“钉图”与右下角“恢复”均位于 `44 × bottomBarHeight` 槽位内、外边距 `14 pt`、`34×34` 圆形液态玻璃；恢复按钮仅显示绿色 `arrow.uturn.backward` 图标，不带文字。

7. **标注、裁剪与颜色条交互细节**
   - 裁剪模式下（标注模式 & 高级编辑模式），仅当鼠标在图片显示矩形 `drawRect.contains(local)` 内才切换裁剪光标并响应操作（`InteractiveCanvasView.swift`）。
   - 箭头/形状二级浮层在原按钮正上方原地展开，不允许引起工具栏横向位移（`AnnotationToolsView.swift`）。
   - 颜色切换点统一使用整数像素尺寸（`14×14` 色圆 + `18×18` 选中环置于 `20×20` 容器内），防止非整数缩放发虚。
   - 截图标注右侧“完成”悬浮卡片的 `NSHostingView` 需设置 `sizingOptions = .intrinsicContentSize`，避免边框上下被裁切（`CaptureSelectionOverlay.swift`）。

8. **录屏控制栏锚点与实时标注擦除/清除语义**
   - 点击开始录制后，录制中控制栏必须锚定录制前配置栏中心点 `(prev.midX, prev.midY)`，不得跳位（`NativeRecordingEngine.swift`）。
   - `RecordingLiveAnnotationOverlay.swift` 中：
     - **橡皮擦**：带二级菜单（`按像素擦除` 使用隔离透明层 + 粗细滑块 / `按笔画擦除`），**仅对画笔笔迹生效**。
     - **清除**（位于橡皮擦右侧）：点击删除任意**单个完整标注元素**（包括画笔笔迹、箭头、图形、文字），二级弹窗提供“清空全部已添加标注”。

9. **品牌图标与菜单栏图标管理**
   - 图标母图存放在 `Resources/IconSource/AppIcon_Master.png`。
   - 实际打包进 App 的产物为 `Resources/AppIcon.icns`（Apple HIG 824/1024 边距规范）和 `Resources/MenuBarIconTemplate.png`（128×128 单色灰度模板，配合 `NSImage.isTemplate = true` 自适应浅/深色菜单栏）。
   - 应用内所有图标统一走 `LiteViewBrandIcon`（`CaptureModelsAndSettings.swift`），菜单栏图标默认项为 `"liteview.appicon"`。

10. **签名与 DMG 打包避坑**
    - 若项目位于 iCloud 同步目录（如桌面），FileProvider 会自动附加 `com.apple.FinderInfo` / `com.apple.fileprovider.fpfs#P`，直接 `codesign` 会报 `resource fork, Finder information, or similar detritus not allowed`。因此脚本统一在 `/tmp` 中用 `ditto --noextattr --norsrc` + `xattr -cr` 清理后再签名验证。
    - 打包 DMG **不要调用 Finder AppleScript**（容易卡在 macOS 自动化权限弹窗）。`scripts/build_dmg.sh` 直接通过 `scripts/write_ds_store.py` 生成标准 `Bud1` 二进制 `.DS_Store`（同时写入 Foundation `backgroundImageBookmark` 与 Classic Alias v2 `backgroundImageAlias`），并通过 `tiffutil -cathidpicheck` 合成 Retina HiDPI 背景图，无需 GUI 权限、100% 可复现。

---

## 4. 开发与发布工作流

### 4.1 日常开发与编译验证
```bash
# 快速语法/编译检查（Debug）
swift build

# 编译并打包可直接运行的 Release 版 App（输出到 dist/Plane.app）
./scripts/build_app.sh

# 启动验证
open dist/Plane.app
```
> 也可以使用 Xcode 打开 `LiteView.xcodeproj` 进行断点调试（Target：`LiteView`，`PRODUCT_NAME = Plane`，macOS 26.0+）。

### 4.2 新增文件或资源时的同步清单
- **新增 Swift 文件**：放入 `Sources/LiteView/<模块>/` 后，SwiftPM 会自动扫描；**请同步在 `LiteView.xcodeproj/project.pbxproj` 中注册**，保持 Xcode 工程可用。
- **新增资源文件**：放入 `Resources/` 后，需同步：
  1. `scripts/build_app.sh` 中的资源拷贝命令；
  2. `LiteView.xcodeproj/project.pbxproj` 中的 `PBXResourcesBuildPhase`。

### 4.3 更新应用图标
替换 `Resources/IconSource/AppIcon_Master.png`（建议 1024×1024 透明底圆角图标 PNG）后运行：
```bash
swift scripts/build_icons.swift Resources/IconSource/AppIcon_Master.png Resources
```
会自动覆盖生成 `Resources/AppIcon.icns` 和 `Resources/MenuBarIconTemplate.png`。

### 4.4 发布新版本 DMG
```bash
# 示例：发布 1.3.1（自动更新 Resources/Info.plist 的 CFBundleShortVersionString，编译签名并生成 dist/Plane-1.3.1.dmg）
./scripts/build_dmg.sh 1.3.1

# 若需使用正式开发者证书签名而非 ad-hoc：
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build_dmg.sh 1.3.1
```
产物特性：
- 卷宗名 `Plane <version>`，带自定义应用卷宗图标。
- 窗口大小 `640×428`（内容区 `640×400`），关闭侧边栏/工具栏/状态栏/路径栏，Retina 背景带版本号与安装箭头。
- 挂载后仅可见 `Plane.app` 与 `Applications` 快捷方式，所有辅助文件隐藏。
- 脚本结束前自动运行 `codesign --verify --deep --strict` 与 `hdiutil verify`。

### 4.5 常用排障提示
- **修改权限或重新签名后截图/录屏黑屏**：ad-hoc 签名更换二进制哈希会导致 TCC 缓存失效，可执行 `tccutil reset ScreenCapture com.nolin.Plane` 后在系统设置重新勾选。
- **保持仓库轻量**：`.build/`、`dist/`、`.swiftpm/`、`*.dmg` 均已加入 `.gitignore`，切勿把编译产物提交到 Git。
