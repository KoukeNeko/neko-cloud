// Unified Google Drive-level file preview engine for Neko Cloud Web and public share links.
import {
  classifyFile, extOfName, stemOfName, looksLikeBinary, decodeTextBytes,
  detectCsvDelimiter, parseCSV, srtToVtt, parseRTF, extractReadableStrings,
  parseVCF, parseICS, parseEML, parseSTL, parseOBJ, buildArchiveTree,
} from "./preview-parsers.js";
export * from "./preview-parsers.js";

const esc = (v) => String(v ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const icon = (name, cls = "") => `<span class="i ${cls}" aria-hidden="true">${name}</span>`;
const fmtBytes = (n) => {
  if (n == null || n < 0) return "—";
  if (!n) return "0 B";
  const u = ["B", "KB", "MB", "GB", "TB"];
  const i = Math.min(u.length - 1, Math.floor(Math.log(n) / Math.log(1024)));
  return (n / 1024 ** i).toFixed(i >= 3 ? 2 : i ? 1 : 0).replace(/\.0$/, "") + " " + u[i];
};

// ---- lazy vendor loaders ----

const scriptPromises = new Map();
function loadScript(src) {
  if (scriptPromises.has(src)) return scriptPromises.get(src);
  const p = new Promise((resolve, reject) => {
    const s = document.createElement("script");
    s.src = src;
    s.async = true;
    s.onload = () => resolve();
    s.onerror = () => reject(new Error(`無法載入元件：${src}`));
    document.head.append(s);
  });
  scriptPromises.set(src, p);
  return p;
}

let pdfjsP = null;
async function getPdfJs() {
  if (!pdfjsP) {
    pdfjsP = import("/vendor/pdfjs/pdf.min.mjs").then((m) => {
      m.GlobalWorkerOptions.workerSrc = "/vendor/pdfjs/pdf.worker.min.mjs";
      return m;
    });
  }
  return pdfjsP;
}

async function getJSZip() {
  if (!window.JSZip) await loadScript("/vendor/jszip.min.js");
  return window.JSZip;
}

async function getDocx() {
  await getJSZip();
  if (!window.docx) await loadScript("/vendor/docx-preview.min.js");
  return window.docx;
}

async function getXLSX() {
  if (!window.XLSX) await loadScript("/vendor/xlsx.full.min.js");
  return window.XLSX;
}

async function getHljs() {
  if (!window.hljs) await loadScript("/vendor/highlight.min.js");
  return window.hljs;
}

let markedP = null, purifyP = null, pptxP = null;
const getMarked = () => (markedP ??= import("/vendor/marked.esm.js").then((m) => m.marked || m.default));
const getPurify = () => (purifyP ??= import("/vendor/dompurify.es.mjs").then((m) => {
  const d = m.default || m;
  return typeof d === "function" ? d(window) : d;
}));
const getPptx = () => (pptxP ??= import("/vendor/pptx/index.js"));

// ---- fetch helpers ----

async function fetchBuffer(url, signal, maxBytes = null) {
  const headers = maxBytes ? { Range: `bytes=0-${maxBytes - 1}` } : undefined;
  const res = await fetch(url, { signal, headers });
  if (!res.ok) throw new Error(`伺服器回應 ${res.status}`);
  const buf = await res.arrayBuffer();
  const cr = res.headers.get("Content-Range");
  let total = buf.byteLength;
  if (cr) {
    const m = cr.match(/\/(\d+)$/);
    if (m) total = parseInt(m[1], 10);
  }
  return { buf, truncated: maxBytes != null && total > buf.byteLength, total };
}

function withParams(baseUrl, params) {
  const u = new URL(baseUrl, location.origin);
  for (const [k, v] of Object.entries(params)) {
    if (v != null && v !== "") u.searchParams.set(k, String(v));
  }
  return u.pathname + u.search;
}

function loadingHTML(msg = "正在準備預覽…") {
  return `<div class="pvx-state"><div class="pvx-spin">${icon("progress_activity")}</div><p>${esc(msg)}</p></div>`;
}

function fallbackHTML(name, size, msg, allowDownload = true) {
  return `<div class="pvx-card">${icon("draft", "pvx-big")}<b>${esc(name)}</b>
    <p class="pvx-dim">${fmtBytes(size)} · ${esc(msg)}</p>
    ${allowDownload ? `<button type="button" class="pvx-btn pvx-pri" data-pvx-dl>${icon("download")}下載檔案</button>` : ""}</div>`;
}

// ---- main entry ----

export function renderPreview(stage, source, options = {}) {
  const ac = new AbortController();
  if (options.signal) options.signal.addEventListener("abort", () => ac.abort(), { once: true });
  const cleanups = [() => ac.abort()];
  const onClean = (fn) => cleanups.push(fn);

  let destroyed = false;
  const controller = {
    destroy() {
      if (destroyed) return;
      destroyed = true;
      for (const fn of cleanups.splice(0)) {
        try { fn(); } catch {}
      }
      stage.innerHTML = "";
      if (options.pagerEl) options.pagerEl.innerHTML = "";
    },
    zoomIn: null,
    zoomOut: null,
    zoomReset: null,
    print: null,
    handleKey: null,
  };

  stage.innerHTML = "";
  if (options.pagerEl) {
    options.pagerEl.innerHTML = "";
    options.pagerEl.hidden = true;
  }

  const info = classifyFile(source.name, { asset: source.asset, motion: source.motion });
  const wireFallback = () => {
    stage.querySelector("[data-pvx-dl]")?.addEventListener("click", () => options.onDownload?.());
  };

  const run = async () => {
    try {
      switch (info.mode) {
        case "image-native":
        case "image-transcode":
        case "image-thumb":
          return renderImage(stage, source, info, options, controller, onClean, ac.signal);
        case "svg":
          return await renderSVG(stage, source, options, controller, onClean, ac.signal);
        case "pdf":
          return await renderPDF(stage, source.rawUrl, source.name, options, controller, onClean, ac.signal);
        case "video-native":
        case "video-transcode":
          return await renderVideo(stage, source, info, options, controller, onClean, ac.signal);
        case "audio-native":
        case "audio-transcode":
          return await renderAudio(stage, source, info, options, controller, onClean, ac.signal);
        case "docx":
          return await renderDocx(stage, source, options, controller, onClean, ac.signal);
        case "odt":
          return await renderODT(stage, source, options, controller, onClean, ac.signal);
        case "rtf":
          return await renderRTF(stage, source, options, controller, onClean, ac.signal);
        case "doc-legacy":
        case "ppt-legacy":
          return await renderLegacyOffice(stage, source, info, options, controller, onClean, ac.signal);
        case "iwork":
          return await renderIWork(stage, source, options, controller, onClean, ac.signal);
        case "sheet":
        case "csv":
          return await renderSpreadsheet(stage, source, info, options, controller, onClean, ac.signal);
        case "pptx":
          return await renderPPTX(stage, source, options, controller, onClean, ac.signal);
        case "odp":
          return await renderODP(stage, source, options, controller, onClean, ac.signal);
        case "epub":
          return await renderEPUB(stage, source, options, controller, onClean, ac.signal);
        case "font":
          return await renderFont(stage, source, ac.signal);
        case "eml":
          return await renderEML(stage, source, options, onClean, ac.signal);
        case "vcf":
          return await renderVCF(stage, source, ac.signal);
        case "ics":
          return await renderICS(stage, source, ac.signal);
        case "model3d":
          return await renderModel3D(stage, source, info, onClean, ac.signal);
        case "notebook":
          return await renderNotebook(stage, source, ac.signal);
        case "markdown":
        case "html":
        case "json":
        case "text":
          return await renderTextOrCode(stage, source, info, options, controller, onClean, ac.signal);
        case "archive":
          return await renderArchive(stage, source, options, controller, onClean, ac.signal);
        case "archive-unsupported":
          stage.innerHTML = fallbackHTML(source.name, source.size, "此壓縮格式目前僅支援下載後在本機開啟。", source.allowDownload !== false);
          return wireFallback();
        default:
          return await renderSniffed(stage, source, info, options, controller, onClean, ac.signal);
      }
    } catch (err) {
      if (ac.signal.aborted || destroyed) return;
      stage.innerHTML = fallbackHTML(source.name, source.size, err?.message || "無法預覽這個檔案。", source.allowDownload !== false);
      wireFallback();
    }
  };

  run();
  return controller;
}

function showPager(options, html) {
  if (!options.pagerEl) return null;
  options.pagerEl.innerHTML = html;
  options.pagerEl.hidden = false;
  return options.pagerEl;
}

// ---- 1. Image Viewer (zoom, pan, rotate, checkerboard, motion photo, RAW/HEIC transcode) ----

function renderImage(stage, source, info, options, controller, onClean) {
  let zoom = 1, rot = 0, panX = 0, panY = 0, checker = false, motionOn = false;
  const isTranscode = info.mode === "image-transcode";
  const imgUrl = info.mode === "image-thumb"
    ? source.thumbUrl
    : isTranscode && source.previewUrl
      ? withParams(source.previewUrl, { kind: "image" })
      : source.rawUrl;

  stage.innerHTML = `<div class="pvx-img-wrap${isTranscode ? " loading" : ""}" id="pvxImgWrap">
    ${isTranscode ? loadingHTML("正在解碼高畫質預覽…") : ""}
    <img id="pvxImg" alt="${esc(source.name)}" draggable="false">
  </div>`;
  const wrap = stage.querySelector("#pvxImgWrap");
  const img = stage.querySelector("#pvxImg");

  const apply = () => {
    img.style.transform = `translate(${panX}px, ${panY}px) scale(${zoom}) rotate(${rot}deg)`;
    wrap.classList.toggle("checker", checker);
    wrap.classList.toggle("zoomed", zoom > 1.01);
    const zBtn = options.pagerEl?.querySelector("[data-zreset]");
    if (zBtn) zBtn.textContent = `${Math.round(zoom * 100)}%`;
  };

  img.onload = () => {
    wrap.classList.remove("loading");
    wrap.querySelector(".pvx-state")?.remove();
  };
  img.onerror = () => {
    if (source.thumbUrl && img.src !== source.thumbUrl && !img.dataset.triedThumb) {
      img.dataset.triedThumb = "1";
      img.src = source.thumbUrl;
      return;
    }
    if (source.previewUrl && !img.dataset.triedPreview) {
      img.dataset.triedPreview = "1";
      img.src = withParams(source.previewUrl, { kind: "image" });
      return;
    }
    stage.innerHTML = fallbackHTML(source.name, source.size, "瀏覽器無法解碼這張圖片。", source.allowDownload !== false);
    stage.querySelector("[data-pvx-dl]")?.addEventListener("click", () => options.onDownload?.());
  };
  img.src = imgUrl;

  // Drag to pan when zoomed
  let drag = null;
  const onDown = (e) => {
    if (zoom <= 1.01 || e.button !== 0) return;
    drag = { x: e.clientX - panX, y: e.clientY - panY };
    wrap.classList.add("panning");
    e.preventDefault();
  };
  const onMove = (e) => {
    if (!drag) return;
    panX = e.clientX - drag.x;
    panY = e.clientY - drag.y;
    apply();
  };
  const onUp = () => { drag = null; wrap.classList.remove("panning"); };
  wrap.addEventListener("mousedown", onDown);
  window.addEventListener("mousemove", onMove);
  window.addEventListener("mouseup", onUp);
  onClean(() => { window.removeEventListener("mousemove", onMove); window.removeEventListener("mouseup", onUp); });

  const onWheel = (e) => {
    if (!e.ctrlKey && !e.metaKey && zoom <= 1.01) return;
    e.preventDefault();
    setZoom(zoom + (e.deltaY < 0 ? 0.25 : -0.25));
  };
  wrap.addEventListener("wheel", onWheel, { passive: false });
  wrap.addEventListener("dblclick", () => (zoom > 1.05 ? reset() : setZoom(2)));

  const setZoom = (z) => {
    zoom = Math.min(8, Math.max(0.25, Math.round(z * 100) / 100));
    if (zoom <= 1) { panX = 0; panY = 0; }
    apply();
  };
  const reset = () => { zoom = 1; panX = 0; panY = 0; apply(); };

  controller.zoomIn = () => setZoom(zoom + 0.25);
  controller.zoomOut = () => setZoom(zoom - 0.25);
  controller.zoomReset = reset;
  controller.print = () => {
    const w = window.open("", "_blank");
    if (!w) return;
    w.document.write(`<!doctype html><title>${esc(source.name)}</title><style>body{margin:0;display:grid;place-items:center;min-height:100vh}img{max-width:100%;max-height:100vh;object-fit:contain}</style><img src="${esc(img.src)}" onload="window.print()">`);
    w.document.close();
  };

  const pager = showPager(options, `
    <button type="button" class="ib" data-rotl title="向左旋轉">${icon("rotate_left")}</button>
    <button type="button" class="ib" data-rotr title="向右旋轉">${icon("rotate_right")}</button>
    <button type="button" class="ib" data-chk title="切換透明棋盤格背景">${icon("contrast")}</button>
    ${source.motionUrl ? `<button type="button" class="ib" data-mot title="播放動態相片">${icon("motion_photos_on")}</button>` : ""}
    <span class="vr"></span>
    <button type="button" class="ib" data-zout title="縮小 (-)">${icon("zoom_out")}</button>
    <button type="button" class="num zbtn" data-zreset title="重設大小">100%</button>
    <button type="button" class="ib" data-zin title="放大 (+)">${icon("zoom_in")}</button>
  `);
  if (pager) {
    pager.querySelector("[data-rotl]").onclick = () => { rot = (rot - 90) % 360; apply(); };
    pager.querySelector("[data-rotr]").onclick = () => { rot = (rot + 90) % 360; apply(); };
    pager.querySelector("[data-chk]").onclick = (e) => { checker = !checker; e.currentTarget.classList.toggle("on", checker); apply(); };
    pager.querySelector("[data-zout]").onclick = controller.zoomOut;
    pager.querySelector("[data-zin]").onclick = controller.zoomIn;
    pager.querySelector("[data-zreset]").onclick = reset;
    pager.querySelector("[data-mot]")?.addEventListener("click", (e) => {
      motionOn = !motionOn;
      e.currentTarget.classList.toggle("on", motionOn);
      wrap.querySelector("video")?.remove();
      if (motionOn) {
        img.hidden = true;
        const v = document.createElement("video");
        v.src = source.motionUrl;
        v.controls = true; v.autoplay = true; v.loop = true; v.playsInline = true;
        v.className = "pvx-motion";
        wrap.append(v);
      } else {
        img.hidden = false;
      }
    });
  }
}

// ---- SVG (Preview + Source toggle) ----

async function renderSVG(stage, source, options, controller, onClean, signal) {
  let mode = "preview";
  const { buf } = await fetchBuffer(source.rawUrl, signal, 2 * 1024 * 1024);
  if (signal.aborted) return;
  const { text } = decodeTextBytes(buf);
  const blobUrl = URL.createObjectURL(new Blob([buf], { type: "image/svg+xml" }));
  onClean(() => URL.revokeObjectURL(blobUrl));

  const draw = async () => {
    if (mode === "preview") {
      renderImage(stage, { ...source, rawUrl: blobUrl }, { mode: "image-native" }, options, controller, onClean);
    } else {
      await renderCodeString(stage, text, { lang: "xml", name: source.name, truncated: false }, options, controller);
    }
    const pager = options.pagerEl;
    if (pager) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "pvx-chip-btn";
      btn.innerHTML = mode === "preview" ? `${icon("code")}原始碼` : `${icon("image")}檢視圖片`;
      btn.onclick = () => { mode = mode === "preview" ? "code" : "preview"; draw(); };
      pager.prepend(btn);
    }
  };
  await draw();
}

