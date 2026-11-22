---
version: 1.0.0
name: Plane-Apple-Gallery-Design-System
adapted_from: VoltAgent/awesome-design-md (design-md/apple/DESIGN.md)
description: A photography-first macOS product website inspired by Apple's museum-gallery design language from awesome-design-md. Alternating full-bleed white (#ffffff), parchment (#f5f5f7), and near-black (#000000 / #272729) canvases let real Plane Retina screenshots lead. UI chrome recedes with zero decorative gradients, zero emojis, zero chrome shadows, SF Pro Display negative tracking headlines, and a single Action Blue (#0066cc / #0071e3 / #2997ff) interactive accent.

colors:
  primary: "#0066cc"
  primary-focus: "#0071e3"
  primary-on-dark: "#2997ff"
  ink: "#1d1d1f"
  ink-muted-80: "#333333"
  ink-muted-48: "#6e6e73"
  body-on-dark: "#ffffff"
  body-muted-on-dark: "#cccccc"
  canvas: "#ffffff"
  canvas-parchment: "#f5f5f7"
  surface-pearl: "#fafafc"
  surface-black: "#000000"
  surface-obsidian: "#161617"
  surface-tile-1: "#272729"
  surface-tile-2: "#2a2a2c"
  divider-soft: "#f0f0f0"
  hairline: "#e0e0e0"
  hairline-dark: "rgba(255, 255, 255, 0.12)"

typography:
  hero-display: { fontFamily: "SF Pro Display, -apple-system, PingFang SC, sans-serif", fontSize: 56px, fontWeight: 600, lineHeight: 1.07, letterSpacing: -0.028em }
  display-lg: { fontFamily: "SF Pro Display, -apple-system, PingFang SC, sans-serif", fontSize: 40px, fontWeight: 600, lineHeight: 1.1, letterSpacing: -0.02em }
  display-md: { fontFamily: "SF Pro Display, -apple-system, PingFang SC, sans-serif", fontSize: 32px, fontWeight: 600, lineHeight: 1.18, letterSpacing: -0.015em }
  lead: { fontFamily: "SF Pro Display, -apple-system, PingFang SC, sans-serif", fontSize: 24px, fontWeight: 400, lineHeight: 1.32, letterSpacing: -0.005em }
  tagline: { fontFamily: "SF Pro Display, -apple-system, PingFang SC, sans-serif", fontSize: 21px, fontWeight: 600, lineHeight: 1.19 }
  body: { fontFamily: "SF Pro Text, -apple-system, PingFang SC, sans-serif", fontSize: 17px, fontWeight: 400, lineHeight: 1.47, letterSpacing: -0.012em }
  caption: { fontFamily: "SF Pro Text, -apple-system, PingFang SC, sans-serif", fontSize: 14px, fontWeight: 400, lineHeight: 1.43 }
  fine-print: { fontFamily: "SF Pro Text, -apple-system, PingFang SC, sans-serif", fontSize: 12px, fontWeight: 400, lineHeight: 1.4 }

rounded:
  sm: 8px
  md: 12px
  lg: 18px
  pill: 9999px

elevation:
  chrome: none
  product-image: "3px 5px 30px rgba(0, 0, 0, 0.22)"
---

# Plane — 定界 官网设计规范（基于 `awesome-design-md`）

本官网严格遵循开源项目 [`VoltAgent/awesome-design-md`](https://github.com/VoltAgent/awesome-design-md) 中的 **Apple Design System (`design-md/apple/DESIGN.md`)** 规范构建，核心原则：

1. **产品界面至上（Photography-first）**：页面充当美术馆墙面，让 Plane 1.0.0 的真实 Retina 界面截图成为绝对主角。
2. **克制的单色系统**：仅使用纯白（`#ffffff`）、羊皮纸灰（`#f5f5f7`）与深空黑（`#000000` / `#161617` / `#272729`）交替分隔板块，以 Action Blue（`#0066cc` / `#0071e3` / 深色面 `#2997ff`）作为唯一交互强调色。
3. **拒绝多余装饰**：无氛围发光球、无渐变彩虹字、无卡片装饰阴影、无 Emoji 图标；全部图标采用细线单色矢量 SVG，仅在产品实机截图下方使用 Apple 标志性的单一柔和投影。
4. **紧致排版与清晰节奏**：大标题采用 SF Pro Display 负字距，52px 磨砂顶栏持久化右置下载胶囊按钮，段落节奏遵循「白底 Hero → 纯黑交互画廊 → 2×2 满幅明暗产品瓷砖 → 浅灰功能规格卡 → 纯白技术规格与快捷键 → 深黑下载收束 → 羊皮纸页脚」。
