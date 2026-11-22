/* Plane — 定界 Official Website Interactions */

// 上线后可在此处直接替换为正式 GitHub 仓库与 Releases 下载地址
const PLANE_SITE_CONFIG = {
  version: "1.0.0",
  dmgDownloadUrl: "#download-guide", // 例如: "https://github.com/NolinReid/Plane/releases/download/v1.0.0/Plane-1.0.0.dmg"
  githubRepoUrl: "https://github.com/" // 例如: "https://github.com/NolinReid/Plane"
};

const SHOWCASE_ITEMS = [
  {
    id: "viewer",
    label: "极速看图",
    image: "./assets/01_viewer_main.png",
    title: "纯粹通透的原生看图体验",
    desc: "支持 15+ 主流与专业 RAW 图像格式及视频播放，支持「液态玻璃 / 纯色」窗口背景与「Mac / Windows」双风格底栏胶片条。",
    bullets: [
      "适应窗口 / 铺满窗口 / 1:1 实际像素缩放，自定义滚轮缩放或切图",
      "顶栏点击标题原地重命名，支持一键收藏、画布内直接 Vision OCR 识字",
      "底栏对称式「左下钉图 / 右下绿色恢复原图」液态玻璃圆钮，单手高效操控",
      "关闭主窗口自动隐藏 Dock 图标并释放重型缓存，极低内存常驻后台"
    ]
  },
  {
    id: "gallery",
    label: "图库网格",
    image: "./assets/02_gallery_grid.png",
    title: "多源图库聚合与零跳动网格浏览",
    desc: "侧边栏统一接入系统「照片」图库、本地自定义文件夹、捕获历史记录与个人收藏，切换比例不丢滚动位置。",
    bullets: [
      "原图比例瀑布流与正方形网格一键切换，滚动位置保持稳定",
      "支持 5 种排序规则及「自上而下 / 自下而上」双排布方向（短列表自动贴顶）",
      "底部可折叠液态玻璃时间刻度尺，悬停即现日期分布与数量 HUD",
      "内置多图拼图入口：水平 / 竖直 / 智能紧凑自动排列与磁吸对齐线"
    ]
  },
  {
    id: "annotation",
    label: "20 种矢量标注",
    image: "./assets/03_annotation_mode.png",
    title: "精准无偏移的 20 工具专业标注",
    desc: "覆盖演示批注、隐私打码与步骤说明的全部刚需工具，全程非破坏性编辑，随时多步撤销或一键恢复。",
    bullets: [
      "单/双箭头、直线/曲线（4 种线型）与 5 种几何图形，二级菜单原地展开零位移",
      "基于 CoreText 剪切变换的中英文真斜体富文本与 4 种自动递增步骤序号",
      "像素格 / 高斯模糊 / 蜂窝晶体 / 晶格化 4 种马赛克、聚光灯与 3 种水印",
      "双模式橡皮擦（按像素 / 按笔画）与限定图片区域内生效的精准裁剪"
    ]
  },
  {
    id: "advanced",
    label: "高级修图与抠图",
    image: "./assets/04_advanced_edit.png",
    title: "GPU 实时精修、AI 抠图与目标体积导出",
    desc: "五大专业编辑分页集成 11 项调色工具、14 款精选滤镜与本地 Vision AI 一键抠图，无需打开庞大修图软件。",
    bullets: [
      "光效、颜色、白平衡、交互式 RGB 曲线、色阶直方图、清晰度、可选颜色、锐化与晕影",
      "14 款精选滤镜预设 + 一键自动增强 + 随时按住「对比原图」",
      "纯本地离线 AI 一键去除背景，支持自动裁切多余透明边距",
      "支持 PNG / JPEG / HEIC / TIFF 转换、超清细节增强缩放与直接限定目标文件体积压缩"
    ]
  },
  {
    id: "menubar",
    label: "菜单栏与截录屏",
    image: "./assets/05_menubar_panel.png",
    title: "原生 AppKit 菜单栏，一触即达截屏录屏",
    desc: "纯 AppKit NSStatusItem + NSMenu 构建，彻底杜绝误触「显示桌面」，集成 7 种截屏、3 大屏幕工具与高清录屏。",
    bullets: [
      "区域 / 截图标注 / 当前窗口 / 窗口吸附 / 全屏 / 双向长截图 / 重复区域 + 原地 3s/5s/10s 延时",
      "内置屏幕 OCR 识字、7 格式放大镜取色器（含 OKLCH / SwiftUI）与 pt/px 边缘标尺",
      "选区 / 窗口 / 全屏录屏（MP4 / MOV / GIF），支持系统声 + 麦克风、摄像头画中画与边录边画",
      "捕获后支持快览浮窗拖拽发送，以及后台可直接 8 向边缘缩放的桌面钉图"
    ]
  },
  {
    id: "settings",
    label: "定制与设置中心",
    image: "./assets/07_settings_menubar.png",
    title: "可视化菜单栏定制与一站式系统管理",
    desc: "8 大设置分页支持实时关键词检索，提供所见即所得的菜单栏预览、快捷键录制与默认文件格式一键关联。",
    bullets: [
      "菜单栏工具瓷贴与底部按钮独立开关，可一键收起横向历史缩略图保持紧凑",
      "12 组全局快捷键可视化录制与系统冲突自动提示",
      "一站式检查屏幕录制、麦克风、摄像头与输入监控权限，并一键关联图片/视频默认打开方式",
      "支持 .plist 配置导入/导出备份，关于页展示「Plane - 定界 1.0.0」与更新入口"
    ]
  }
];