// ---- 2. PDF.js High-DPI Viewer (text selection, search, outline/thumbnails, mobile-ready) ----

async function renderPDF(stage, url, name, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在載入 PDF 文件…");
  const pdfjs = await getPdfJs();
  if (signal.aborted) return;

  const loadingTask = pdfjs.getDocument({
    url,
    cMapUrl: "/vendor/pdfjs/cmaps/",
    cMapPacked: true,
    standardFontDataUrl: "/vendor/pdfjs/standard_fonts/",
  });
  onClean(() => loadingTask.destroy());

  const pdfDoc = await loadingTask.promise;
  if (signal.aborted) return;
  onClean(() => pdfDoc.destroy());
  options.onMeta?.({ pages: pdfDoc.numPages });

  let scale = 1.25, rot = 0, currentPage = 1, sidebarOpen = false;
  let searchMatches = [], searchIdx = -1, searchQuery = "";

  stage.innerHTML = `<div class="pvx-pdf-shell">
    <aside class="pvx-pdf-side" hidden><div class="pvx-pdf-side-tabs">
      <button type="button" class="on" data-pt="thumbs">縮圖</button>
      <button type="button" data-pt="outline">大綱</button>
    </div><div class="pvx-pdf-side-body"></div></aside>
    <div class="pvx-pdf-scroll" tabindex="0"><div class="pvx-pdf-pages"></div></div>
    <div class="pvx-find" hidden>
      <input type="search" placeholder="在 PDF 中搜尋…" aria-label="在 PDF 中搜尋">
      <span class="pvx-find-cnt"></span>
      <button type="button" class="ib" data-fprev title="上一個">${icon("chevron_left")}</button>
      <button type="button" class="ib" data-fnext title="下一個">${icon("chevron_right")}</button>
      <button type="button" class="ib" data-fclose title="關閉">${icon("close")}</button>
    </div>
  </div>`;

  const shell = stage.querySelector(".pvx-pdf-shell");
  const scrollEl = stage.querySelector(".pvx-pdf-scroll");
  const pagesEl = stage.querySelector(".pvx-pdf-pages");
  const sideEl = stage.querySelector(".pvx-pdf-side");
  const sideBody = stage.querySelector(".pvx-pdf-side-body");
  const findBar = stage.querySelector(".pvx-find");
  const findInput = findBar.querySelector("input");
  const findCnt = findBar.querySelector(".pvx-find-cnt");

  // Fit width automatically on narrow viewports
  const firstPage = await pdfDoc.getPage(1);
  if (signal.aborted) return;
  const baseVp = firstPage.getViewport({ scale: 1 });
  const availW = Math.max(280, scrollEl.clientWidth - 48);
  scale = Math.min(1.5, Math.max(0.5, Math.round((availW / baseVp.width) * 100) / 100));

  const pageSlots = [];
  const rendered = new Map();
  let observer = null;

  const updatePager = () => {
    const curIn = options.pagerEl?.querySelector("[data-pg-in]");
    if (curIn && document.activeElement !== curIn) curIn.value = String(currentPage);
    const prevB = options.pagerEl?.querySelector("[data-pg-prev]");
    const nextB = options.pagerEl?.querySelector("[data-pg-next]");
    if (prevB) prevB.disabled = currentPage <= 1;
    if (nextB) nextB.disabled = currentPage >= pdfDoc.numPages;
    const zBtn = options.pagerEl?.querySelector("[data-zreset]");
    if (zBtn) zBtn.textContent = `${Math.round(scale * 100)}%`;
  };

  const renderSlot = async (pageNum) => {
    if (rendered.has(pageNum) || signal.aborted) return;
    rendered.set(pageNum, "rendering");
    const slot = pageSlots[pageNum - 1];
    try {
      const page = await pdfDoc.getPage(pageNum);
      if (signal.aborted) return;
      const vp = page.getViewport({ scale, rotation: rot });
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      slot.style.width = `${Math.floor(vp.width)}px`;
      slot.style.height = `${Math.floor(vp.height)}px`;
      slot.style.setProperty("--scale-factor", String(vp.scale));
      slot.innerHTML = "";

      const canvas = document.createElement("canvas");
      canvas.width = Math.floor(vp.width * dpr);
      canvas.height = Math.floor(vp.height * dpr);
      canvas.style.width = `${Math.floor(vp.width)}px`;
      canvas.style.height = `${Math.floor(vp.height)}px`;
      slot.append(canvas);

      const ctx = canvas.getContext("2d", { alpha: false });
      const task = page.render({
        canvasContext: ctx,
        transform: dpr !== 1 ? [dpr, 0, 0, dpr, 0, 0] : null,
        viewport: vp,
      });
      await task.promise;
      if (signal.aborted) return;

      const textLayerDiv = document.createElement("div");
      textLayerDiv.className = "textLayer";
      slot.append(textLayerDiv);
      const tc = await page.getTextContent();
      if (signal.aborted) return;
      const tl = new pdfjs.TextLayer({ textContentSource: tc, container: textLayerDiv, viewport: vp });
      await tl.render();
      if (searchQuery) highlightTextLayer(textLayerDiv, searchQuery);
      rendered.set(pageNum, "done");
    } catch {
      rendered.delete(pageNum);
    }
  };

  const buildPages = () => {
    observer?.disconnect();
    rendered.clear();
    pagesEl.innerHTML = "";
    pageSlots.length = 0;
    const estVp = firstPage.getViewport({ scale, rotation: rot });
    for (let p = 1; p <= pdfDoc.numPages; p++) {
      const slot = document.createElement("div");
      slot.className = "pvx-pdf-page";
      slot.dataset.page = String(p);
      slot.style.width = `${Math.floor(estVp.width)}px`;
      slot.style.height = `${Math.floor(estVp.height)}px`;
      slot.innerHTML = `<span class="pvx-pdf-ph">第 ${p} 頁</span>`;
      pagesEl.append(slot);
      pageSlots.push(slot);
    }
    observer = new IntersectionObserver((entries) => {
      for (const en of entries) {
        if (en.isIntersecting) renderSlot(Number(en.target.dataset.page));
      }
    }, { root: scrollEl, rootMargin: "450px 0px" });
    for (const s of pageSlots) observer.observe(s);
    updatePager();
  };
  onClean(() => observer?.disconnect());

  scrollEl.addEventListener("scroll", () => {
    const mid = scrollEl.scrollTop + scrollEl.clientHeight * 0.35;
    for (let i = 0; i < pageSlots.length; i++) {
      const top = pageSlots[i].offsetTop;
      if (top + pageSlots[i].offsetHeight >= mid) {
        if (currentPage !== i + 1) {
          currentPage = i + 1;
          updatePager();
        }
        break;
      }
    }
  }, { passive: true });

  const goPage = (p) => {
    const target = Math.max(1, Math.min(pdfDoc.numPages, p));
    currentPage = target;
    pageSlots[target - 1]?.scrollIntoView({ behavior: "smooth", block: "start" });
    updatePager();
  };

  const setScale = (s) => {
    const prevPage = currentPage;
    scale = Math.min(4, Math.max(0.4, Math.round(s * 100) / 100));
    buildPages();
    pageSlots[prevPage - 1]?.scrollIntoView({ block: "start" });
  };

  // Sidebar: thumbnails & outline
  let sideTab = "thumbs", sideLoaded = new Set();
  const loadSide = async () => {
    if (!sidebarOpen) return;
    if (sideTab === "outline") {
      const outline = await pdfDoc.getOutline().catch(() => null);
      if (!outline?.length) {
        sideBody.innerHTML = `<p class="pvx-dim pvx-pad">這份文件沒有書籤大綱。</p>`;
        return;
      }
      const renderItems = (items, depth = 0) => items.map((it) => {
        const idx = sideItems.push(it) - 1;
        return `<button type="button" class="pvx-out-item" data-oi="${idx}" style="padding-left:${12 + depth * 14}px">${esc(it.title)}</button>`
          + (it.items?.length ? renderItems(it.items, depth + 1) : "");
      }).join("");
      const sideItems = [];
      sideBody.innerHTML = renderItems(outline);
      sideBody.querySelectorAll("[data-oi]").forEach((b) => (b.onclick = async () => {
        const it = sideItems[+b.dataset.oi];
        if (!it?.dest) return;
        const dest = typeof it.dest === "string" ? await pdfDoc.getDestination(it.dest) : it.dest;
        if (dest?.[0]) {
          const pageIdx = await pdfDoc.getPageIndex(dest[0]);
          goPage(pageIdx + 1);
        }
      }));
      return;
    }
    if (sideLoaded.has("thumbs")) return;
    sideLoaded.add("thumbs");
    sideBody.innerHTML = "";
    const count = Math.min(pdfDoc.numPages, 120);
    for (let p = 1; p <= count; p++) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "pvx-pdf-thumb";
      btn.innerHTML = `<canvas></canvas><span>${p}</span>`;
      btn.onclick = () => goPage(p);
      sideBody.append(btn);
      pdfDoc.getPage(p).then((pg) => {
        if (signal.aborted) return;
        const vp = pg.getViewport({ scale: 0.22 });
        const c = btn.querySelector("canvas");
        c.width = Math.floor(vp.width);
        c.height = Math.floor(vp.height);
        pg.render({ canvasContext: c.getContext("2d"), viewport: vp });
      }).catch(() => {});
    }
  };
  sideEl.querySelectorAll("[data-pt]").forEach((b) => (b.onclick = () => {
    sideTab = b.dataset.pt;
    sideEl.querySelectorAll("[data-pt]").forEach((x) => x.classList.toggle("on", x === b));
    loadSide();
  }));

  // In-PDF search
  function highlightTextLayer(tlDiv, q) {
    const low = q.toLowerCase();
    for (const sp of tlDiv.querySelectorAll("span")) {
      sp.classList.toggle("pvx-hit", !!low && sp.textContent.toLowerCase().includes(low));
    }
  }
  const runSearch = async (q) => {
    searchQuery = q.trim();
    searchMatches = [];
    searchIdx = -1;
    stage.querySelectorAll(".textLayer span.pvx-hit").forEach((s) => s.classList.remove("pvx-hit"));
    if (!searchQuery) { findCnt.textContent = ""; return; }
    const low = searchQuery.toLowerCase();
    for (let p = 1; p <= pdfDoc.numPages; p++) {
      if (signal.aborted) return;
      const pg = await pdfDoc.getPage(p);
      const tc = await pg.getTextContent();
      const txt = tc.items.map((x) => x.str).join(" ").toLowerCase();
      if (txt.includes(low)) searchMatches.push(p);
    }
    stage.querySelectorAll(".textLayer").forEach((tl) => highlightTextLayer(tl, searchQuery));
    if (searchMatches.length) {
      searchIdx = 0;
      findCnt.textContent = `1 / ${searchMatches.length} 頁`;
      goPage(searchMatches[0]);
    } else {
      findCnt.textContent = "找不到";
    }
  };
  const stepSearch = (d) => {
    if (!searchMatches.length) return;
    searchIdx = (searchIdx + d + searchMatches.length) % searchMatches.length;
    findCnt.textContent = `${searchIdx + 1} / ${searchMatches.length} 頁`;
    goPage(searchMatches[searchIdx]);
  };
  findInput.addEventListener("input", () => runSearch(findInput.value));
  findInput.addEventListener("keydown", (e) => {
    if (e.key === "Enter") { e.preventDefault(); stepSearch(e.shiftKey ? -1 : 1); }
    if (e.key === "Escape") { e.stopPropagation(); findBar.hidden = true; }
  });
  findBar.querySelector("[data-fprev]").onclick = () => stepSearch(-1);
  findBar.querySelector("[data-fnext]").onclick = () => stepSearch(1);
  findBar.querySelector("[data-fclose]").onclick = () => { findBar.hidden = true; runSearch(""); };

  controller.zoomIn = () => setScale(scale + 0.2);
  controller.zoomOut = () => setScale(scale - 0.2);
  controller.zoomReset = () => setScale(Math.min(1.5, Math.max(0.5, Math.round((Math.max(280, scrollEl.clientWidth - 48) / baseVp.width) * 100) / 100)));
  controller.print = () => {
    if (source.allowDownload === false) return;
    const fr = document.createElement("iframe");
    fr.style.cssText = "position:fixed;width:0;height:0;border:0;opacity:0";
    fr.src = url;
    document.body.append(fr);
    fr.onload = () => { try { fr.contentWindow.focus(); fr.contentWindow.print(); } catch {} setTimeout(() => fr.remove(), 60000); };
  };
  controller.handleKey = (ev) => {
    if ((ev.ctrlKey || ev.metaKey) && ev.key.toLowerCase() === "f") {
      ev.preventDefault();
      findBar.hidden = false;
      findInput.focus();
      findInput.select();
      return true;
    }
    if (ev.key === "Escape" && !findBar.hidden) {
      findBar.hidden = true;
      runSearch("");
      return true;
    }
    return false;
  };

  const pager = showPager(options, `
    <button type="button" class="ib" data-side title="縮圖與大綱">${icon("lists")}</button>
    <button type="button" class="ib" data-find title="搜尋文字 (Ctrl+F)">${icon("search")}</button>
    <span class="vr"></span>
    <button type="button" class="ib" data-pg-prev title="上一頁">${icon("remove")}</button>
    <span class="pvx-pg-box"><input class="pvx-pg-in num" data-pg-in type="number" min="1" max="${pdfDoc.numPages}" value="1" aria-label="頁碼"><span class="num">/ ${pdfDoc.numPages}</span></span>
    <button type="button" class="ib" data-pg-next title="下一頁">${icon("add")}</button>
    <span class="vr"></span>
    <button type="button" class="ib" data-rot title="旋轉 90°">${icon("rotate_right")}</button>
    <button type="button" class="ib" data-zout title="縮小">${icon("zoom_out")}</button>
    <button type="button" class="num zbtn" data-zreset title="符合寬度">${Math.round(scale * 100)}%</button>
    <button type="button" class="ib" data-zin title="放大">${icon("zoom_in")}</button>
  `);
  if (pager) {
    pager.querySelector("[data-side]").onclick = (e) => {
      sidebarOpen = !sidebarOpen;
      sideEl.hidden = !sidebarOpen;
      e.currentTarget.classList.toggle("on", sidebarOpen);
      loadSide();
    };
    pager.querySelector("[data-find]").onclick = () => {
      findBar.hidden = !findBar.hidden;
      if (!findBar.hidden) { findInput.focus(); findInput.select(); }
    };
    pager.querySelector("[data-pg-prev]").onclick = () => goPage(currentPage - 1);
    pager.querySelector("[data-pg-next]").onclick = () => goPage(currentPage + 1);
    pager.querySelector("[data-pg-in]").onchange = (e) => goPage(parseInt(e.target.value, 10) || 1);
    pager.querySelector("[data-rot]").onclick = () => { rot = (rot + 90) % 360; buildPages(); };
    pager.querySelector("[data-zout]").onclick = controller.zoomOut;
    pager.querySelector("[data-zin]").onclick = controller.zoomIn;
    pager.querySelector("[data-zreset]").onclick = controller.zoomReset;
  }

  buildPages();
}

