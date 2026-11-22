<div align="center">
  <img src="./screenshots/app_icon.png" alt="Plane App Icon" width="112" height="112" />
  <h1>Plane — 定界</h1>
  <p><strong>为 macOS 打造的新一代原生一体化视觉效率工具</strong></p>
  <p>极速看图与图库 · 20 种矢量标注 · 高级修图与 AI 抠图 · 多图拼图 · 全能截屏录屏 · 桌面钉图 · 轻量视频剪辑</p>

  <p>
    <img src="https://img.shields.io/badge/version-1.0.0-0A6CFF?style=flat-square" alt="Version 1.0.0" />
    <img src="https://img.shields.io/badge/macOS-26.0%2B-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 26.0+" />
    <img src="https://img.shields.io/badge/Swift-Native%20AppKit%20%2F%20SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift Native" />
    <img src="https://img.shields.io/badge/Dependencies-0%20Third--Party-10B981?style=flat-square" alt="Zero Dependencies" />
    <img src="https://img.shields.io/badge/Privacy-100%25%20Offline-4F46E5?style=flat-square" alt="100% Offline" />
  </p>

  <p>
    <a href="#安装与使用">下载安装</a> ·
    <a href="#核心界面预览">界面预览</a> ·
    <a href="#全部核心功能">功能清单</a> ·
    <a href="#默认全局快捷键">快捷键</a> ·
    <a href="./docs/index.html">项目官网</a>
  </p>
</div>

<br />

<div align="center">
  <img src="./screenshots/00_hero_banner.png" alt="Plane 主界面与原生菜单栏总览" width="100%" />
</div>

---

## 为什么选择 Plane？

- **一款替代多款工具**：打通「**看图浏览 → 截屏/录屏 → 快览/桌面钉图 → 标注/修图/抠图/拼图 → 轻量视频剪辑**」完整视觉工作流，不再在多个软件之间反复切换。
- **原生 Liquid Glass 液态玻璃质感**：深度适配 macOS 26+ 原生液态玻璃与通透层级；支持「液态玻璃 / 纯色」背景与「Mac / iPhone 风格 / Windows 风格」底部胶片条自由切换。
- **极致轻量，无感后台常驻**：零第三方依赖，安装包仅约 **`6.8 MB`**；关闭主窗口自动隐藏 Dock 图标切入 `.accessory` 后台模式并释放原图、渲染缓存与播放器内存，菜单栏与全局快捷键毫秒级唤醒。
- **100% 本地离线，隐私零上传**：AI 一键抠图、Vision OCR 识字、GPU 实时调色、ScreenCaptureKit 录屏与视频剪辑全部在本地调用 Apple 系统框架完成。
- **像素级交互打磨**：原生 `NSStatusItem + NSMenu` 菜单栏不误触「显示桌面」；后台钉图边缘自动切换 8 向缩放光标；中英文真斜体渲染（CoreText 剪切变换）；原地展开二级菜单与录屏控制栏中心锚定零跳位。

---

## 核心界面预览

### 1. 极速看图与对称液态控制栏
支持 15+ 图像格式（含 HEIC / WebP / AVIF / RAW / GIF）与常见视频格式，内置适应窗口 / 铺满窗口 / 1:1 实际像素缩放、滚轮缩放或切图切换、画布内直接 OCR 识字、原地重命名、以及底栏对称式「钉图」与绿色「恢复原图」按钮。

<img src="./screenshots/01_viewer_main.png" alt="Plane 主界面单图查看模式" width="100%" />

### 2. 多源图库网格与可折叠时间刻度尺
侧边栏统一聚合「系统照片」「捕获历史记录」「本地文件夹」与「个人收藏」；支持原图比例瀑布流与正方形网格无跳动切换、5 种排序方式、自上而下 / 自下而上双排布与底部可折叠液态玻璃时间刻度尺。

<img src="./screenshots/02_gallery_grid.png" alt="Plane 侧边栏与图库网格浏览" width="100%" />

### 3. 20 种专业矢量标注工具箱
涵盖单/双箭头、直线/曲线（4 种线型）、5 种几何图形（独立填充透明度）、自动递增序号（4 种风格）、中英文真斜体富文本、4 种马赛克、3 种水印、聚光灯、贴图插入、双模式橡皮擦（按像素 / 按笔画）以及限定图片区域内生效的精准裁剪。

<img src="./screenshots/03_annotation_mode.png" alt="Plane 专业矢量标注模式" width="100%" />

### 4. 高级修图、14 款滤镜与本地 AI 一键抠图
内置「标注 / 调整 / 滤镜 / 裁剪 / 规格」五大编辑面板：11 大专业调色分区（含交互式 RGB 曲线、色阶直方图、白平衡、可选颜色、锐化与晕影）、14 款电影感滤镜、Vision 本地 AI 一键抠图去背景，以及支持**直接限定目标文件体积**与超清细节增强的规格导出。

