/* Plane — 定界 Official Website Interactions (awesome-design-md Apple Gallery Spec) */

// 发布正式版后，在此替换为实际 GitHub Releases 下载地址与仓库地址
const PLANE_SITE_CONFIG = {
  version: "1.0.0",
  dmgDownloadUrl: "#download",
  githubRepoUrl: "https://github.com/"
};

const GALLERY_ITEMS = [
  {
    id: "viewer",
    label: "极速看图",
    image: "./assets/01_viewer_main.png",
    title: "界面退居幕后，让每一张照片成为主角",
    desc: "支持 15+ 图像格式（含 HEIC / WebP / AVIF / RAW）与主流视频播放，原生液态玻璃浮层随用随现。",
    points: [
      "适应窗口 / 铺满窗口 / 1:1 实际像素缩放，自定义滚轮缩放或切图",
      "顶栏点击文件名原地重命名，支持画布内直接 Vision OCR 识字与一键复制",
      "Mac / Windows 双风格底栏胶片条，搭配左下钉图与右下绿色恢复对称圆钮",
      "关闭主窗口自动隐藏 Dock 图标并释放原图与渲染缓存，极低内存常驻"
    ]
  },
  {
    id: "gallery",
    label: "图库网格",
    image: "./assets/02_gallery_grid.png",
    title: "照片库、本地目录与捕获历史，一处总览",
    desc: "无缝聚合系统「照片」、自定义目录、个人收藏与截录屏历史，切换网格形态不丢滚动位置。",
    points: [
      "原图比例瀑布流与正方形网格一键切换，滚动锚点稳态不跳动",
      "5 种排序规则 + 自上而下 / 自下而上双排布（内容不足一屏自动贴顶）",
      "底部可折叠液态玻璃时间刻度尺，悬停即现日期分布与数量统计",
      "内置多图拼图入口：水平 / 竖直 / 自动紧凑排列 + 智能磁吸对齐引导线"
    ]
  },
  {
    id: "annotation",
    label: "矢量标注",
    image: "./assets/03_annotation_mode.png",
    title: "20 种专业标注工具，精准克制零位移",
    desc: "从演示箭头、步骤序号到中英文真斜体文字与隐私打码，全程非破坏性编辑，随时多步撤销或一键还原。",
    points: [
      "单/双箭头、直线/曲线（4 种线型）与 5 种图形，二级菜单原地展开零偏移",
      "CoreText 剪切变换实现中英文真斜体富文本 + 4 种自动递增步骤序号",
      "像素格 / 高斯模糊 / 蜂窝晶体 / 晶格化 4 种马赛克、聚光灯与 3 种水印",
      "双模式橡皮擦（按像素 / 按笔画）与严格限定图片区域内生效的精准裁剪"
    ]
  },
  {
    id: "advanced",
    label: "高级修图",
    image: "./assets/04_advanced_edit.png",
    title: "11 项 GPU 实时调色、AI 抠图与目标体积导出",
    desc: "轻量化桌面级精修体验，集成实时直方图曲线、14 款精选滤镜与本地 Vision AI 一键去背景。",
    points: [
      "光效、颜色、白平衡、交互式 RGB 曲线、色阶、清晰度、可选颜色、锐化与晕影",
      "14 款精选滤镜预设 + 一键自动增强 + 随时按住「对比原图」",
      "纯本地离线 Vision AI 一键抠图，支持自动裁切主体周围透明留白",
      "支持超清细节增强缩放与直接限定目标文件体积（KB / MB）精准压图"
    ]
  },
  {
    id: "menubar",
    label: "原生菜单栏",
    image: "./assets/05_menubar_panel.png",
    title: "纯 AppKit 菜单栏，一触即达截屏与录屏",
    desc: "原生 NSStatusItem + NSMenu 架构，杜绝误触「显示桌面」，集成 7 种截屏、3 大屏幕工具与高清录屏。",
    points: [
      "区域 / 截图标注 / 当前窗口 / 窗口吸附 / 全屏 / 双向长截图 / 重复区域",
      "菜单栏原地展开 3s / 5s / 10s 延时截图，不弹出多余浮窗",
      "内置屏幕 OCR 识字、7 格式放大镜取色器（含 OKLCH / SwiftUI）与边缘标尺",
      "选区 / 窗口 / 全屏录屏（MP4 / MOV / GIF），支持系统声、麦克风、摄像头与波纹"
    ]
  },
  {
    id: "customize",
    label: "可视化定制",
    image: "./assets/07_settings_menubar.png",
    title: "所见即所得的菜单栏与 8 大设置中心",
    desc: "支持关键词实时检索全部设置项，自由编排菜单栏工具开关、全局快捷键与系统默认文件关联。",
    points: [
      "实时预览菜单栏弹出形态，支持一键收起横向历史缩略图至底部按钮栏",
      "12 组全局快捷键可视化录制与系统快捷键冲突提示",
      "一站式检查屏幕录制、麦克风、摄像头与输入监控权限状态",
      "一键将 15+ 图像与视频格式绑定为 Plane 默认打开方式，支持配置备份"
    ]
  },
  {
    id: "about",
    label: "关于与更新",
    image: "./assets/06_settings_about.png",
    title: "Plane — 定界 1.0.0，致敬原生与开源",
    desc: "由 NolinReid 与 Antigravity 协同打造，零第三方依赖、纯本地运行，并预留后续官网与在线更新入口。",
    points: [
      "关于信息页专属呈现中英文品牌名「Plane - 定界」与正式版本号 1.0.0",
      "致谢开源项目 Snapzy（BSD 3-Clause），其余核心能力均基于 Apple 原生框架",
      "软件更新页预留官方网站入口与自动检查更新开关",
      "所有图像处理、OCR 与 AI 抠图均在本地设备完成，绝不上传用户数据"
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
  initGallery();
  initShortcuts();
  initLightbox();
  initReveal();
  initLinks();
});

function initGallery() {
  const tabsEl = document.getElementById("gallery-tabs");
  const imgEl = document.getElementById("gallery-img");
  const titleEl = document.getElementById("gallery-title");
  const descEl = document.getElementById("gallery-desc");
  const pointsEl = document.getElementById("gallery-points");

  function select(item, immediate = false) {
    tabsEl.querySelectorAll(".gallery-tab").forEach((b) => {
      b.classList.toggle("active", b.dataset.id === item.id);
    });
    if (immediate) {
      imgEl.src = item.image;
      imgEl.alt = `Plane — ${item.label}`;
      imgEl.style.opacity = "1";
    } else {
      imgEl.style.opacity = "0.25";
      setTimeout(() => {
        imgEl.src = item.image;
        imgEl.alt = `Plane — ${item.label}`;
        imgEl.style.opacity = "1";
      }, 90);
    }
    titleEl.textContent = item.title;
    descEl.textContent = item.desc;
    pointsEl.innerHTML = item.points.map((p) => `<li>${p}</li>`).join("");
  }

  GALLERY_ITEMS.forEach((item, index) => {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "gallery-tab" + (index === 0 ? " active" : "");
    btn.dataset.id = item.id;
    btn.textContent = item.label;
    btn.addEventListener("click", () => select(item, false));
    tabsEl.appendChild(btn);
  });

  select(GALLERY_ITEMS[0], true);
}

function initShortcuts() {
  const grid = document.getElementById("shortcuts-grid");
  const chips = document.querySelectorAll("[data-shortcut-filter]");

  function render(group) {
    const list = group === "all" ? SHORTCUTS : SHORTCUTS.filter((s) => s.group === group);
    grid.innerHTML = list
      .map(
        (s) => `
        <div class="shortcut-row">
          <span>${s.name}</span>
          <span class="keycaps">${s.keys.map((k) => `<kbd>${k}</kbd>`).join("")}</span>
        </div>`
      )
      .join("");
  }

  chips.forEach((chip) => {
    chip.addEventListener("click", () => {
      chips.forEach((c) => c.classList.remove("active"));
      chip.classList.add("active");
      render(chip.dataset.shortcutFilter);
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
      boxImg.src = img.src;
      boxImg.alt = img.alt || "Plane 界面大图预览";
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

function initReveal() {
  if (!("IntersectionObserver" in window)) return;
  const targets = Array.from(document.querySelectorAll(".reveal"));
  const vh = window.innerHeight || 900;
  const obs = new IntersectionObserver(
    (entries) => {
      entries.forEach((e) => {
        if (e.isIntersecting) {
          e.target.classList.add("visible");
          obs.unobserve(e.target);
        }
      });
    },
    { threshold: 0.01, rootMargin: "0px 0px 100px 0px" }
  );
  targets.forEach((el) => {
    const rect = el.getBoundingClientRect();
    if (rect.top > vh) {
      el.classList.add("will-reveal");
      obs.observe(el);
    }
  });
}

function initLinks() {
  document.querySelectorAll("[data-download-link]").forEach((a) => {
    a.setAttribute("href", PLANE_SITE_CONFIG.dmgDownloadUrl);
  });
  document.querySelectorAll("[data-github-link]").forEach((a) => {
    a.setAttribute("href", PLANE_SITE_CONFIG.githubRepoUrl);
  });
}