const fmtSec = (s) => {
  s = Math.max(0, Math.floor(s));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), sec = s % 60;
  return h ? `${h}:${String(m).padStart(2, "0")}:${String(sec).padStart(2, "0")}` : `${m}:${String(sec).padStart(2, "0")}`;
};

// ---- 3. Video & Audio (native + seamless ffmpeg transcode fallback + subtitles + lyrics) ----

async function renderVideo(stage, source, info, options, controller, onClean, signal) {
  let useTranscode = info.mode === "video-transcode";
  let probe = null;
  if (source.previewUrl) {
    probe = await fetch(withParams(source.previewUrl, { probe: 1 }), { signal })
      .then((r) => (r.ok ? r.json() : null)).catch(() => null);
    if (signal.aborted) return;
  }

  stage.innerHTML = `<div class="pvx-video-wrap">
    <video id="pvxVid" controls autoplay playsinline ${source.thumbUrl ? `poster="${esc(source.thumbUrl)}"` : ""}></video>
    <div class="pvx-video-bar" id="pvxVidBar" hidden></div>
  </div>`;
  const video = stage.querySelector("#pvxVid");
  const bar = stage.querySelector("#pvxVidBar");
  const trackBlobUrls = [];
  onClean(() => trackBlobUrls.forEach((u) => URL.revokeObjectURL(u)));
  onClean(() => { video.pause(); video.removeAttribute("src"); video.load(); });

  // Attach sidecar subtitles (.srt / .vtt) and embedded subtitles (via ffmpeg)
  const addTracks = async () => {
    for (const sub of (source.subtitles || [])) {
      let trackUrl = sub.url;
      if (sub.isSrt) {
        try {
          const text = await (await fetch(sub.url, { signal })).text();
          const bUrl = URL.createObjectURL(new Blob([srtToVtt(text)], { type: "text/vtt" }));
          trackBlobUrls.push(bUrl);
          trackUrl = bUrl;
        } catch { continue; }
      }
      const tr = document.createElement("track");
      tr.kind = "subtitles";
      tr.label = sub.label;
      tr.src = trackUrl;
      video.append(tr);
    }
    if (probe?.subtitles?.length && source.previewUrl) {
      for (const s of probe.subtitles) {
        const tr = document.createElement("track");
        tr.kind = "subtitles";
        tr.label = [s.title, s.lang].filter(Boolean).join(" · ") || `字幕 #${s.index}`;
        tr.src = withParams(source.previewUrl, { sub: s.index });
        video.append(tr);
      }
    }
  };
  addTracks();

  let seekOffset = 0;
  const startStream = (t = 0) => {
    seekOffset = t;
    const url = useTranscode && source.previewUrl
      ? withParams(source.previewUrl, { kind: "video", ...(t > 0 ? { t: t.toFixed(1) } : {}) })
      : source.rawUrl;
    video.src = url;
    if (useTranscode && probe?.durationSec > 0) {
      bar.hidden = false;
      paintSeekBar();
    }
  };

  const paintSeekBar = () => {
    if (!probe?.durationSec) return;
    bar.innerHTML = `<span class="pvx-badge">轉碼串流</span>
      <span class="num" id="pvxCurT">${fmtSec(seekOffset)}</span>
      <input type="range" id="pvxSeek" min="0" max="${Math.floor(probe.durationSec)}" value="${Math.floor(seekOffset)}" aria-label="影片時間軸">
      <span class="num">${fmtSec(probe.durationSec)}</span>`;
    bar.querySelector("#pvxSeek").onchange = (e) => startStream(Number(e.target.value) || 0);
  };

  video.addEventListener("timeupdate", () => {
    const cur = bar.querySelector("#pvxCurT");
    const rng = bar.querySelector("#pvxSeek");
    if (cur && rng) {
      const t = seekOffset + (video.currentTime || 0);
      cur.textContent = fmtSec(t);
      if (document.activeElement !== rng) rng.value = String(Math.floor(t));
    }
  });

  video.onerror = () => {
    if (!useTranscode && source.previewUrl) {
      useTranscode = true;
      startStream(0);
      return;
    }
    stage.innerHTML = fallbackHTML(source.name, source.size, "無法在瀏覽器中播放這部影片。", source.allowDownload !== false);
    stage.querySelector("[data-pvx-dl]")?.addEventListener("click", () => options.onDownload?.());
  };

  startStream(0);

  const pager = showPager(options, `
    <span class="pvx-dim pvx-sm">${[probe?.width && probe?.height ? `${probe.width}×${probe.height}` : "", probe?.videoCodec?.toUpperCase()].filter(Boolean).join(" · ") || "影片"}</span>
    <span class="vr"></span>
    ${[0.5, 1, 1.25, 1.5, 2].map((r) => `<button type="button" class="pvx-chip-btn ${r === 1 ? "on" : ""}" data-rate="${r}">${r}x</button>`).join("")}
  `);
  pager?.querySelectorAll("[data-rate]").forEach((b) => (b.onclick = () => {
    video.playbackRate = Number(b.dataset.rate);
    pager.querySelectorAll("[data-rate]").forEach((x) => x.classList.toggle("on", x === b));
  }));
}

const AUDIO_BARS = 200; // matches the server's audioPeakBars
const AUDIO_RATES = [0.75, 1, 1.25, 1.5, 2];

