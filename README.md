<div align="center">
  <img src="./docs/assets/app-icon.png" alt="Plane App Icon" width="112" height="112" />
  <h1>Plane — 定界</h1>
  <p><strong>超快速看图，一界定乾坤。</strong></p>
  <p>专为桌面原生打造的超低内存全能视觉工作台：极速看图 · 快速标注 · 全能截录 · 专业精修 · 基础视频编辑 · 高级 PDF · 自由拼图</p>

  <p>
    <img src="https://img.shields.io/badge/version-V1.4-0A6CFF?style=flat-square" alt="Version V1.4" />
    <img src="https://img.shields.io/badge/macOS-26.0%2B-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 26.0+" />
    <a href="https://apps.microsoft.com/detail/9p2z34m0wqwg"><img src="https://img.shields.io/badge/Windows%2011-Preview%20%C2%B7%20Microsoft%20Store-0078D4?style=flat-square&logo=windows&logoColor=white" alt="Windows 11 Preview on Microsoft Store" /></a>
    <img src="https://img.shields.io/badge/Swift-Native%20SwiftUI%20%2F%20AppKit-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift Native" />
    <img src="https://img.shields.io/badge/Dependencies-0%20Third--Party-10B981?style=flat-square" alt="Zero Dependencies" />
    <img src="https://img.shields.io/badge/Privacy-100%25%20Offline-4F46E5?style=flat-square" alt="100% Offline" />
  </p>

  <p>
    <a href="https://nolinreid1999.github.io/Plane/"><img src="https://img.shields.io/badge/%E8%AE%BF%E9%97%AE_Plane_%E5%AE%98%E7%BD%91-nolinreid1999.github.io%2FPlane-0A6CFF?style=for-the-badge" alt="访问 Plane 官网" /></a>
    &nbsp;
    <a href="https://apps.microsoft.com/detail/9p2z34m0wqwg"><img src="https://img.shields.io/badge/Windows_%E6%8E%A8%E8%8D%90-Microsoft_Store_%E5%BE%AE%E8%BD%AF%E5%95%86%E5%BA%97%E7%89%88-0078D4?style=for-the-badge&logo=windows&logoColor=white" alt="Windows 推荐使用 Microsoft Store 微软商店版" /></a>
  </p>

  <p>
    <a href="#下载安装">下载安装</a> ·
    <a href="#更新日志">更新日志</a> ·
    <a href="#八大核心能力">八大核心能力</a> ·
    <a href="#功能全景清单">功能清单</a> ·
    <a href="#默认全局快捷键">快捷键</a> ·
    <a href="#构建与打包">构建与打包</a> ·
    <a href="https://nolinreid1999.github.io/Plane/">项目官网</a> ·
    <a href="https://noliverse.nolinreid.workers.dev">Noliverse</a> ·
    <a href="https://nolinreid1999.github.io/Plane/privacy.html">隐私政策</a> ·
    <a href="./DEVELOPMENT.md">开发手册</a>
  </p>
</div>

