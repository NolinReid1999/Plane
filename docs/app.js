(() => {
  const root = document.documentElement;
  const themeToggleTop = document.getElementById("themeToggleTop");
  const themeToggleBottom = document.getElementById("themeToggleBottom");

  function applyTheme(theme) {
    root.setAttribute("data-theme", theme);
    if (themeToggleBottom) {
      themeToggleBottom.textContent = theme === "dark" ? "切换浅色纸面" : "切换深色蓝图";
    }
    try { localStorage.setItem("plane-web-theme", theme); } catch (_) {}
  }

  let initialTheme = "light";
  try {
    const saved = localStorage.getItem("plane-web-theme");
    if (saved === "light" || saved === "dark") initialTheme = saved;
  } catch (_) {}
  applyTheme(initialTheme);

  const toggleTheme = () => {
    const next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
    applyTheme(next);
  };
  themeToggleTop?.addEventListener("click", toggleTheme);
  themeToggleBottom?.addEventListener("click", toggleTheme);

  // Download Dropdown Menus (macOS & Windows)
  const dlWraps = Array.from(document.querySelectorAll(".dl-wrap"));

  function closeDlMenus() {
    dlWraps.forEach((wrap) => {
      wrap.classList.remove("is-open");
      const trigger = wrap.querySelector(".dl-trigger");
      if (trigger) trigger.setAttribute("aria-expanded", "false");
    });
  }

  dlWraps.forEach((wrap) => {
    const trigger = wrap.querySelector(".dl-trigger");
    if (!trigger) return;
    trigger.addEventListener("click", (e) => {
      e.stopPropagation();
      const willOpen = !wrap.classList.contains("is-open");
      closeDlMenus();
      if (willOpen) {
        wrap.classList.add("is-open");
        trigger.setAttribute("aria-expanded", "true");
      }
    });
    wrap.querySelectorAll('a[role="menuitem"]').forEach((a) => {
      a.addEventListener("click", (e) => {
        if (a.getAttribute("aria-disabled") === "true") {
          e.preventDefault();
          return;
        }
        closeDlMenus();
      });
    });
  });

  document.addEventListener("click", (e) => {
    if (!e.target.closest(".dl-wrap")) closeDlMenus();
  });

  window.addEventListener("keydown", (e) => {
    if (e.key === "Escape") closeDlMenus();
  });

  // Auto-resolve latest direct .dmg / .exe assets across GitHub Releases
  // Independent of manually uploaded filenames or release version numbers
  (function initDirectDownloads() {
    const macLink = document.querySelector('[data-direct-dl="mac"]');
    const winLink = document.querySelector('[data-direct-dl="win"]');
    if (!macLink && !winLink) return;

    const RELEASES_API = "https://api.github.com/repos/NolinReid1999/Plane/releases?per_page=20";
    const FALLBACK_PAGE = "https://github.com/NolinReid1999/Plane/releases/latest";
    const CACHE_KEY = "plane-direct-dl-cache-v2";
    const CACHE_TTL_MS = 5 * 60 * 1000;

    function pickBestAsset(assets, extRegex, preferredRegex) {
      const matched = assets.filter((a) => typeof a?.name === "string" && a.browser_download_url && extRegex.test(a.name));
      if (!matched.length) return null;
      return matched.find((a) => preferredRegex.test(a.name)) || matched[0];
    }

    function applyResolvedAsset(link, asset) {
      if (!link || !asset?.url) return;
      link.href = asset.url;
      link.dataset.resolvedUrl = asset.url;
      link.classList.remove("is-pending");
      link.removeAttribute("aria-disabled");
      link.removeAttribute("target");
      link.removeAttribute("rel");
      if (asset.name) {
        link.setAttribute("download", asset.name);
        link.title = `直接下载 ${asset.name}`;
      }
    }

    function readCache() {
      try {
        const raw = sessionStorage.getItem(CACHE_KEY);
        if (!raw) return null;
        const parsed = JSON.parse(raw);
        if (!parsed || Date.now() - parsed.ts > CACHE_TTL_MS) return null;
        return parsed;
      } catch (_) {
        return null;
      }
    }

    function writeCache(payload) {
      try {
        if (!payload?.mac?.url || !payload?.win?.url) return;
        sessionStorage.setItem(CACHE_KEY, JSON.stringify({ ...payload, ts: Date.now() }));
      } catch (_) {}
    }

    function scanReleasesForAssets(releaseList, state) {
      for (const rel of releaseList) {
        const assets = Array.isArray(rel?.assets) ? rel.assets : [];
        if (!state.mac) {
          const found =
            pickBestAsset(assets, /\.dmg$/i, /arm64|silicon|apple|universal/i) ||
            pickBestAsset(assets, /\.pkg$/i, /arm64|silicon|apple|universal/i);
          if (found) state.mac = { name: found.name, url: found.browser_download_url };
        }
        if (!state.win) {
          const found =
            pickBestAsset(assets, /\.exe$/i, /setup|installer|x64|win64/i) ||
            pickBestAsset(assets, /\.(msi|msix|msixbundle)$/i, /x64|win64/i);
          if (found) state.win = { name: found.name, url: found.browser_download_url };
        }
        if (state.mac && state.win) break;
      }
    }

    let isResolved = false;

    const resolvePromise = (async () => {
      const cached = readCache();
      if (cached) {
        applyResolvedAsset(macLink, cached.mac);
        applyResolvedAsset(winLink, cached.win);
        isResolved = true;
        return cached;
      }

      try {
        const res = await fetch(RELEASES_API, {
          headers: { Accept: "application/vnd.github+json" }
        });
        if (!res.ok) return null;
        const releases = await res.json();
        if (!Array.isArray(releases)) return null;

        // Prioritize published formal releases (newest first), then fall back to non-draft prereleases
        const published = releases.filter((r) => r && !r.draft);
        const formalReleases = published.filter((r) => !r.prerelease);
        const prereleases = published.filter((r) => r.prerelease);
        const state = { mac: null, win: null };
        scanReleasesForAssets(formalReleases, state);
        if (!state.mac || !state.win) {
          scanReleasesForAssets(prereleases, state);
        }

        applyResolvedAsset(macLink, state.mac);
        applyResolvedAsset(winLink, state.win);
        writeCache(state);
        isResolved = true;
        return state;
      } catch (_) {
        isResolved = true;
        return null;
      }
    })();

    // Ensure clicking either macOS or Windows direct download waits for dynamic resolution even right after page load
    function bindDirectDownloadClick(link) {
      if (!link) return;
      link.addEventListener("click", async (e) => {
        if (link.dataset.resolvedUrl) return;
        e.preventDefault();
        if (!isResolved) await resolvePromise;
        if (link.dataset.resolvedUrl) {
          window.location.assign(link.dataset.resolvedUrl);
        } else {
          window.open(FALLBACK_PAGE, "_blank", "noopener,noreferrer");
        }
      });
    }

    bindDirectDownloadClick(macLink);
    bindDirectDownloadClick(winLink);
  })();

  // Page 03 Interactive Interface Switcher
  const stageFrame = document.getElementById("stageFrame");
  const stageImg = document.getElementById("stageImg");
  const stageIndex = document.getElementById("stageIndex");
  const stageCaption = document.getElementById("stageCaption");
  const switchItems = Array.from(document.querySelectorAll(".switch-item"));

  switchItems.forEach((btn) => {
    btn.addEventListener("click", () => {
      if (btn.classList.contains("is-active")) return;
      switchItems.forEach((b) => {
        b.classList.remove("is-active");
        b.setAttribute("aria-selected", "false");
      });
      btn.classList.add("is-active");
      btn.setAttribute("aria-selected", "true");

      const nextSrc = btn.dataset.src;
      const nextIdx = btn.dataset.index || "";
      const nextCap = btn.dataset.caption || "";

      stageFrame?.classList.add("is-swapping");
      setTimeout(() => {
        if (stageImg && nextSrc) stageImg.src = nextSrc;
        if (stageIndex) stageIndex.textContent = nextIdx;
        if (stageCaption) stageCaption.textContent = nextCap;
        if (stageFrame && nextSrc) {
          stageFrame.dataset.lightbox = nextSrc;
          stageFrame.dataset.caption = nextCap;
        }
        stageFrame?.classList.remove("is-swapping");
      }, 140);
    });
  });

  // Right-Edge Vertical Drafting Ruler Scroll Progress & Active Section
  const rulerNeedle = document.getElementById("rulerNeedle");
  const rulerPct = document.getElementById("rulerPct");
  const rulerLinks = Array.from(document.querySelectorAll(".ruler-link"));
  const sections = rulerLinks
    .map((link) => document.getElementById(link.dataset.section || ""))
    .filter(Boolean);

  function updateRuler() {
    const scrollY = window.scrollY || document.documentElement.scrollTop || 0;
    const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
    const ratio = Math.min(1, Math.max(0, scrollY / maxScroll));
    const pct = Math.round(ratio * 100);
    const trackH = rulerNeedle?.parentElement?.clientHeight || 140;
    if (rulerNeedle) rulerNeedle.style.top = `${Math.round(ratio * trackH)}px`;
    if (rulerPct) rulerPct.textContent = `${String(pct).padStart(3, "0")}%`;

    let activeId = sections[0]?.id || "overview";
    if (ratio >= 0.96 && sections.length) {
      activeId = sections[sections.length - 1].id;
    } else {
      const probeY = window.innerHeight * 0.38;
      for (const sec of sections) {
        if (sec.getBoundingClientRect().top <= probeY) activeId = sec.id;
      }
    }
    rulerLinks.forEach((link) => {
      link.classList.toggle("is-active", link.dataset.section === activeId);
    });
  }

  window.addEventListener("scroll", updateRuler, { passive: true });
  window.addEventListener("resize", updateRuler, { passive: true });
  updateRuler();

  // Minimal Lightbox Preview
  const lightbox = document.getElementById("lightbox");
  const lightboxImg = document.getElementById("lightboxImg");
  const lightboxCaption = document.getElementById("lightboxCaption");
  const lightboxClose = document.getElementById("lightboxClose");

  function openLightbox(src, caption) {
    if (!lightbox || !lightboxImg) return;
    lightboxImg.src = src;
    lightboxImg.alt = caption || "Plane 界面预览";
    if (lightboxCaption) lightboxCaption.textContent = caption || "PREVIEW";
    lightbox.classList.add("is-open");
    lightbox.setAttribute("aria-hidden", "false");
  }

  function closeLightbox() {
    if (!lightbox) return;
    lightbox.classList.remove("is-open");
    lightbox.setAttribute("aria-hidden", "true");
  }

  document.querySelectorAll("[data-lightbox]").forEach((el) => {
    el.addEventListener("click", () => {
      const src = el.getAttribute("data-lightbox");
      const cap = el.getAttribute("data-caption") || "";
      if (src) openLightbox(src, cap);
    });
  });

  lightboxClose?.addEventListener("click", closeLightbox);
  lightbox?.addEventListener("click", (e) => {
    if (e.target === lightbox) closeLightbox();
  });
  window.addEventListener("keydown", (e) => {
    if (e.key === "Escape") closeLightbox();
  });
})();