async function renderAudio(stage, source, info, options, controller, onClean, signal) {
  let useTranscode = info.mode === "audio-transcode";
  let seekOffset = 0, duration = 0, rateIdx = AUDIO_RATES.indexOf(1);
  const ext = (source.name.includes(".") ? source.name.split(".").pop() : "").toUpperCase();
  const bars = Array.from({ length: AUDIO_BARS }, () => "<i></i>").join("");

  stage.innerHTML = `<div class="pvx-audio">
    <div class="pvx-au-head">
      <div class="pvx-au-cover">${icon("graphic_eq")}</div>
      <div class="pvx-au-meta">
        <div class="pvx-au-tags">${ext ? `<span class="pvx-au-tag">${esc(ext)}</span>` : ""}${useTranscode ? `<span class="pvx-au-tag">轉碼</span>` : ""}</div>
      </div>
    </div>
    <div class="pvx-wave" tabindex="0" role="slider" aria-label="播放位置" aria-valuemin="0" aria-valuenow="0">
      <div class="pvx-wave-bars">${bars}</div>
      <div class="pvx-wave-bars pvx-wave-played" aria-hidden="true">${bars}</div>
      <span class="pvx-wave-head"></span>
      <span class="pvx-wave-tip num" hidden></span>
    </div>
    <div class="pvx-au-times num"><span data-cur>0:00</span><span data-left></span></div>
    <div class="pvx-au-ctrl">
      <div class="pvx-au-vol">
        <button type="button" class="pvx-au-ib" data-mute title="靜音">${icon("volume_up")}</button>
        <input type="range" min="0" max="1" step="0.01" value="1" aria-label="音量" data-vol>
      </div>
      <div class="pvx-au-mid">
        <button type="button" class="pvx-au-ib" data-back title="倒轉 10 秒">${icon("replay_10")}</button>
        <button type="button" class="pvx-au-play" data-play title="播放">${icon("play_arrow")}</button>
        <button type="button" class="pvx-au-ib" data-fwd title="快轉 10 秒">${icon("forward_10")}</button>
      </div>
      <button type="button" class="pvx-au-rate num" data-rate title="播放速度">1×</button>
    </div>
    <audio autoplay preload="metadata"></audio>
  </div>`;

  const root = stage.querySelector(".pvx-audio");
  const aud = root.querySelector("audio");
  const wave = root.querySelector(".pvx-wave");
  const tip = root.querySelector(".pvx-wave-tip");
  const playBtn = root.querySelector("[data-play]");
  onClean(() => { aud.pause(); aud.removeAttribute("src"); aud.load(); });

  const now = () => seekOffset + (aud.currentTime || 0);
  const paint = (t = now()) => {
    const p = duration ? Math.min(1, t / duration) : 0;
    wave.style.setProperty("--p", p);
    wave.setAttribute("aria-valuenow", Math.floor(t));
    wave.setAttribute("aria-valuetext", fmtSec(t));
    root.querySelector("[data-cur]").textContent = fmtSec(t);
    root.querySelector("[data-left]").textContent = duration ? "-" + fmtSec(duration - t) : "";
  };
  const setDuration = (d) => {
    if (!(d > 0) || duration) return;
    duration = d;
    wave.setAttribute("aria-valuemax", Math.floor(d));
    paint();
  };
  // A transcoded stream can't seek, so seeking restarts it from the server at that position.
  const startStream = (t = 0) => {
    seekOffset = t;
    aud.src = useTranscode && source.previewUrl
      ? withParams(source.previewUrl, { kind: "audio", ...(t > 0 ? { t: t.toFixed(1) } : {}) })
      : source.rawUrl;
  };
  const seek = (t) => {
    t = Math.max(0, Math.min(duration || Infinity, t));
    if (useTranscode) startStream(t);
    else aud.currentTime = t;
    paint(t);
  };
  const toggle = () => (aud.paused ? aud.play().catch(() => {}) : aud.pause());

  aud.onloadedmetadata = () => { if (!useTranscode && Number.isFinite(aud.duration)) setDuration(aud.duration); };
  aud.ontimeupdate = () => paint();
  aud.onplay = aud.onpause = () => {
    playBtn.innerHTML = icon(aud.paused ? "play_arrow" : "pause");
    playBtn.title = aud.paused ? "播放" : "暫停";
  };
  aud.onerror = () => {
    if (!useTranscode && source.previewUrl) {
      useTranscode = true;
      startStream(seekOffset);
      return;
    }
    stage.innerHTML = fallbackHTML(source.name, source.size, "瀏覽器無法播放這個音訊格式。", source.allowDownload !== false);
    stage.querySelector("[data-pvx-dl]")?.addEventListener("click", () => options.onDownload?.());
  };

  playBtn.onclick = toggle;
  root.querySelector("[data-back]").onclick = () => seek(now() - 10);
  root.querySelector("[data-fwd]").onclick = () => seek(now() + 10);
  root.querySelector("[data-rate]").onclick = (e) => {
    rateIdx = (rateIdx + 1) % AUDIO_RATES.length;
    aud.playbackRate = aud.defaultPlaybackRate = AUDIO_RATES[rateIdx]; // the default survives a restarted stream
    e.currentTarget.textContent = AUDIO_RATES[rateIdx] + "×";
  };
  const muteBtn = root.querySelector("[data-mute]"), vol = root.querySelector("[data-vol]");
  const paintVol = () => {
    muteBtn.innerHTML = icon(aud.muted || aud.volume === 0 ? "volume_off" : "volume_up");
    muteBtn.title = aud.muted ? "取消靜音" : "靜音";
    vol.value = aud.muted ? 0 : aud.volume;
  };
  muteBtn.onclick = () => { aud.muted = !aud.muted; paintVol(); };
  vol.oninput = () => { aud.volume = Number(vol.value); aud.muted = aud.volume === 0; paintVol(); };

  const at = (ev) => {
    const r = wave.getBoundingClientRect();
    return Math.max(0, Math.min(1, (ev.clientX - r.left) / r.width)) * duration;
  };
  let dragging = false;
  wave.onpointerdown = (ev) => {
    if (!duration) return;
    dragging = true;
    wave.setPointerCapture(ev.pointerId);
    paint(at(ev));
  };
  wave.onpointermove = (ev) => {
    if (!duration) return;
    const t = at(ev);
    tip.hidden = false;
    tip.textContent = fmtSec(t);
    tip.style.left = (t / duration) * 100 + "%";
    if (dragging) paint(t);
  };
  wave.onpointerup = (ev) => { if (dragging) { dragging = false; seek(at(ev)); } };
  wave.onpointerleave = () => { if (!dragging) tip.hidden = true; };
  wave.onkeydown = (ev) => {
    const d = { ArrowLeft: -5, ArrowRight: 5 }[ev.key];
    if (!d || !duration) return;
    ev.preventDefault();
    ev.stopPropagation(); // the host's arrow keys switch files
    seek(now() + d);
  };
  controller.handleKey = (ev) => {
    if (ev.key !== " " || ev.target.closest?.("input,textarea,button,select")) return false;
    ev.preventDefault();
    toggle();
    return true;
  };

  startStream(0);
  paint();

  if (source.previewUrl) {
    fetch(withParams(source.previewUrl, { probe: "audio" }), { signal })
      .then((r) => (r.ok ? r.json() : null))
      .then((m) => m && !signal.aborted && fillMeta(m))
      .catch(() => {}); // the player works without tags; the bare format tag stays
    fetch(withParams(source.previewUrl, { kind: "peaks" }), { signal })
      .then((r) => (r.ok ? r.json() : null))
      .then((peaks) => {
        if (!Array.isArray(peaks) || signal.aborted) return;
        root.querySelectorAll(".pvx-wave-bars").forEach((row) => {
          [...row.children].forEach((b, k) => (b.style.height = Math.max(6, peaks[k] ?? 0) + "%"));
        });
        wave.classList.add("ready");
      })
      .catch(() => {}); // without peaks the scrubber stays a flat line and still seeks
  }
  if (source.lyricsUrl) {
    fetch(source.lyricsUrl, { signal }).then((r) => (r.ok ? r.text() : "")).then((text) => {
      if (text && !signal.aborted) root.insertAdjacentHTML("beforeend", `<pre class="pvx-lyrics">${esc(text)}</pre>`);
    }).catch(() => {});
  }

  function fillMeta(m) {
    setDuration(m.durationSec);
    const tags = [
      m.codec || ext,
      m.sampleRate && `${+(m.sampleRate / 1000).toFixed(1)} kHz`,
      m.bitDepth ? `${m.bitDepth}-bit` : m.bitrate && `${m.bitrate} kbps`,
      useTranscode && "轉碼",
    ].filter(Boolean);
    const sub = [m.artist, m.album].filter(Boolean).join(" · ");
    root.querySelector(".pvx-au-meta").innerHTML = `
      ${m.title ? `<div class="pvx-au-title">${esc(m.title)}</div>` : ""}
      ${sub ? `<div class="pvx-au-sub">${esc(sub)}</div>` : ""}
      <div class="pvx-au-tags">${tags.map((t) => `<span class="pvx-au-tag">${esc(t)}</span>`).join("")}</div>`;
    if (m.hasCover) {
      const img = new Image();
      img.alt = "";
      img.onload = () => root.querySelector(".pvx-au-cover").replaceChildren(img);
      img.src = withParams(source.previewUrl, { kind: "image" });
    }
  }
}

// ---- 4. Word / ODT / RTF / Legacy DOC & PPT / iWork ----

async function renderDocx(stage, source, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在排版 Word 文件…");
  const [{ buf }, docx] = await Promise.all([fetchBuffer(source.rawUrl, signal), getDocx()]);
  if (signal.aborted) return;

  stage.innerHTML = `<div class="pvx-doc-scroll"><div class="pvx-doc-host" id="pvxDocx"></div></div>`;
  const host = stage.querySelector("#pvxDocx");
  await docx.renderAsync(buf, host, null, {
    className: "pvx-docx",
    inWrapper: true,
    ignoreWidth: false,
    ignoreHeight: false,
    breakPages: true,
    renderHeaders: true,
    renderFooters: true,
    renderFootnotes: true,
    renderEndnotes: true,
  });

  let zoom = 1;
  const setZoom = (z) => {
    zoom = Math.min(2.5, Math.max(0.5, Math.round(z * 100) / 100));
    host.style.zoom = String(zoom);
    const b = options.pagerEl?.querySelector("[data-zreset]");
    if (b) b.textContent = `${Math.round(zoom * 100)}%`;
  };
  controller.zoomIn = () => setZoom(zoom + 0.15);
  controller.zoomOut = () => setZoom(zoom - 0.15);
  controller.zoomReset = () => setZoom(1);
  controller.print = () => {
    const w = window.open("", "_blank");
    if (!w) return;
    w.document.write(`<!doctype html><title>${esc(source.name)}</title><style>body{margin:0;background:#fff}@media print{body{margin:0}}</style>${host.innerHTML}`);
    w.document.close();
    setTimeout(() => w.print(), 250);
  };

  const pager = showPager(options, `
    <span class="pvx-dim pvx-sm">Word 文件</span><span class="vr"></span>
    <button type="button" class="ib" data-zout title="縮小">${icon("zoom_out")}</button>
    <button type="button" class="num zbtn" data-zreset title="原始大小">100%</button>
    <button type="button" class="ib" data-zin title="放大">${icon("zoom_in")}</button>
  `);
  if (pager) {
    pager.querySelector("[data-zout]").onclick = controller.zoomOut;
    pager.querySelector("[data-zin]").onclick = controller.zoomIn;
    pager.querySelector("[data-zreset]").onclick = controller.zoomReset;
  }
}

async function renderODT(stage, source, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在解析 OpenDocument 文件…");
  const [{ buf }, JSZip, purify] = await Promise.all([fetchBuffer(source.rawUrl, signal), getJSZip(), getPurify()]);
  if (signal.aborted) return;

  const zip = await JSZip.loadAsync(buf);
  const xmlStr = await zip.file("content.xml")?.async("string");
  if (!xmlStr) throw new Error("無效的 ODT 檔案");
  const doc = new DOMParser().parseFromString(xmlStr, "application/xml");

  const imgUrls = new Map();
  onClean(() => imgUrls.forEach((u) => URL.revokeObjectURL(u)));
  for (const [p, entry] of Object.entries(zip.files)) {
    if (!entry.dir && p.startsWith("Pictures/")) {
      const b = await entry.async("blob");
      imgUrls.set(p, URL.createObjectURL(b));
    }
  }

  const walk = (node) => {
    if (node.nodeType === 3) return esc(node.textContent);
    if (node.nodeType !== 1) return "";
    const ln = node.localName;
    const kids = [...node.childNodes].map(walk).join("");
    if (ln === "h") {
      const lvl = Math.min(6, Math.max(1, parseInt(node.getAttribute("text:outline-level") || "2", 10)));
      return `<h${lvl}>${kids}</h${lvl}>`;
    }
    if (ln === "p") return `<p>${kids || "&nbsp;"}</p>`;
    if (ln === "list") return `<ul>${kids}</ul>`;
    if (ln === "list-item") return `<li>${kids}</li>`;
    if (ln === "table") return `<table>${kids}</table>`;
    if (ln === "table-row") return `<tr>${kids}</tr>`;
    if (ln === "table-cell") return `<td>${kids}</td>`;
    if (ln === "a") return `<a href="${esc(node.getAttribute("xlink:href") || "#")}" target="_blank" rel="noopener">${kids}</a>`;
    if (ln === "line-break") return "<br>";
    if (ln === "tab") return "&emsp;";
    if (ln === "s") return "&nbsp;".repeat(Math.max(1, parseInt(node.getAttribute("text:c") || "1", 10)));
    if (ln === "image") {
      const href = node.getAttribute("xlink:href") || "";
      const u = imgUrls.get(href);
      return u ? `<img src="${u}" alt="">` : "";
    }
    return kids;
  };
  const bodyNode = doc.getElementsByTagNameNS("*", "text")[0] || doc.documentElement;
  const html = purify.sanitize(walk(bodyNode), { ADD_ATTR: ["target"] });
  renderDocumentPage(stage, source.name, html, options, controller, "ODT 文件");
}

async function renderRTF(stage, source, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在解析 RTF 文件…");
  const [{ buf }, purify] = await Promise.all([fetchBuffer(source.rawUrl, signal), getPurify()]);
  if (signal.aborted) return;
  const html = purify.sanitize(parseRTF(buf));
  renderDocumentPage(stage, source.name, html, options, controller, "RTF 文件");
}

async function renderLegacyOffice(stage, source, info, options, controller, onClean, signal) {
  // Prefer LibreOffice server conversion if available, otherwise fall back to pure-JS UTF-16/ASCII extraction.
  if (source.previewUrl) {
    const pdfUrl = withParams(source.previewUrl, { kind: "pdf" });
    try {
      const probe = await fetch(pdfUrl, { method: "HEAD", signal });
      if (probe.ok) {
        return await renderPDF(stage, pdfUrl, source.name, options, controller, onClean, signal);
      }
    } catch {}
  }
  stage.innerHTML = loadingHTML("正在提取文件文字內容…");
  const { buf } = await fetchBuffer(source.rawUrl, signal, 8 * 1024 * 1024);
  if (signal.aborted) return;
  const text = extractReadableStrings(buf, 3);
  if (!text) {
    throw new Error("此舊版二進位 Office 檔案沒有可提取的文字內容，請下載後開啟。");
  }
  const html = `<div class="pvx-banner">${icon("info")}<span>此為舊版二進位 ${esc(info.ext.toUpperCase())} 格式，以下顯示從檔案擷取的純文字內容；如需完整排版請下載開啟。</span></div>`
    + text.split(/\n{2,}/).map((p) => `<p>${esc(p).replace(/\n/g, "<br>")}</p>`).join("");
  renderDocumentPage(stage, source.name, html, options, controller, `${info.ext.toUpperCase()} 文字檢視`);
}