> [!IMPORTANT]
> ### 🌐 [前往 Plane 官方网站 ↗](https://nolinreid1999.github.io/Plane/) &nbsp;·&nbsp; 🪟 [Windows 11 强烈建议使用 Microsoft Store 微软商店版 ↗](https://apps.microsoft.com/detail/9p2z34m0wqwg)
>
> - **官方主页**：完整界面预览、双端直链与最新动态请访问 **[https://nolinreid1999.github.io/Plane/](https://nolinreid1999.github.io/Plane/)**
> - **Windows 11 优先推荐微软商店版**：Windows 端目前仍为**预览版（Preview）**，正高频迭代并将快速更新至正式版。**建议优先在 [Microsoft Store](https://apps.microsoft.com/detail/9p2z34m0wqwg) 安装**（一键部署、无未知发布者拦截，且自动推送后续正式版更新）；`.exe` 安装包仅作离线/备用渠道。

---

## 为什么选择 Plane？

- **超低内存占用，关窗即释**：零第三方框架依赖，静默常驻菜单栏仅约 **`18 MB`**；开机后台静默自启不弹主窗口，关闭主窗口即刻卸载原图、渲染管线与播放器缓存，全局快捷键毫秒级唤起。
- **纯血双端原生路线**：macOS 版完全基于 SwiftUI、AppKit、Metal、CoreImage、Vision、AVFoundation 与 ScreenCaptureKit 零套壳构建，深度拥抱 macOS 26+ Liquid Glass 液态玻璃质感、系统「照片」实况照片原生播放与独立多窗口并行；**Windows 11 原生版（WinUI 3 / Win2D / WGC）预览版已上架 [Microsoft Store](https://apps.microsoft.com/detail/9p2z34m0wqwg)**，目前正高频迭代、即将快速更新至正式版。
- **一界覆盖桌面视觉全链路**：看图浏览、20 种矢量标注、全能截屏与 4K/GIF 录屏、桌面钉图、11 大模块暗房精修与 AI 抠图、多轨运镜视频剪辑、多页高级 PDF 排版打印与自由拼图融于一体。
- **100% 本地离线，隐私零上传**：无账号体系、无遥测追踪，AI 抠图、实况文本 OCR、PDF 排版与视频渲染全部在本机完成。

---

## 八大核心能力

### 01 · 超低内存占用
静默常驻约 18 MB，关闭主窗口自动回收 95%+ 媒体缓存；开机后台静默自启，全局热键 `< 30 ms` 瞬时响应。

<img src="./docs/assets/plates/plate_08_memory.png" alt="Plane 超低内存占用示意图" width="100%" />

### 02 · 快速标注
20 种矢量与像素批注工具（单/双箭头、曲线、5 种几何图形、4 类递增序号、局部富文本上下角标、4 种自由涂抹实时马赛克、聚光灯、可调密度平铺水印、像素/笔画双模式橡皮擦），并支持统一内置多文件夹插图与截图标注一键钉图。

<img src="./docs/assets/plates/plate_02_annotate.png" alt="Plane 快速标注界面" width="100%" />

### 03 · 全能截录
零跳动零闪白区域/窗口/全屏/独立延时/双向滚动长截图；默认支持「截图包含钉图」与钉图自动裁除窗口透明阴影废边；内置 OCR、放大镜取色器与边缘标尺；4K/GIF 硬件录屏支持系统声音、麦克风、摄像头画中画与点击波纹。

<img src="./docs/assets/plates/plate_04_capture.png" alt="Plane 全能截录控制台" width="100%" />

### 04 · Apple 原生 SwiftUI
无框沉浸式液态玻璃看图体验，支持 15+ 图像与视频格式、独立多窗口互不干扰、原位重命名 EXIF 展开卡片、双风格胶片条、实况文本 OCR 及右键直达拼图 / 高级 PDF / 移动到文件夹。

<img src="./docs/assets/plates/plate_01_viewer.png" alt="Plane Apple 原生 SwiftUI 液态玻璃界面" width="100%" />

### 05 · 专业精修
内置 11 大非破坏性调色模块（光效、颜色、黑白、白平衡、曲线、色阶、清晰度、可选颜色、锐化、降噪、晕影）、14 款电影感滤镜、拉直与透视裁剪、本地 Vision AI 一键抠图及按目标体积压缩导出。

<img src="./docs/assets/plates/plate_03_darkroom.png" alt="Plane 专业精修面板" width="100%" />

### 06 · 基础视频编辑
内置轻量多轨非线性剪辑器：支持剪切分割、关键帧动态缩放运镜（`+ 运镜`）、音频波形静音与配乐、多比例圆角背景画布，以及 AVFoundation 4K/60fps 与 GIF 硬件直出。

<img src="./docs/assets/plates/plate_09_video_editor.png" alt="Plane 基础视频编辑界面" width="100%" />

### 07 · 高级 PDF
建立在完整高级编辑引擎之上的多页 PDF 排版与打印工作台：支持 A4 / Letter / 16:9 / 自适应纸张与彩虹色盘自定义背景色、单行「居中吸附 / 边缘吸附 / 图片吸附」三向智能吸附、六种对齐与快捷键、全页矢量标注、单图独立调色滤镜裁剪、内置多文件夹批量插图（插入当前页或每图一页）、实时体积压缩预估及系统打印；支持从图库网格多选一键进入（默认每图一页）。

<img src="./docs/assets/plates/plate_07_pdf_studio.png" alt="Plane 高级 PDF 多页排版界面" width="100%" />

### 08 · 拼图
从单图右键菜单或图库网格多选一键进入自由拼图：支持水平 / 竖直 / 自动紧凑排列、边缘磁吸参考线与统一内置多文件夹加图，并完整叠加全套调色、滤镜、裁剪与矢量标注能力。

<img src="./docs/assets/plates/plate_10_collage.png" alt="Plane 自由拼图界面" width="100%" />

---

## 功能全景清单

| 模块 | 核心能力 |
|---|---|
| **看图与多源图库** | 15+ 图像格式（JPG/PNG/HEIC/WebP/AVIF/GIF/TIFF/BMP/RAW）与常见视频格式；原比例瀑布流 / 方形双网格；5 种排序与底部时间刻度尺；独立多窗口；画布实况文本 OCR；右键移动 / 拼图 / 另存 PDF / 高级 PDF / 打印 |
| **全能截屏与屏幕工具** | 区域 / 截图标注 / 当前窗口 / 窗口吸附 / 全屏 / 双向长截图 / 重复上次区域；独立延时截图控制；截图包含钉图开关（默认开启）；无阴影精准标注与钉图自动裁除透明阴影废边；OCR、7 格式取色器与边缘标尺 |
| **高清录屏与实时标注** | 区域 / 窗口 / 全屏录屏；MP4 / MOV / GIF 输出；系统声、波纹、摄像头画中画、麦克风一键切换；边录边画与按键回显 HUD |
| **快览浮窗与桌面钉图** | 捕获后快览卡片堆叠、悬停拖拽分享；无边框置顶桌面钉图，后台模式下同样支持 8 向边缘缩放、滚轮缩放与半透明调节 |
| **快速标注与专业精修** | 20 种矢量与像素标注工具、中英文真斜体局部富文本、实时涂抹马赛克；11 大调色模块、14 款滤镜、本地 AI 一键抠图、目标体积压缩；拼图与全部标注统一内置多文件夹选图器 |
| **高级 PDF 与自由拼图** | 多页自由排版、自定义纸色、三向智能吸附、全页标注 + 单图精修、体积估算与打印；多图自由拼图与磁吸对齐；网格顶栏一键多选直达高级 PDF（默认每图一页）或拼图 |
| **基础视频编辑** | 多轨剪辑/分割、`+ 运镜` 动态缩放焦点、转场变速、音频静音与变声、圆角画布背景、4K/GIF 硬件导出 |

---

## 默认全局快捷键

所有快捷键均可在「设置 → 键盘快捷键」中自定义录制：

| 功能 | 默认快捷键 | 功能 | 默认快捷键 |
|---|---|---|---|
| 区域截图 | `⌘ ⌥ 1` | 截图标注 | `⌘ ⌥ A` |
| 全屏截图 | `⌘ ⌥ 2` | 当前窗口截图 | `⌘ ⌥ W` |
| 窗口截图 | `⌘ ⌥ 3` | OCR 屏幕识字 | `⌘ ⌥ O` |
| 滚动长截图 | `⌘ ⌥ 4` | 屏幕取色 | `⌘ ⌥ C` |
| 区域 / 窗口录屏 | `⌘ ⌥ 5` | 重复上次区域 | `⌘ ⌥ R` |
| 全屏录制 | `⌘ ⌥ 6` | 屏幕边缘标尺 | `⌘ ⌥ L` |

---

## 下载安装

> [!TIP]
> **Windows 11 用户建议优先使用 [Microsoft Store 微软商店版](https://apps.microsoft.com/detail/9p2z34m0wqwg)**（当前为预览版，将快速更新至正式版，商店安装可自动接收更新）；或前往 **[Plane 官网](https://nolinreid1999.github.io/Plane/)** 一键选择渠道。

| 平台 | 状态 | 下载渠道 |
|---|---|---|
| **macOS 26.0+**（Apple Silicon 推荐） | ✅ 已发布 `V1.4` | [直接下载（.dmg）](https://nolinreid1999.github.io/Plane/download.html?platform=mac) · [GitHub Releases](https://github.com/NolinReid1999/Plane/releases/latest) · [夸克网盘](https://pan.quark.cn/s/e6efd7ca4ce6) |
| **Windows 11**（WinUI 3 / Win2D 原生） | 🧪 预览版已上架 Microsoft Store（快速更新至正式版） | [Microsoft Store](https://apps.microsoft.com/detail/9p2z34m0wqwg) · [直接下载（.exe 预览版）](https://nolinreid1999.github.io/Plane/download.html?platform=win) · [GitHub Releases](https://github.com/NolinReid1999/Plane/releases/latest) · [夸克网盘](https://pan.quark.cn/s/e6efd7ca4ce6) |

> 提示：「直接下载」链接会自动解析 GitHub Releases 中最新的 macOS `.dmg` 与 Windows `.exe` 安装包，无需关心文件名或版本号变更。

---

## 更新日志

### V1.4（2026-12-27）
- **Windows 11 预览版上架 Microsoft Store**：官网与仓库下载入口已接入 [Microsoft Store 官方商店页](https://apps.microsoft.com/detail/9p2z34m0wqwg)（`Plane-定界`）。Windows 端目前仍处于**预览版（Preview）**阶段，正在高频打磨并快速更新至正式版；通过微软商店安装将自动接收后续推送，同时保留 `.exe` 直链与夸克网盘渠道。
- **全模块深度审计与数据安全加固（macOS）**：
  - **退出与关窗保护**：新增 `applicationShouldTerminate` 与关窗未保存拦截——录屏进行中退出弹窗可选「停止并保存后退出 / 放弃录屏 / 取消」；有未保存图片、拼图、PDF 或视频编辑时弹窗确认，无编辑时仍秒关进低内存后台。
  - **原文件安全保护**：在 RAW / WebP / AVIF / 动态 GIF 上点击保存/覆盖时自动保留原文件并在同目录保存不重名 PNG 副本；修复移动到文件夹替换、撤回删除、视频另存为与 GIF 同路径覆写等场景的原子落盘安全。
  - **系统「照片」图库真删除**：接入 PhotoKit `PHAssetChangeRequest.deleteAssets`，经系统确认后真实移入照片「最近删除」。
- **高级 PDF & 自由拼图重大修复**：
  - 彻底修复默认「自适应图片尺寸（无边距）」`.fitImage` 导出压扁并出现上下白边的问题；修复 `150 DPI` 降采样后 JPEG 压缩画质与目标体积失效、`stripMetadata` 残留空键、导出/打印漏提交内联文本、还原坐标越界及 `doubleArrow`/`curve`/单点马赛克命中区遮挡。
  - 拼图撤销栈去除全分辨率 `CIImage` 缓存避免 GB 级内存暴涨，修复拖拽残影、切换侧边栏后白屏卡死与超大图/多图排列溢出。
- **视频剪辑器 & 播放器增强**：
  - 修复横屏与 90° 竖屏视频混拼导出报错（`-11800 / -12780`）、`9:16` 竖屏输出尺寸暴涨、透明 GIF 缩放变黑底与同路径覆写风险、变声失败静默丢原音轨，并新增导出「取消」按钮与真实中断能力。
  - 修复全局静音未同步 BGM、短特效拖拽跳变、帧率范围放宽至 `10–120fps`、转场预览与导出一致、进度条拖拽切视频卡死及坏视频错误提示。
- **截录屏 / 菜单栏 / 渲染管线与体验完善**：
  - 滚动长截图改为独立切片拷贝防爆内存并裁剪粘性顶底栏、增加错误中止与会话代次防串帧；`captureAreaLive` 改为仅截目标显示器；窗口录屏按需创建标注层恢复窗口移动跟随；GIF 转换失败保留原视频。
  - 快览卡片改用真实双指横向滑动关闭，与左键拖拽分享完美共存；修复钉图 `ESC` 误抢其他浮窗、延时/录前本地 `ESC` 取消、取色器边缘与 sRGB 校正。
  - 保存导出在未勾选去元数据时完整保留源图 EXIF / GPS 与色彩空间；修复 `CIContext` 并发锁竞争、单水印双重旋转、非空文本改样式、全视图拖入文件、收藏夹持久化、Live Photo 缩放/切前台停播与静音、多窗口隔离、快捷键注册失败提示及引导页崩溃。

### V1.3.1（2026-12-25）
- **界面与交互全量细节修复**：
  - 修复高级 PDF 顶部展开 6 向对齐菜单时的工具栏宽度挤压、左侧页面缩略图四按钮居中对齐与换位悬停残留，并打通导出「去除元数据」开关。
  - 完善实况照片（Live Photo）角标边界安全夹紧与「悬停播放 / 点击锁定播放」交互，拖动缩放滑块时自动暂停。
  - 补齐快速标注马赛克「颗粒度」滑块与内联文本属性条展示，隐藏无参数工具的空玻璃胶囊。
- **核心模块稳定性与边界修复**：
  - 修复高级 PDF 斜线/箭头/笔迹命中区遮挡下方图片、切换页面/撤销前未提交内联文本、复制页面复用标注 UUID 及丢失抠图缓存等问题。
  - 修复视频编辑器分割片段重做重复、运镜/变速拖拽越界、BGM 与副轨起播不同步及关闭时副轨资源释放问题。
  - 修复截图导出目标与源路径相同时的覆盖风险、延时截图按 `ESC` 取消、截图标注钉图位置漂移、浮窗拖拽与滑动手势冲突，以及录屏进行中菜单栏快捷音视频开关防误触。
- **工程与资源整理**：补齐 Xcode 工程文件注册，清理仓库中已弃用的历史截图与旧文档，后台常驻内存保持超低水位。

### V1.3（2026-12-22）
- **macOS & Windows 双端上线**：
  - **macOS 正式版**更新至 `V1.3`。
  - **Windows 11 原生版（WinUI 3 / Win2D / WGC）`V1.3 预览版` 现已上线**，欢迎体验与反馈（Microsoft Store 微软商店版仍在审核中，目前可通过直接下载、GitHub Releases 或夸克网盘获取）。
- **系统「照片」实况照片（Live Photo）原生支持**：
  - 浏览系统「照片」图库时自动识别实况照片并在网格卡片左上角显示实况徽标；单图预览支持 Apple 原生 `PHLivePhoto` 动态画面与声音播放。
- **单图原生拖拽导出 & 窗口拖动修复**：
  - 看图与网格界面支持像系统「照片」App 一样直接将单张图片拖出到桌面、访达或其他应用，不再误拖整个主窗口。
  - 彻底修复 macOS 26 下因视图裁剪区域计算导致的顶栏与空白区无法拖动窗口的问题，并补齐网格顶栏与视频编辑区的拖窗隔离。
- **快速标注、高级 PDF 与网格交互升级**：
  - **快速标注调节能力对齐高级编辑**：在快速标注模式下可直接拖拽图形缩放/旋转手柄与箭头/线条端点进行微调。
  - **高级 PDF 页面排序**：左侧页面缩略图悬停新增统一样式的「上移 / 下移 / 复制 / 删除」四按钮（首页隐藏上移、末页隐藏下移）。
  - **网格多选取消按钮优化**：进入高级 PDF / 拼图选择模式后，右侧取消按钮切换为醒目的红色 `×` 图标，最右侧绿色完成按钮保持不变。
- **双端直接下载自动解析**：官网与仓库主页的 macOS / Windows 直接下载均自动匹配最新 Releases 内的 `.dmg` 与 `.exe`，不受手动上传包名与版本号变化影响。

### V1.2（2026-12-21）
- **后台常驻内存深度优化（降幅 47%–64%）**：
  - 移除 `.app` 正式包内冗余的 `NSApp.applicationIconImage` 手动解码，消除无 Dock 图标后台模式下 ~7.4 MB 常驻 `CG Image` / ColorSync 脏内存；设置页与菜单栏模板图标同步改为轻量按需缩略图与纯 Alpha 位图。
  - 实现真正的**零窗口静默后台启动**：开机自启时不再预建主窗口与示例图库，从访达直接打开文件时亦跳过冗余示例图加载，菜单栏与全局快捷键依旧即时就绪。
  - 菜单栏控制面板改为**按需挂载 + 闲置 3 秒自动卸载**：连续点击保持 0ms 热响应，闲置后自动释放 SwiftUI 宿主树与历史缩略图缓存（约 6.5 MB）。
  - 修复关闭主窗口与设置窗口后 SwiftUI 视图树在离屏窗口中滞留的问题，关窗前同步卸载视图树并回收 `AppleOfficialIconCache` 与 `URLCache`。
  - 修复滚动长截图结束后拼接引擎切片与 `CIContext` 未即时释放的问题，缩略图解码后立即关闭 `ImageIO` 读会话。
- **更新检查与官网直链**：设置 → 关于接入官网、GitHub 仓库与实时 GitHub Releases 版本检测；官网下载按钮支持自动解析最新正式版 `.dmg` 直链。

### V1.1（2026-12-16）
- 首个公开正式版本发布：集极速看图、20 种矢量标注、全能截录与钉图、11 大模块专业精修与本地 AI 抠图、多轨运镜视频剪辑、多页高级 PDF 排版打印与自由拼图于一体。
- 支持独立多窗口并行、开机静默驻留、区域截图与截图标注零跳动零闪白、截图默认包含钉图及钉图自动裁除透明阴影废边。

---

## 构建与打包

### 系统要求
- **macOS**：macOS 26.0 或更高版本（推荐 Apple Silicon），Swift 5 / Xcode 26+（零第三方依赖）
- **Windows**：Windows 11 原生版（WinUI 3 / Win2D）预览版已上架 [Microsoft Store](https://apps.microsoft.com/detail/9p2z34m0wqwg)，正快速更新至正式版

### 快速命令

```bash
# 1. 构建并签名 Release 版 Plane.app（输出到 dist/Plane.app）
./scripts/build_app.sh

# 2. 打包正式版 DMG 安装包（例：输出到 ~/Desktop/Plane-1.4.dmg）
./scripts/build_dmg.sh 1.4 ~/Desktop

# 3. 更换主图标原图后重新生成 AppIcon.icns 与菜单栏灰度模板图标
swift scripts/build_icons.swift Resources/IconSource/AppIcon_Master.png Resources
```

### 目录结构

```text
.
├── Package.swift                 # SwiftPM 清单（macOS 26.0+，零第三方依赖）
├── LiteView.xcodeproj/           # Xcode 工程
├── Sources/LiteView/             # 原生 Swift / SwiftUI / AppKit 核心源码
├── Resources/
│   ├── Info.plist                # 版本号（1.4）、权限声明与支持文件类型
│   ├── AppIcon.icns              # macOS HIG 图标包
│   ├── MenuBarIconTemplate.png   # 菜单栏单色模板图标
│   └── IconSource/               # 1024×1024 图标母图
├── docs/                         # Plane 官网与隐私政策页面（支持 GitHub Pages）
├── scripts/                      # 自动化构建、签名、图标与 DMG 打包脚本
└── DEVELOPMENT.md                # 完整架构与开发工程手册
```

---

## 致谢

- Plane 的截屏、录屏交互流程与部分偏好配置架构参考并致谢开源项目 [Snapzy](https://github.com/duongductrong/Snapzy)（BSD 3-Clause License, © 2026 Trong Duong Duc）。
- 其余极速看图、矢量标注、11 大调色暗房、本地 AI 抠图、多页高级 PDF 排版打印、自由拼图及非线性运镜视频编辑器均基于 Apple 原生框架独立构建。