<img src="./screenshots/04_advanced_edit.png" alt="Plane 高级修图与调色面板" width="100%" />

### 5. 原生菜单栏面板与可视化定制
采用纯 AppKit `NSStatusItem + NSMenu` 构建：集成 7 种截屏模式、原地展开 `3s / 5s / 10s` 延时、OCR / 取色 / 标尺 3 大屏幕工具、区域/窗口/全屏录屏与系统声/麦克风/摄像头/点击波纹快捷开关；支持在设置中实时预览并自由收起横向历史缩略图。

<table>
  <tr>
    <td width="38%" align="center">
      <img src="./screenshots/05_menubar_panel.png" alt="Plane 原生菜单栏面板" width="100%" />
      <br /><sub>原生菜单栏快捷面板（紧凑历史模式）</sub>
    </td>
    <td width="62%" align="center">
      <img src="./screenshots/07_settings_menubar.png" alt="Plane 菜单栏实时可视化设置" width="100%" />
      <br /><sub>设置中心：菜单栏布局实时可视化预览</sub>
    </td>
  </tr>
</table>

### 6. 设置中心与关于页（`Plane - 定界`）
8 大设置分页支持关键词实时检索，一站式管理 12 组全局快捷键、系统权限状态以及图片/视频默认打开方式一键关联。

<img src="./screenshots/06_settings_about.png" alt="Plane - 定界 设置与关于页" width="100%" />

---

## 全部核心功能

| 模块 | 核心能力 |
|---|---|
| **看图与图库管理** | 15+ 图片格式（JPG/PNG/HEIC/WebP/AVIF/GIF/TIFF/BMP/RAW）与 6+ 视频格式；原比例/方形双网格；5 种排序；时间刻度尺；画布内 OCR；视频逐帧步进与单帧抓拍 |
| **全能截屏与屏幕工具** | 区域 / 截图标注 / 当前窗口 / 窗口吸附 / 全屏 / 双向拼接滚动长截图 / 重复上次区域；原地 `3s/5s/10s` 延时；OCR 识字、7 格式放大镜取色器（HEX/RGB/HSL/HSB/CMYK/OKLCH/SwiftUI）、pt/px 边缘标尺 |
| **高清录屏与实时标注** | 区域/窗口/全屏录屏；MP4/MOV 与 GIF 双输出；最高 4K/原生像素；系统声音 + 麦克风与实时波形；3 形状×3 尺寸磁吸摄像头画中画；点击波纹 + 6 方位按键回显；录屏边录边画（双模式画笔橡皮擦 + 整元素清除） |
| **快览浮窗与桌面钉图** | 捕获后快览卡片堆叠、悬停拖拽外发、8 项可定制动作；无边框置顶桌面钉图，后台模式下同样支持 8 向边缘缩放光标、滚轮缩放与半透明调节 |
| **专业标注与多图拼图** | 20 种矢量与像素标注工具、中英文真斜体、多步撤销与一键绿色恢复原图；内置 3 模板多图拼图引擎（水平/竖直/自动紧凑排列 + 智能磁吸对齐线） |
| **高级修图与 AI 抠图** | 一键自动增强、11 大调色分区（含曲线/色阶）、14 款滤镜、本地 AI 一键抠图自动裁切、多格式与限定目标体积压缩导出 |
| **内置轻量视频剪辑器** | 多片段裁剪/分割、5 种转场、多段变速、基于录屏鼠标轨迹的「智能跟随运镜」与手动焦点、背景音乐与 5 种变声预设、5 种画布背景包装、MP4/MOV/GIF 导出 |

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

## 安装与使用

### 系统要求
- **macOS 26.0 或更高版本**（推荐 Apple Silicon）

### 安装步骤
1. 前往 Releases 下载最新版 **`Plane-1.0.0.dmg`**。
2. 双击打开 DMG，将 **`Plane.app`** 拖移至「应用程序（Applications）」文件夹。
3. 首次使用截图 / 录屏 / 系统照片功能时，按引导在「系统设置 → 隐私与安全性」中授予对应权限即可。

### 从源码构建
```bash
# 克隆仓库后构建并签名 Release 版 Plane.app（输出至 dist/Plane.app）
./scripts/build_app.sh

# 一键打包带 Retina 安装背景与自定义卷宗图标的 DMG（输出至 dist/Plane-1.0.0.dmg）
./scripts/build_dmg.sh 1.0.0
```
完整代码索引与开发约定请参阅 [`DEVELOPMENT.md`](./DEVELOPMENT.md)。

---

## 开发者与致谢

- **开发者**：NolinReid
- **协助开发**：Antigravity
- **开源致谢**：截图、录屏交互与偏好架构参考开源项目 [**Snapzy**](https://github.com/duongductrong/Snapzy)（BSD 3-Clause License, © 2026 Trong Duong Duc）；其余核心功能均基于 Apple 原生系统框架独立构建，零第三方依赖。