async function renderIWork(stage, source, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在讀取 Apple 文件預覽…");
  const [{ buf }, JSZip] = await Promise.all([fetchBuffer(source.rawUrl, signal), getJSZip()]);
  if (signal.aborted) return;
  const zip = await JSZip.loadAsync(buf).catch(() => null);
  if (!zip) throw new Error("無法讀取此 Apple 文件套件，請下載後開啟。");
  const pdfEntry = zip.file("QuickLook/Preview.pdf") || zip.file("preview.pdf");
  if (pdfEntry) {
    const pdfBytes = await pdfEntry.async("blob");
    const u = URL.createObjectURL(pdfBytes);
    onClean(() => URL.revokeObjectURL(u));
    return await renderPDF(stage, u, source.name, options, controller, onClean, signal);
  }
  const imgEntry = zip.file("QuickLook/Thumbnail.jpg") || zip.file("QuickLook/Thumbnail.png");
  if (imgEntry) {
    const imgBlob = await imgEntry.async("blob");
    const u = URL.createObjectURL(imgBlob);
    onClean(() => URL.revokeObjectURL(u));
    return renderImage(stage, { ...source, rawUrl: u }, { mode: "image-native" }, options, controller, onClean);
  }
  throw new Error("這個 Apple iWork 檔案在儲存時未包含預覽資料，請下載後開啟。");
}

function renderDocumentPage(stage, name, html, options, controller, badge) {
  stage.innerHTML = `<div class="pvx-doc-scroll"><article class="pvx-paper pvx-prose">${html}</article></div>`;
  const paper = stage.querySelector(".pvx-paper");
  let zoom = 1;
  const setZoom = (z) => {
    zoom = Math.min(2.2, Math.max(0.6, Math.round(z * 100) / 100));
    paper.style.zoom = String(zoom);
    const b = options.pagerEl?.querySelector("[data-zreset]");
    if (b) b.textContent = `${Math.round(zoom * 100)}%`;
  };
  controller.zoomIn = () => setZoom(zoom + 0.15);
  controller.zoomOut = () => setZoom(zoom - 0.15);
  controller.zoomReset = () => setZoom(1);
  controller.print = () => {
    const w = window.open("", "_blank");
    if (!w) return;
    w.document.write(`<!doctype html><title>${esc(name)}</title><style>body{font:15px/1.7 system-ui,"Noto Sans TC",sans-serif;max-width:780px;margin:32px auto;padding:0 24px;color:#111}table{border-collapse:collapse;width:100%}td,th{border:1px solid #ccc;padding:6px 10px}img{max-width:100%}</style>${html}`);
    w.document.close();
    setTimeout(() => w.print(), 200);
  };
  const pager = showPager(options, `
    <span class="pvx-dim pvx-sm">${esc(badge)}</span><span class="vr"></span>
    <button type="button" class="ib" data-zout title="縮小">${icon("zoom_out")}</button>
    <button type="button" class="num zbtn" data-zreset title="原始大小">100%</button>
    <button type="button" class="ib" data-zin title="放大">${icon("zoom_in")}</button>
  `);
  if (pager) {
    pager.querySelector("[data-zout]").onclick = controller.zoomOut;
    pager.querySelector("[data-zin]").onclick = controller.zoomIn;
    pager.querySelector("[data-zreset]").onclick = controller.zoomReset;
  }
}

// ---- 5. Spreadsheets (.xlsx, .xls, .ods, .csv, .tsv) ----

function colLetter(idx) {
  let s = "", n = idx + 1;
  while (n > 0) { const m = (n - 1) % 26; s = String.fromCharCode(65 + m) + s; n = Math.floor((n - 1) / 26); }
  return s;
}

async function renderSpreadsheet(stage, source, info, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在載入試算表…");
  let sheets = []; // [{ name, rows, merges, cols }]
  let rawText = null, csvEncoding = "auto";
  const isCsv = info.mode === "csv";

  const loadCsv = async () => {
    const { buf } = await fetchBuffer(source.rawUrl, signal, 8 * 1024 * 1024);
    if (signal.aborted) return;
    const dec = decodeTextBytes(buf, csvEncoding);
    rawText = dec.text;
    const rows = parseCSV(rawText, detectCsvDelimiter(rawText, info.ext));
    sheets = [{ name: source.name, rows: rows.map((r) => r.map((v) => ({ v }))), merges: [], cols: [] }];
  };

  if (isCsv) {
    await loadCsv();
  } else {
    const [{ buf }, XLSX] = await Promise.all([fetchBuffer(source.rawUrl, signal), getXLSX()]);
    if (signal.aborted) return;
    const wb = XLSX.read(buf, { type: "array", cellNF: true, cellDates: true });
    sheets = wb.SheetNames.map((name) => {
      const ws = wb.Sheets[name];
      const ref = ws["!ref"] ? XLSX.utils.decode_range(ws["!ref"]) : { s: { r: 0, c: 0 }, e: { r: 0, c: 0 } };
      const maxR = Math.min(ref.e.r, 50000), maxC = Math.min(ref.e.c, 200);
      const rows = [];
      for (let r = 0; r <= maxR; r++) {
        const row = [];
        for (let c = 0; c <= maxC; c++) {
          const addr = XLSX.utils.encode_cell({ r, c });
          const cell = ws[addr];
          if (!cell) { row.push({ v: "" }); continue; }
          let v = cell.w ?? (cell.v instanceof Date ? cell.v.toLocaleDateString("zh-TW") : cell.v ?? "");
          row.push({ v: String(v), f: cell.f ? "=" + cell.f : "", num: cell.t === "n", link: cell.l?.Target });
        }
        rows.push(row);
      }
      return { name, rows, merges: ws["!merges"] || [], cols: ws["!cols"] || [] };
    });
  }
  if (signal.aborted) return;

  let activeSheet = 0, rowLimit = 400, query = "", viewMode = "table", activeCell = "A1", activeFormula = "";

  const draw = () => {
    if (viewMode === "raw" && rawText != null) {
      return renderCodeString(stage, rawText, { lang: "", name: source.name, truncated: false }, options, controller, () => {
        const tb = stage.querySelector(".pvx-code-bar");
        if (tb) {
          const btn = document.createElement("button");
          btn.type = "button"; btn.className = "pvx-chip-btn";
          btn.innerHTML = `${icon("table_chart")}表格檢視`;
          btn.onclick = () => { viewMode = "table"; draw(); };
          tb.prepend(btn);
        }
      });
    }

    const s = sheets[activeSheet] || { name: "", rows: [], merges: [], cols: [] };
    const totalRows = s.rows.length;
    const colCount = Math.max(1, ...s.rows.slice(0, 200).map((r) => r.length));
    const qLow = query.trim().toLowerCase();

    // Build merge lookup for fast cell rendering
    const mergeMaster = new Map(), mergeSkip = new Set();
    if (!qLow) {
      for (const m of s.merges) {
        if (m.e.r > rowLimit) continue;
        mergeMaster.set(`${m.s.r},${m.s.c}`, { rs: m.e.r - m.s.r + 1, cs: m.e.c - m.s.c + 1 });
        for (let r = m.s.r; r <= m.e.r; r++) {
          for (let c = m.s.c; c <= m.e.c; c++) {
            if (r !== m.s.r || c !== m.s.c) mergeSkip.add(`${r},${c}`);
          }
        }
      }
    }

    const filteredIndices = [];
    for (let r = 0; r < totalRows; r++) {
      if (!qLow || s.rows[r].some((c) => c.v.toLowerCase().includes(qLow))) {
        filteredIndices.push(r);
        if (filteredIndices.length >= rowLimit) break;
      }
    }

    const ths = Array.from({ length: colCount }, (_, c) => {
      const w = s.cols[c]?.wpx ? ` style="min-width:${Math.min(320, Math.max(64, s.cols[c].wpx))}px"` : "";
      return `<th${w}>${colLetter(c)}</th>`;
    }).join("");

    const bodyHTML = filteredIndices.map((r) => {
      const row = s.rows[r] || [];
      let tds = "";
      for (let c = 0; c < colCount; c++) {
        const k = `${r},${c}`;
        if (mergeSkip.has(k)) continue;
        const m = mergeMaster.get(k);
        const cell = row[c] || { v: "" };
        const span = m ? `${m.rs > 1 ? ` rowspan="${m.rs}"` : ""}${m.cs > 1 ? ` colspan="${m.cs}"` : ""}` : "";
        const hit = qLow && cell.v.toLowerCase().includes(qLow) ? " hit" : "";
        const cls = [cell.num ? "num" : "", hit].filter(Boolean).join(" ");
        const content = cell.link
          ? `<a href="${esc(cell.link)}" target="_blank" rel="noopener">${esc(cell.v)}</a>`
          : esc(cell.v);
        tds += `<td data-rc="${r},${c}"${span}${cls ? ` class="${cls}"` : ""}>${content}</td>`;
      }
      return `<tr><th>${r + 1}</th>${tds}</tr>`;
    }).join("");

    stage.innerHTML = `<div class="pvx-sheet-shell">
      <div class="pvx-sheet-top">
        <span class="pvx-cell-ref num" id="pvxCellRef">${esc(activeCell)}</span>
        <span class="pvx-cell-fx" id="pvxCellFx">${esc(activeFormula)}</span>
        <label class="pvx-search-in">${icon("search")}<input type="search" id="pvxSheetQ" value="${esc(query)}" placeholder="搜尋儲存格…"></label>
        ${isCsv ? `<select class="pvx-sel" id="pvxCsvEnc" aria-label="編碼">
          ${[["auto", "自動編碼"], ["utf-8", "UTF-8"], ["big5", "Big5"], ["gb18030", "GBK"], ["shift_jis", "Shift-JIS"]].map(([v, l]) => `<option value="${v}" ${csvEncoding === v ? "selected" : ""}>${l}</option>`).join("")}
        </select><button type="button" class="pvx-chip-btn" id="pvxCsvRaw">${icon("code")}原始文字</button>` : ""}
      </div>
      <div class="pvx-sheet-scroll">
        <table class="pvx-grid"><thead><tr><th class="corner"></th>${ths}</tr></thead><tbody>${bodyHTML}</tbody></table>
        ${totalRows > filteredIndices.length && !qLow ? `<div class="pvx-more-row"><span>顯示前 ${filteredIndices.length} 列（共 ${totalRows.toLocaleString()} 列）</span><button type="button" class="pvx-btn pvx-ton" id="pvxMoreRows">再載入 1,000 列</button></div>` : ""}
      </div>
      ${sheets.length > 1 ? `<div class="pvx-sheet-tabs">${sheets.map((sh, i) => `<button type="button" class="${i === activeSheet ? "on" : ""}" data-sh="${i}">${esc(sh.name)}</button>`).join("")}</div>` : ""}
    </div>`;

    stage.querySelector("#pvxSheetQ").oninput = (e) => { query = e.target.value; draw(); stage.querySelector("#pvxSheetQ")?.focus(); };
    stage.querySelector("#pvxCsvRaw")?.addEventListener("click", () => { viewMode = "raw"; draw(); });
    stage.querySelector("#pvxCsvEnc")?.addEventListener("change", async (e) => { csvEncoding = e.target.value; await loadCsv(); draw(); });
    stage.querySelector("#pvxMoreRows")?.addEventListener("click", () => { rowLimit += 1000; draw(); });
    stage.querySelectorAll("[data-sh]").forEach((b) => (b.onclick = () => { activeSheet = +b.dataset.sh; rowLimit = 400; draw(); }));
    stage.querySelector(".pvx-grid").onclick = (e) => {
      const td = e.target.closest("td[data-rc]");
      if (!td) return;
      stage.querySelectorAll("td.active").forEach((x) => x.classList.remove("active"));
      td.classList.add("active");
      const [r, c] = td.dataset.rc.split(",").map(Number);
      const cell = s.rows[r]?.[c];
      activeCell = colLetter(c) + (r + 1);
      activeFormula = cell?.f ? `${cell.f}  (${cell.v})` : (cell?.v || "");
      stage.querySelector("#pvxCellRef").textContent = activeCell;
      stage.querySelector("#pvxCellFx").textContent = activeFormula;
    };
  };

  controller.print = () => {
    const tbl = stage.querySelector(".pvx-grid")?.outerHTML || "";
    const w = window.open("", "_blank");
    if (!w) return;
    w.document.write(`<!doctype html><title>${esc(source.name)}</title><style>body{font:12px system-ui,sans-serif}table{border-collapse:collapse}th,td{border:1px solid #ccc;padding:4px 8px;text-align:left}</style>${tbl}`);
    w.document.close();
    setTimeout(() => w.print(), 200);
  };
  draw();
}

// ---- 6. Presentations (.pptx via @file-viewer/pptx, .odp via JSZip) ----