const SHORTCUTS = [
  { name: "区域截图", keys: ["⌘", "⌥", "1"], group: "screenshot" },
  { name: "全屏截图", keys: ["⌘", "⌥", "2"], group: "screenshot" },
  { name: "窗口截图", keys: ["⌘", "⌥", "3"], group: "screenshot" },
  { name: "滚动长截图", keys: ["⌘", "⌥", "4"], group: "screenshot" },
  { name: "截图标注", keys: ["⌘", "⌥", "A"], group: "screenshot" },
  { name: "当前窗口截图", keys: ["⌘", "⌥", "W"], group: "screenshot" },
  { name: "重复上次区域", keys: ["⌘", "⌥", "R"], group: "screenshot" },
  { name: "区域 / 窗口录屏", keys: ["⌘", "⌥", "5"], group: "recording" },
  { name: "全屏录制", keys: ["⌘", "⌥", "6"], group: "recording" },
  { name: "OCR 屏幕识字", keys: ["⌘", "⌥", "O"], group: "tools" },
  { name: "屏幕取色器", keys: ["⌘", "⌥", "C"], group: "tools" },
  { name: "屏幕边缘标尺", keys: ["⌘", "⌥", "L"], group: "tools" }
];

document.addEventListener("DOMContentLoaded", () => {
  initTheme();
  initShowcaseTabs();
  initShortcuts();
  initLightbox();
  initScrollReveal();
  initConfigLinks();
});

function initTheme() {
  const root = document.documentElement;
  const saved = localStorage.getItem("plane-theme");
  const prefersDark = window.matchMedia("(prefers-color-scheme: dark)").matches;
  const initial = saved || (prefersDark ? "dark" : "light");
  root.setAttribute("data-theme", initial);

  const btn = document.getElementById("theme-toggle");
  const updateIcon = () => {
    const isDark = root.getAttribute("data-theme") === "dark";
    btn.setAttribute("aria-label", isDark ? "切换到浅色模式" : "切换到深色模式");
    btn.innerHTML = isDark
      ? `<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M4.93 4.93l1.41 1.41m11.32 11.32 1.41 1.41M2 12h2m16 0h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"/></svg>`
      : `<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/></svg>`;
  };
  updateIcon();

  btn.addEventListener("click", () => {
    const next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
    root.setAttribute("data-theme", next);
    localStorage.setItem("plane-theme", next);
    updateIcon();
  });
}

function initShowcaseTabs() {
  const tabsEl = document.getElementById("showcase-tabs");
  const imgEl = document.getElementById("showcase-img");
  const titleEl = document.getElementById("showcase-title");
  const descEl = document.getElementById("showcase-desc");
  const listEl = document.getElementById("showcase-bullets");

  function selectTab(item) {
    tabsEl.querySelectorAll(".tab-btn").forEach((b) => {
      b.classList.toggle("active", b.dataset.id === item.id);
    });
    imgEl.style.opacity = "0.25";
    setTimeout(() => {
      imgEl.src = item.image;
      imgEl.alt = `Plane — ${item.label}`;
      imgEl.dataset.fullsrc = item.image;
      imgEl.style.opacity = "1";
    }, 110);
    titleEl.textContent = item.title;
    descEl.textContent = item.desc;
    listEl.innerHTML = item.bullets
      .map((t) => `<li><span class="bullet-dot"></span><span>${t}</span></li>`)
      .join("");
  }

  SHOWCASE_ITEMS.forEach((item, idx) => {
    const btn = document.createElement("button");
    btn.className = "tab-btn" + (idx === 0 ? " active" : "");
    btn.dataset.id = item.id;
    btn.textContent = item.label;
    btn.addEventListener("click", () => selectTab(item));
    tabsEl.appendChild(btn);
  });

  selectTab(SHOWCASE_ITEMS[0]);
}

function initShortcuts() {
  const grid = document.getElementById("shortcuts-grid");
  const filterBtns = document.querySelectorAll("[data-shortcut-filter]");

  function render(group) {
    const list = group === "all" ? SHORTCUTS : SHORTCUTS.filter((s) => s.group === group);
    grid.innerHTML = list
      .map(
        (s) => `
        <div class="shortcut-item">
          <span class="shortcut-name">${s.name}</span>
          <span class="keycaps">${s.keys.map((k) => `<kbd>${k}</kbd>`).join("")}</span>
        </div>`
      )
      .join("");
  }

  filterBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      filterBtns.forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      render(btn.dataset.shortcutFilter);
    });
  });

  render("all");
}

function initLightbox() {
  const box = document.getElementById("lightbox");
  const boxImg = document.getElementById("lightbox-img");
  const closeBtn = document.getElementById("lightbox-close");

  document.querySelectorAll("[data-zoomable]").forEach((el) => {
    el.addEventListener("click", () => {
      const img = el.querySelector("img") || el;
      boxImg.src = img.dataset.fullsrc || img.src;
      boxImg.alt = img.alt || "Plane 预览图";
      box.classList.add("open");
    });
  });

  const close = () => box.classList.remove("open");
  closeBtn.addEventListener("click", close);
  box.addEventListener("click", (e) => {
    if (e.target === box) close();
  });
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") close();
  });
}

function initScrollReveal() {
  const observer = new IntersectionObserver(
    (entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          entry.target.classList.add("visible");
          observer.unobserve(entry.target);
        }
      });
    },
    { threshold: 0.12 }
  );
  document.querySelectorAll(".reveal").forEach((el) => observer.observe(el));
}

function initConfigLinks() {
  document.querySelectorAll("[data-download-link]").forEach((a) => {
    a.setAttribute("href", PLANE_SITE_CONFIG.dmgDownloadUrl);
  });
  document.querySelectorAll("[data-github-link]").forEach((a) => {
    a.setAttribute("href", PLANE_SITE_CONFIG.githubRepoUrl);
  });
}