async function renderPPTX(stage, source, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在解析簡報投影片…");
  const [{ buf }, { PptxViewer }] = await Promise.all([fetchBuffer(source.rawUrl, signal), getPptx()]);
  if (signal.aborted) return;

  stage.innerHTML = `<div class="pvx-pptx-scroll"><div class="pvx-pptx-host" id="pvxPptx"></div></div>`;
  const host = stage.querySelector("#pvxPptx");
  let viewer = null;
  let zoom = 100;

  viewer = await PptxViewer.open(buf, host, {
    fitMode: "contain",
    zoomPercent: zoom,
    workerUrl: "/vendor/pptx/worker/pptx.worker.js",
    workerType: "classic",
    onSlideRendered() {
      const cnt = options.pagerEl?.querySelector("[data-scnt]");
      if (cnt && viewer) cnt.textContent = `共 ${viewer.slideCount} 張投影片`;
    },
  });
  onClean(() => { try { viewer?.destroy(); } catch {} });
  if (signal.aborted) return;
  options.onMeta?.({ pages: viewer.slideCount });

  const setZoom = async (z) => {
    zoom = Math.min(200, Math.max(40, z));
    await viewer.setZoom(zoom);
    const b = options.pagerEl?.querySelector("[data-zreset]");
    if (b) b.textContent = `${zoom}%`;
  };
  controller.zoomIn = () => setZoom(zoom + 15);
  controller.zoomOut = () => setZoom(zoom - 15);
  controller.zoomReset = () => setZoom(100);

  const pager = showPager(options, `
    <span class="pvx-dim pvx-sm" data-scnt>共 ${viewer.slideCount || "?"} 張投影片</span>
    <span class="vr"></span>
    <button type="button" class="pvx-chip-btn" data-present>${icon("slideshow")}全螢幕播放</button>
    <span class="vr"></span>
    <button type="button" class="ib" data-zout title="縮小">${icon("zoom_out")}</button>
    <button type="button" class="num zbtn" data-zreset title="重設大小">100%</button>
    <button type="button" class="ib" data-zin title="放大">${icon("zoom_in")}</button>
  `);
  if (pager) {
    pager.querySelector("[data-present]").onclick = () => viewer.enterPresentation(1);
    pager.querySelector("[data-zout]").onclick = controller.zoomOut;
    pager.querySelector("[data-zin]").onclick = controller.zoomIn;
    pager.querySelector("[data-zreset]").onclick = controller.zoomReset;
  }
}

async function renderODP(stage, source, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在解析 ODP 簡報…");
  const [{ buf }, JSZip, purify] = await Promise.all([fetchBuffer(source.rawUrl, signal), getJSZip(), getPurify()]);
  if (signal.aborted) return;

  const zip = await JSZip.loadAsync(buf);
  const xmlStr = await zip.file("content.xml")?.async("string");
  if (!xmlStr) throw new Error("無效的 ODP 檔案");
  const doc = new DOMParser().parseFromString(xmlStr, "application/xml");

  const imgUrls = new Map();
  onClean(() => imgUrls.forEach((u) => URL.revokeObjectURL(u)));
  for (const [p, entry] of Object.entries(zip.files)) {
    if (!entry.dir && p.startsWith("Pictures/")) imgUrls.set(p, URL.createObjectURL(await entry.async("blob")));
  }

  const pages = [...doc.getElementsByTagNameNS("*", "page")];
  options.onMeta?.({ pages: pages.length });
  const slidesHTML = pages.map((pg, idx) => {
    const frames = [...pg.getElementsByTagNameNS("*", "frame")];
    const items = frames.map((fr) => {
      const img = fr.getElementsByTagNameNS("*", "image")[0];
      if (img) {
        const u = imgUrls.get(img.getAttribute("xlink:href") || "");
        if (u) return `<div class="pvx-odp-img"><img src="${u}" alt=""></div>`;
      }
      const ps = [...fr.getElementsByTagNameNS("*", "p")].map((p) => `<p>${esc(p.textContent)}</p>`).join("");
      return ps ? `<div class="pvx-odp-box">${ps}</div>` : "";
    }).join("");
    return `<section class="pvx-odp-slide"><div class="pvx-odp-num">${idx + 1} / ${pages.length}</div>${items || '<p class="pvx-dim">（空白投影片）</p>'}</section>`;
  }).join("");

  stage.innerHTML = `<div class="pvx-doc-scroll"><div class="pvx-odp-list">${purify.sanitize(slidesHTML)}</div></div>`;
  showPager(options, `<span class="pvx-dim pvx-sm">ODP 簡報 · 共 ${pages.length} 頁</span>`);
}

// ---- 7. EPUB eBook Reader ----

async function renderEPUB(stage, source, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在載入電子書…");
  const [{ buf }, JSZip, purify] = await Promise.all([fetchBuffer(source.rawUrl, signal), getJSZip(), getPurify()]);
  if (signal.aborted) return;

  const zip = await JSZip.loadAsync(buf);
  const contXml = await zip.file("META-INF/container.xml")?.async("string");
  if (!contXml) throw new Error("無效的 EPUB 檔案");
  const contDoc = new DOMParser().parseFromString(contXml, "application/xml");
  const opfPath = contDoc.querySelector("rootfile")?.getAttribute("full-path");
  const opfStr = opfPath ? await zip.file(opfPath)?.async("string") : null;
  if (!opfStr) throw new Error("找不到 EPUB 目錄資訊");

  const opfDir = opfPath.includes("/") ? opfPath.slice(0, opfPath.lastIndexOf("/") + 1) : "";
  const opfDoc = new DOMParser().parseFromString(opfStr, "application/xml");
  const manifest = new Map();
  for (const it of opfDoc.querySelectorAll("manifest > item")) {
    manifest.set(it.getAttribute("id"), { href: it.getAttribute("href"), type: it.getAttribute("media-type") || "" });
  }
  const spine = [...opfDoc.querySelectorAll("spine > itemref")]
    .map((r) => manifest.get(r.getAttribute("idref"))?.href).filter(Boolean);
  if (!spine.length) throw new Error("這本電子書沒有可閱讀的章節");

  const blobUrls = new Map();
  onClean(() => blobUrls.forEach((u) => URL.revokeObjectURL(u)));
  const resolveAsset = async (baseDir, rel) => {
    const clean = new URL(rel, "https://epub.local/" + baseDir).pathname.slice(1);
    if (blobUrls.has(clean)) return blobUrls.get(clean);
    const f = zip.file(clean);
    if (!f) return "";
    const u = URL.createObjectURL(await f.async("blob"));
    blobUrls.set(clean, u);
    return u;
  };

  let cur = 0, fontSize = 17;
  options.onMeta?.({ pages: spine.length });

  stage.innerHTML = `<div class="pvx-epub-shell">
    <aside class="pvx-epub-toc" hidden><h4>章節目錄</h4><div class="pvx-epub-list"></div></aside>
    <div class="pvx-doc-scroll"><article class="pvx-paper pvx-prose pvx-epub-body"></article></div>
  </div>`;
  const tocEl = stage.querySelector(".pvx-epub-toc");
  const tocList = stage.querySelector(".pvx-epub-list");
  const bodyEl = stage.querySelector(".pvx-epub-body");
  tocList.innerHTML = spine.map((href, idx) => `<button type="button" data-ch="${idx}">第 ${idx + 1} 章 · ${esc(href.split("/").pop())}</button>`).join("");

  const showChapter = async (idx) => {
    cur = Math.max(0, Math.min(spine.length - 1, idx));
    const chapPath = opfDir + decodeURIComponent(spine[cur]);
    const chapDir = chapPath.includes("/") ? chapPath.slice(0, chapPath.lastIndexOf("/") + 1) : "";
    const htmlStr = await zip.file(chapPath)?.async("string") || "<p>（空白章節）</p>";
    const doc = new DOMParser().parseFromString(htmlStr, "text/html");
    for (const img of doc.querySelectorAll("img, image")) {
      const attr = img.hasAttribute("src") ? "src" : "xlink:href";
      const src = img.getAttribute(attr);
      if (src && !/^(https?:|data:)/.test(src)) {
        const u = await resolveAsset(chapDir, src);
        if (u) img.setAttribute(attr, u);
      }
    }
    bodyEl.innerHTML = purify.sanitize(doc.body?.innerHTML || "");
    bodyEl.style.fontSize = `${fontSize}px`;
    stage.querySelector(".pvx-doc-scroll").scrollTop = 0;
    tocList.querySelectorAll("button").forEach((b) => b.classList.toggle("on", +b.dataset.ch === cur));
    const lbl = options.pagerEl?.querySelector("[data-ch-lbl]");
    if (lbl) lbl.textContent = `${cur + 1} / ${spine.length}`;
  };

  tocList.querySelectorAll("[data-ch]").forEach((b) => (b.onclick = () => showChapter(+b.dataset.ch)));

  const pager = showPager(options, `
    <button type="button" class="ib" data-toc title="章節目錄">${icon("lists")}</button>
    <button type="button" class="ib" data-cprev title="上一章">${icon("chevron_left")}</button>
    <span class="num" data-ch-lbl>1 / ${spine.length}</span>
    <button type="button" class="ib" data-cnext title="下一章">${icon("chevron_right")}</button>
    <span class="vr"></span>
    <button type="button" class="ib" data-fdown title="縮小字體">${icon("remove")}</button>
    <span class="pvx-dim pvx-sm">字級</span>
    <button type="button" class="ib" data-fup title="放大字體">${icon("add")}</button>
  `);
  if (pager) {
    pager.querySelector("[data-toc]").onclick = (e) => { tocEl.hidden = !tocEl.hidden; e.currentTarget.classList.toggle("on", !tocEl.hidden); };
    pager.querySelector("[data-cprev]").onclick = () => showChapter(cur - 1);
    pager.querySelector("[data-cnext]").onclick = () => showChapter(cur + 1);
    pager.querySelector("[data-fdown]").onclick = () => { fontSize = Math.max(12, fontSize - 2); bodyEl.style.fontSize = `${fontSize}px`; };
    pager.querySelector("[data-fup]").onclick = () => { fontSize = Math.min(28, fontSize + 2); bodyEl.style.fontSize = `${fontSize}px`; };
  }
  await showChapter(0);
}

// ---- 8. Markdown, HTML, JSON, Jupyter Notebook, Code, Text ----

async function renderNotebook(stage, source, signal) {
  stage.innerHTML = loadingHTML("正在載入 Jupyter Notebook…");
  const [{ buf }, marked, purify, hljs] = await Promise.all([
    fetchBuffer(source.rawUrl, signal, 8 * 1024 * 1024), getMarked(), getPurify(), getHljs(),
  ]);
  if (signal.aborted) return;
  const nb = JSON.parse(decodeTextBytes(buf).text);
  const lang = nb.metadata?.kernelspec?.language || "python";

  const cellsHtml = (nb.cells || []).map((cell, i) => {
    const src = Array.isArray(cell.source) ? cell.source.join("") : String(cell.source || "");
    if (cell.cell_type === "markdown") {
      return `<div class="pvx-nb-md pvx-prose">${purify.sanitize(marked.parse(src))}</div>`;
    }
    const outs = (cell.outputs || []).map((o) => {
      if (o.data?.["image/png"]) return `<img class="pvx-nb-img" src="data:image/png;base64,${Array.isArray(o.data["image/png"]) ? o.data["image/png"].join("") : o.data["image/png"]}" alt="">`;
      if (o.data?.["image/jpeg"]) return `<img class="pvx-nb-img" src="data:image/jpeg;base64,${Array.isArray(o.data["image/jpeg"]) ? o.data["image/jpeg"].join("") : o.data["image/jpeg"]}" alt="">`;
      if (o.data?.["text/html"]) {
        const h = Array.isArray(o.data["text/html"]) ? o.data["text/html"].join("") : o.data["text/html"];
        return `<div class="pvx-nb-html">${purify.sanitize(h)}</div>`;
      }
      const txt = o.text || o.data?.["text/plain"] || (o.traceback ? o.traceback.join("\n") : "");
      const s = Array.isArray(txt) ? txt.join("") : String(txt || "");
      return s ? `<pre class="pvx-nb-out">${esc(s)}</pre>` : "";
    }).join("");
    return `<div class="pvx-nb-cell">
      <div class="pvx-nb-in"><span class="pvx-nb-prompt">In [${cell.execution_count ?? i + 1}]:</span><pre><code class="language-${esc(lang)}">${esc(src)}</code></pre></div>
      ${outs ? `<div class="pvx-nb-outs">${outs}</div>` : ""}
    </div>`;
  }).join("");

  stage.innerHTML = `<div class="pvx-doc-scroll"><div class="pvx-paper pvx-nb">${cellsHtml}</div></div>`;
  stage.querySelectorAll("pre code").forEach((el) => { try { hljs.highlightElement(el); } catch {} });
}

async function renderTextOrCode(stage, source, info, options, controller, onClean, signal) {
  stage.innerHTML = loadingHTML("正在載入文字內容…");
  let maxBytes = info.mode === "text" ? 512 * 1024 : 4 * 1024 * 1024;
  let enc = "auto";
  let mode = info.mode === "text" ? "code" : "preview"; // markdown/html/json start in preview mode
  let wrap = true;

  const loadAndDraw = async () => {
    const { buf, truncated, total } = await fetchBuffer(source.rawUrl, signal, maxBytes);
    if (signal.aborted) return;
    const dec = decodeTextBytes(buf, enc);
    const text = dec.text;

    const addHeaderExtras = () => {
      const tb = stage.querySelector(".pvx-code-bar");
      if (!tb) return;
      if (info.mode === "markdown" || info.mode === "html" || info.mode === "json") {
        const tBtn = document.createElement("button");
        tBtn.type = "button";
        tBtn.className = "pvx-chip-btn";
        tBtn.innerHTML = mode === "preview" ? `${icon("code")}原始碼` : `${icon("visibility")}預覽`;
        tBtn.onclick = () => { mode = mode === "preview" ? "code" : "preview"; drawView(); };
        tb.prepend(tBtn);
      }
      if (truncated) {
        const more = document.createElement("button");
        more.type = "button";
        more.className = "pvx-chip-btn";
        more.textContent = `載入更多（已顯示 ${fmtBytes(buf.byteLength)} / ${fmtBytes(total)}）`;
        more.onclick = () => { maxBytes = Math.min(total, 8 * 1024 * 1024); loadAndDraw(); };
        tb.append(more);
      }
      const encSel = document.createElement("select");
      encSel.className = "pvx-sel";
      encSel.setAttribute("aria-label", "文字編碼");
      encSel.innerHTML = [["auto", `編碼：${dec.encoding.toUpperCase()}`], ["utf-8", "UTF-8"], ["big5", "Big5"], ["gb18030", "GBK"], ["shift_jis", "Shift-JIS"], ["utf-16le", "UTF-16LE"]]
        .map(([v, l]) => `<option value="${v}" ${enc === v ? "selected" : ""}>${esc(l)}</option>`).join("");
      encSel.onchange = () => { enc = encSel.value; loadAndDraw(); };
      tb.append(encSel);
    };

    const drawView = async () => {
      if (mode === "preview" && info.mode === "markdown") {
        const [marked, purify, hljs] = await Promise.all([getMarked(), getPurify(), getHljs()]);
        if (signal.aborted) return;
        const html = purify.sanitize(marked.parse(text));
        stage.innerHTML = `<div class="pvx-code-shell"><div class="pvx-code-bar">
          <span class="pvx-dim pvx-sm">Markdown 預覽</span><span class="grow"></span>
          <button type="button" class="pvx-chip-btn" id="pvxCopy">${icon("content_copy")}複製</button>
        </div><div class="pvx-doc-scroll"><article class="pvx-paper pvx-prose">${html}</article></div></div>`;
        stage.querySelectorAll("pre code").forEach((el) => { try { hljs.highlightElement(el); } catch {} });
        stage.querySelector("#pvxCopy").onclick = () => navigator.clipboard?.writeText(text);
        addHeaderExtras();
        return;
      }

      if (mode === "preview" && info.mode === "html") {
        stage.innerHTML = `<div class="pvx-code-shell"><div class="pvx-code-bar">
          <span class="pvx-dim pvx-sm">HTML 沙盒預覽（已停用指令碼）</span><span class="grow"></span>
        </div><iframe class="pvx-html-frame" sandbox="" title="${esc(source.name)}"></iframe></div>`;
        stage.querySelector("iframe").srcdoc = text;
        addHeaderExtras();
        return;
      }

      if (mode === "preview" && info.mode === "json") {
        try {
          const obj = JSON.parse(text);
          stage.innerHTML = `<div class="pvx-code-shell"><div class="pvx-code-bar">
            <span class="pvx-dim pvx-sm">JSON 結構檢視</span><span class="grow"></span>
            <button type="button" class="pvx-chip-btn" id="pvxCopy">${icon("content_copy")}複製格式化 JSON</button>
          </div><div class="pvx-json-scroll" id="pvxJsonTree"></div></div>`;
          const tree = stage.querySelector("#pvxJsonTree");
          tree.append(buildJsonTree(obj, "root", 0));
          stage.querySelector("#pvxCopy").onclick = () => navigator.clipboard?.writeText(JSON.stringify(obj, null, 2));
          addHeaderExtras();
          return;
        } catch {
          mode = "code"; // malformed JSON -> fall through to syntax-highlighted code view
        }
      }

      await renderCodeString(stage, text, { lang: info.lang, name: source.name, truncated, wrap }, options, controller, (newWrap) => {
        wrap = newWrap;
      });
      addHeaderExtras();
    };

    await drawView();
  };

  await loadAndDraw();
}

function buildJsonTree(val, label, depth) {
  if (val === null || typeof val !== "object") {
    const row = document.createElement("div");
    row.className = "pvx-jleaf";
    const cls = val === null ? "null" : typeof val;
    row.innerHTML = `<span class="jk">${esc(label)}</span>: <span class="jv ${cls}">${esc(typeof val === "string" ? JSON.stringify(val) : String(val))}</span>`;
    return row;
  }
  const isArr = Array.isArray(val);
  const keys = Object.keys(val);
  const det = document.createElement("details");
  det.className = "pvx-jnode";
  if (depth < 2) det.open = true;
  const sum = document.createElement("summary");
  sum.innerHTML = `<span class="jk">${esc(label)}</span> <span class="pvx-dim">${isArr ? `[${keys.length}]` : `{${keys.length}}`}</span>`;
  det.append(sum);
  const children = document.createElement("div");
  children.className = "pvx-jkids";
  let populated = false;
  const populate = () => {
    if (populated) return;
    populated = true;
    const cap = Math.min(keys.length, 500);
    for (let i = 0; i < cap; i++) children.append(buildJsonTree(val[keys[i]], keys[i], depth + 1));
    if (keys.length > cap) {
      const more = document.createElement("div");
      more.className = "pvx-dim pvx-jleaf";
      more.textContent = `…另外還有 ${keys.length - cap} 項`;
      children.append(more);
    }
  };
  if (det.open) populate();
  det.addEventListener("toggle", () => { if (det.open) populate(); });
  det.append(children);
  return det;
}

async function renderCodeString(stage, text, { lang = "", name = "", wrap = true } = {}, options = {}, controller = {}, onWrapChange) {
  const hljs = await getHljs().catch(() => null);
  const lines = text.split(/\r?\n/);
  let highlightedLines = null;
  if (hljs && lines.length <= 8000 && text.length <= 512 * 1024) {
    try {
      const res = lang && hljs.getLanguage(lang)
        ? hljs.highlight(text, { language: lang, ignoreIllegals: true })
        : hljs.highlightAuto(text);
      highlightedLines = res.value.split(/\r?\n/);
    } catch {}
  }

  const renderLines = (filter = "") => {
    const fLow = filter.trim().toLowerCase();
    const out = [];
    const cap = Math.min(lines.length, 15000);
    for (let i = 0; i < cap; i++) {
      if (fLow && !lines[i].toLowerCase().includes(fLow)) continue;
      const body = highlightedLines ? (highlightedLines[i] ?? esc(lines[i])) : esc(lines[i]);
      out.push(`<div class="pvx-cline"><span class="pvx-ln num">${i + 1}</span><span class="pvx-lc">${body || " "}</span></div>`);
    }
    if (lines.length > cap) out.push(`<div class="pvx-dim pvx-pad">僅顯示前 ${cap.toLocaleString()} 行（共 ${lines.length.toLocaleString()} 行）</div>`);
    return out.join("");
  };

  stage.innerHTML = `<div class="pvx-code-shell">
    <div class="pvx-code-bar">
      <span class="pvx-dim pvx-sm">${lines.length.toLocaleString()} 行${lang ? ` · ${esc(lang)}` : ""}</span>
      <label class="pvx-search-in">${icon("search")}<input type="search" id="pvxCodeQ" placeholder="搜尋行內容…"></label>
      <span class="grow"></span>
      <button type="button" class="pvx-chip-btn ${wrap ? "on" : ""}" id="pvxWrap">${icon("lists")}自動換行</button>
      <button type="button" class="pvx-chip-btn" id="pvxCopy">${icon("content_copy")}複製</button>
    </div>
    <div class="pvx-code-scroll ${wrap ? "wrap" : ""}" id="pvxCodeScroll"><code class="hljs">${renderLines()}</code></div>
  </div>`;

  const sc = stage.querySelector("#pvxCodeScroll");
  const codeEl = sc.querySelector("code");
  stage.querySelector("#pvxCodeQ").oninput = (e) => { codeEl.innerHTML = renderLines(e.target.value); };
  stage.querySelector("#pvxWrap").onclick = (e) => {
    wrap = !wrap;
    sc.classList.toggle("wrap", wrap);
    e.currentTarget.classList.toggle("on", wrap);
    onWrapChange?.(wrap);
  };
  stage.querySelector("#pvxCopy").onclick = () => navigator.clipboard?.writeText(text);
  controller.handleKey = (ev) => {
    if ((ev.ctrlKey || ev.metaKey) && ev.key.toLowerCase() === "f") {
      ev.preventDefault();
      stage.querySelector("#pvxCodeQ")?.focus();
      return true;
    }
    return false;
  };
  controller.print = () => {
    const w = window.open("", "_blank");
    if (!w) return;
    w.document.write(`<!doctype html><title>${esc(name)}</title><pre style="font:12px/1.5 monospace;white-space:pre-wrap">${esc(text)}</pre>`);
    w.document.close();
    setTimeout(() => w.print(), 150);
  };
}

// ---- 9. Archives (.zip, .tar, .tar.gz, .tgz, .tar.bz2, .gz, .bz2) ----

async function renderArchive(stage, source, options, controller, onClean, signal) {
  if (!source.archiveUrl) throw new Error("無法在此環境讀取壓縮檔目錄。");
  stage.innerHTML = loadingHTML("正在讀取壓縮檔目錄…");
  const res = await fetch(source.archiveUrl, { signal });
  const data = await res.json().catch(() => null);
  if (!res.ok) throw new Error(data?.error || `無法讀取壓縮檔 (${res.status})`);
  if (signal.aborted) return;

  const entries = data.entries || [];
  let curDir = "", q = "";
  let subCtrl = null;
  onClean(() => subCtrl?.destroy());

  const paintList = () => {
    subCtrl?.destroy();
    subCtrl = null;
    if (options.pagerEl) { options.pagerEl.innerHTML = ""; options.pagerEl.hidden = true; }

    const tree = buildArchiveTree(entries, curDir);
    const qLow = q.trim().toLowerCase();
    const listFiles = qLow
      ? entries.filter((e) => !e.dir && e.path.toLowerCase().includes(qLow))
      : tree.files;
    const listDirs = qLow ? [] : tree.folders;

    const segs = curDir ? curDir.split("/") : [];
    const crumbs = `<button type="button" class="pvx-crumb" data-dir="">${icon("folder_zip")}${esc(source.name)}</button>`
      + segs.map((s, i) => `<span class="pvx-dim">/</span><button type="button" class="pvx-crumb" data-dir="${esc(segs.slice(0, i + 1).join("/"))}">${esc(s)}</button>`).join("");

    stage.innerHTML = `<div class="pvx-arch-shell">
      <div class="pvx-arch-top">
        <div class="pvx-crumbs">${crumbs}</div>
        <label class="pvx-search-in">${icon("search")}<input type="search" id="pvxArchQ" value="${esc(q)}" placeholder="搜尋壓縮檔內項目…"></label>
      </div>
      <div class="pvx-arch-list">
        ${data.truncated ? `<div class="pvx-banner">${icon("info")}壓縮檔項目過多，僅列出前 ${entries.length.toLocaleString()} 項。</div>` : ""}
        ${!listDirs.length && !listFiles.length ? `<p class="pvx-dim pvx-pad">這裡沒有項目。</p>` : ""}
        ${listDirs.map((d) => `<div class="pvx-arch-row dir" data-open-dir="${esc(d.path)}">
          ${icon("folder", "f")}
          <span class="n">${esc(d.name)}</span>
          <span class="pvx-dim num">${d.count} 項 · ${fmtBytes(d.size)}</span>
        </div>`).join("")}
        ${listFiles.map((f) => `<div class="pvx-arch-row file" data-idx="${f.idx}">
          ${icon("draft")}
          <span class="n">${esc(qLow ? f.path : f.name)}</span>
          <span class="pvx-dim num">${fmtBytes(f.size)}</span>
          ${source.allowDownload !== false ? `<a class="ib" href="${esc(withParams(source.archiveUrl, { idx: f.idx }))}" download="${esc(f.name)}" title="下載此檔案" onclick="event.stopPropagation()">${icon("download")}</a>` : ""}
        </div>`).join("")}
      </div>
    </div>`;

    stage.querySelectorAll("[data-dir]").forEach((b) => (b.onclick = () => { curDir = b.dataset.dir; q = ""; paintList(); }));
    stage.querySelector("#pvxArchQ").oninput = (e) => { q = e.target.value; paintList(); stage.querySelector("#pvxArchQ")?.focus(); };
    stage.querySelectorAll("[data-open-dir]").forEach((r) => (r.onclick = () => { curDir = r.dataset.openDir; paintList(); }));
    stage.querySelectorAll("[data-idx]").forEach((r) => (r.onclick = () => {
      const entry = entries.find((x) => x.idx === +r.dataset.idx);
      if (entry) openEntryPreview(entry);
    }));
  };

  const openEntryPreview = (entry) => {
    const inlineUrl = withParams(source.archiveUrl, { idx: entry.idx, inline: 1 });
    const dlUrl = withParams(source.archiveUrl, { idx: entry.idx });
    stage.innerHTML = `<div class="pvx-sub-shell">
      <div class="pvx-sub-bar">
        <button type="button" class="pvx-chip-btn" id="pvxBackArch">${icon("arrow_back")}返回 ${esc(source.name)}</button>
        <span class="n">${esc(entry.path)}</span>
        <span class="pvx-dim num">${fmtBytes(entry.size)}</span>
      </div>
      <div class="pvx-sub-stage" id="pvxSubStage"></div>
    </div>`;
    stage.querySelector("#pvxBackArch").onclick = paintList;
    const subStage = stage.querySelector("#pvxSubStage");
    subCtrl = renderPreview(subStage, {
      name: entry.name,
      size: entry.size,
      rawUrl: inlineUrl,
      downloadUrl: dlUrl,
      previewUrl: null,
      archiveUrl: null,
      allowDownload: source.allowDownload,
    }, {
      pagerEl: options.pagerEl,
      signal,
      onDownload: () => {
        if (source.allowDownload === false) return;
        const a = document.createElement("a");
        a.href = dlUrl; a.download = entry.name; a.click();
      },
    });
  };

  controller.handleKey = (ev) => {
    if (subCtrl) {
      if (subCtrl.handleKey?.(ev)) return true;
      if (ev.key === "Escape") { ev.stopPropagation(); paintList(); return true; }
    }
    return false;
  };
  paintList();
}

// ---- 10. Fonts, EML, VCF, ICS, 3D Models, Unknown Sniff ----

async function renderFont(stage, source, signal) {
  stage.innerHTML = loadingHTML("正在載入字型檔案…");
  const { buf } = await fetchBuffer(source.rawUrl, signal, 16 * 1024 * 1024);
  if (signal.aborted) return;
  const family = "NekoPreviewFont_" + Math.random().toString(36).slice(2, 8);
  const face = new FontFace(family, buf);
  await face.load();
  document.fonts.add(face);
  const sample = "繁體中文測試：永和九年，歲在癸丑，暮春之初，會於會稽山陰之蘭亭。\nThe quick brown fox jumps over the lazy dog. 0123456789";

  stage.innerHTML = `<div class="pvx-doc-scroll"><div class="pvx-paper pvx-font-card">
    <div class="pvx-font-head"><b>${esc(source.name)}</b><span class="pvx-dim">${esc(face.family)} · ${esc(face.weight)} · ${esc(face.style)}</span></div>
    <textarea class="pvx-font-input" rows="3" style="font-family:'${family}',sans-serif" aria-label="字型預覽輸入">${esc(sample)}</textarea>
    <div class="pvx-font-falls" style="font-family:'${family}',sans-serif">
      ${[14, 18, 24, 34, 48].map((sz) => `<div class="pvx-font-row"><span>${sz}px</span><div style="font-size:${sz}px">Neko Cloud 雲端檔案預覽 AaBbCc 123</div></div>`).join("")}
    </div>
  </div></div>`;
}

async function renderEML(stage, source, options, onClean, signal) {
  stage.innerHTML = loadingHTML("正在解析電子郵件…");
  const [{ buf }, purify] = await Promise.all([fetchBuffer(source.rawUrl, signal, 16 * 1024 * 1024), getPurify()]);
  if (signal.aborted) return;
  const eml = parseEML(buf);
  const attUrls = eml.attachments.map((a) => URL.createObjectURL(new Blob([a.bytes], { type: a.type || "application/octet-stream" })));
  onClean(() => attUrls.forEach((u) => URL.revokeObjectURL(u)));

  const bodyHtml = eml.html
    ? `<iframe class="pvx-eml-frame" sandbox="" title="郵件內容"></iframe>`
    : `<pre class="pvx-eml-txt">${esc(eml.text || "（此郵件沒有內文）")}</pre>`;

  stage.innerHTML = `<div class="pvx-doc-scroll"><article class="pvx-paper pvx-eml">
    <h2>${esc(eml.subject)}</h2>
    <dl class="pvx-kv">
      ${eml.from ? `<dt>寄件者</dt><dd>${esc(eml.from)}</dd>` : ""}
      ${eml.to ? `<dt>收件者</dt><dd>${esc(eml.to)}</dd>` : ""}
      ${eml.cc ? `<dt>副本</dt><dd>${esc(eml.cc)}</dd>` : ""}
      ${eml.date ? `<dt>日期</dt><dd>${esc(eml.date)}</dd>` : ""}
    </dl>
    ${eml.attachments.length ? `<div class="pvx-atts">${eml.attachments.map((a, i) => source.allowDownload === false
      ? `<span class="pvx-chip-btn">${icon("draft")}${esc(a.name)} (${fmtBytes(a.bytes.length)})</span>`
      : `<a class="pvx-chip-btn" href="${attUrls[i]}" download="${esc(a.name)}">${icon("download")}${esc(a.name)} (${fmtBytes(a.bytes.length)})</a>`).join("")}</div>` : ""}
    <div class="pvx-eml-body">${bodyHtml}</div>
  </article></div>`;
  if (eml.html) stage.querySelector("iframe").srcdoc = purify.sanitize(eml.html);
}

async function renderVCF(stage, source, signal) {
  const { buf } = await fetchBuffer(source.rawUrl, signal, 2 * 1024 * 1024);
  if (signal.aborted) return;
  const cards = parseVCF(decodeTextBytes(buf).text);
  if (!cards.length) throw new Error("找不到聯絡人資料");
  stage.innerHTML = `<div class="pvx-doc-scroll"><div class="pvx-cards">${cards.map((c) => `<article class="pvx-paper pvx-meta-card">
    <div class="pvx-mc-head">${icon("person", "f")}<div><b>${esc(c.name || "未命名聯絡人")}</b>${c.org || c.title ? `<small>${esc([c.org, c.title].filter(Boolean).join(" · "))}</small>` : ""}</div></div>
    <dl class="pvx-kv">
      ${c.phones.map((p) => `<dt>${esc(p.type || "電話")}</dt><dd>${esc(p.value)}</dd>`).join("")}
      ${c.emails.map((e) => `<dt>${esc(e.type || "Email")}</dt><dd>${esc(e.value)}</dd>`).join("")}
      ${c.addresses.map((a) => `<dt>${esc(a.type || "地址")}</dt><dd>${esc(a.value)}</dd>`).join("")}
      ${c.bday ? `<dt>生日</dt><dd>${esc(c.bday)}</dd>` : ""}
      ${c.note ? `<dt>備註</dt><dd>${esc(c.note)}</dd>` : ""}
    </dl>
  </article>`).join("")}</div></div>`;
}

async function renderICS(stage, source, signal) {
  const { buf } = await fetchBuffer(source.rawUrl, signal, 2 * 1024 * 1024);
  if (signal.aborted) return;
  const events = parseICS(decodeTextBytes(buf).text);
  if (!events.length) throw new Error("找不到行事曆活動");
  stage.innerHTML = `<div class="pvx-doc-scroll"><div class="pvx-cards">${events.map((ev) => `<article class="pvx-paper pvx-meta-card">
    <div class="pvx-mc-head">${icon("event", "f")}<div><b>${esc(ev.summary || "未命名活動")}</b>${ev.start ? `<small>${esc(ev.start)}${ev.end ? ` → ${esc(ev.end)}` : ""}</small>` : ""}</div></div>
    <dl class="pvx-kv">
      ${ev.location ? `<dt>地點</dt><dd>${esc(ev.location)}</dd>` : ""}
      ${ev.organizer ? `<dt>主辦人</dt><dd>${esc(ev.organizer)}</dd>` : ""}
      ${ev.description ? `<dt>說明</dt><dd>${esc(ev.description)}</dd>` : ""}
    </dl>
  </article>`).join("")}</div></div>`;
}

async function renderModel3D(stage, source, info, onClean, signal) {
  stage.innerHTML = loadingHTML("正在載入 3D 模型…");
  const { buf } = await fetchBuffer(source.rawUrl, signal, 32 * 1024 * 1024);
  if (signal.aborted) return;
  const verts = info.ext === ".stl" ? parseSTL(buf) : parseOBJ(decodeTextBytes(buf).text);
  const triCount = Math.floor(verts.length / 9);
  if (!triCount) throw new Error("無法解析 3D 模型的幾何面資料");

  // Normalize to unit cube centered at origin
  let minX = Infinity, minY = Infinity, minZ = Infinity, maxX = -Infinity, maxY = -Infinity, maxZ = -Infinity;
  for (let i = 0; i < verts.length; i += 3) {
    const x = verts[i], y = verts[i + 1], z = verts[i + 2];
    if (x < minX) minX = x; if (x > maxX) maxX = x;
    if (y < minY) minY = y; if (y > maxY) maxY = y;
    if (z < minZ) minZ = z; if (z > maxZ) maxZ = z;
  }
  const cx = (minX + maxX) / 2, cy = (minY + maxY) / 2, cz = (minZ + maxZ) / 2;
  const scale = 2 / Math.max(1e-5, maxX - minX, maxY - minY, maxZ - minZ);
  for (let i = 0; i < verts.length; i += 3) {
    verts[i] = (verts[i] - cx) * scale;
    verts[i + 1] = (verts[i + 1] - cy) * scale;
    verts[i + 2] = (verts[i + 2] - cz) * scale;
  }

  stage.innerHTML = `<div class="pvx-3d-wrap"><canvas id="pvx3d"></canvas><div class="pvx-3d-hint">拖曳旋轉 · 滾輪縮放 · ${triCount.toLocaleString()} 個三角面</div></div>`;
  const canvas = stage.querySelector("#pvx3d");
  const ctx = canvas.getContext("2d");
  let rotX = -0.45, rotY = 0.6, zoom = 1, drag = null;

  const draw = () => {
    const w = canvas.clientWidth || 720, h = canvas.clientHeight || 520;
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    if (canvas.width !== Math.floor(w * dpr) || canvas.height !== Math.floor(h * dpr)) {
      canvas.width = Math.floor(w * dpr); canvas.height = Math.floor(h * dpr);
    }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);

    const cxS = Math.cos(rotX), sxS = Math.sin(rotX), cyS = Math.cos(rotY), syS = Math.sin(rotY);
    const fov = Math.min(w, h) * 0.42 * zoom;
    const tris = [];
    for (let i = 0; i < verts.length; i += 9) {
      const p = [];
      for (let k = 0; k < 3; k++) {
        const vx = verts[i + k * 3], vy = verts[i + k * 3 + 1], vz = verts[i + k * 3 + 2];
        const x1 = vx * cyS + vz * syS, z1 = -vx * syS + vz * cyS;
        const y2 = vy * cxS - z1 * sxS, z2 = vy * sxS + z1 * cxS;
        const persp = 3.2 / (3.2 - z2);
        p.push([w / 2 + x1 * fov * persp, h / 2 - y2 * fov * persp, z2, x1, y2]);
      }
      const ax = p[1][3] - p[0][3], ay = p[1][4] - p[0][4], az = p[1][2] - p[0][2];
      const bx = p[2][3] - p[0][3], by = p[2][4] - p[0][4], bz = p[2][2] - p[0][2];
      const nx = ay * bz - az * by, ny = az * bx - ax * bz, nz = ax * by - ay * bx;
      if (nz < 0) continue; // backface cull
      const nLen = Math.hypot(nx, ny, nz) || 1;
      const light = Math.max(0.18, Math.min(1, (nx * 0.35 + ny * 0.5 + nz * 0.8) / nLen));
      tris.push({ p, z: (p[0][2] + p[1][2] + p[2][2]) / 3, light });
    }
    tris.sort((a, b) => a.z - b.z);
    for (const t of tris) {
      const v = Math.round(55 + t.light * 175);
      ctx.fillStyle = `rgb(${v},${Math.round(v * 0.98)},${Math.round(v * 0.92)})`;
      ctx.strokeStyle = `rgba(0,0,0,0.08)`;
      ctx.beginPath();
      ctx.moveTo(t.p[0][0], t.p[0][1]);
      ctx.lineTo(t.p[1][0], t.p[1][1]);
      ctx.lineTo(t.p[2][0], t.p[2][1]);
      ctx.closePath();
      ctx.fill();
      if (tris.length < 15000) ctx.stroke();
    }
  };

  canvas.addEventListener("mousedown", (e) => { drag = { x: e.clientX, y: e.clientY }; });
  const onMove = (e) => {
    if (!drag) return;
    rotY += (e.clientX - drag.x) * 0.01;
    rotX += (e.clientY - drag.y) * 0.01;
    drag = { x: e.clientX, y: e.clientY };
    draw();
  };
  const onUp = () => { drag = null; };
  window.addEventListener("mousemove", onMove);
  window.addEventListener("mouseup", onUp);
  const ro = new ResizeObserver(draw);
  ro.observe(canvas);
  onClean(() => { window.removeEventListener("mousemove", onMove); window.removeEventListener("mouseup", onUp); ro.disconnect(); });
  canvas.addEventListener("wheel", (e) => { e.preventDefault(); zoom = Math.min(4, Math.max(0.3, zoom + (e.deltaY < 0 ? 0.15 : -0.15))); draw(); }, { passive: false });
  draw();
}

async function renderSniffed(stage, source, info, options, controller, onClean, signal) {
  if (source.size > 2 * 1024 * 1024) {
    throw new Error("這種檔案格式無法在瀏覽器裡預覽。");
  }
  const { buf } = await fetchBuffer(source.rawUrl, signal, 4096);
  if (signal.aborted) return;
  if (!looksLikeBinary(new Uint8Array(buf))) {
    return await renderTextOrCode(stage, source, { ...info, mode: "text", lang: "" }, options, controller, onClean, signal);
  }
  throw new Error("這種二進位檔案無法在瀏覽器裡預覽。");
}
