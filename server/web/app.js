// Neko Cloud web: sign-in, the app shell (rail, sidebar, search) and the router.
// Vanilla ES modules, no build step; talks to the same-origin /api.
import { $, $$, esc, icon, api, apiURL, setToken, session, nav, toast, busy, dialog, sheet, fmtBytes, fmtTime } from "./core.js";
import { ApiPaths } from "./contract.js";
import { drive, showDrive, showShares, newFolder, newAlbum, pickUpload, menu, popover, closeMenu, folderHash, lastFolder, sharedWithMe, bayHTML, isHot, connectStorage, fileIcon, where, openEntry, kindOf, isMe, hereFolder, inScope, searchHash, libName } from "./drive.js";
import { showHome } from "./home.js";
import { photosNav, photosNavKey, showPhotos, pickPhotoUpload } from "./photos.js";
import { musicNav, musicNavKey, showMusic, pickMusicUpload } from "./music.js";
import { adminPages, adminNav } from "./admin.js";
import { openPairDialog, openMyDevicesDialog } from "./connect.js";
import { renderWelcome } from "./welcome.js";

const view = $("#view");

// ---- theme ----
const themes = { dark: ["light_mode", "切換為淺色"], light: ["dark_mode", "切換為深色"] };
function applyTheme(t) {
  if (t) document.documentElement.dataset.theme = t; else delete document.documentElement.dataset.theme;
  const now = t || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");
  $("#theme").innerHTML = icon(themes[now][0]);
  $("#theme").title = $("#theme").ariaLabel = themes[now][1];
}
$("#theme").onclick = () => {
  const next = (document.documentElement.dataset.theme || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light")) === "dark" ? "light" : "dark";
  try { localStorage.setItem("neko.theme", next); } catch {}
  applyTheme(next);
};
try { applyTheme(localStorage.getItem("neko.theme")); } catch { applyTheme(null); }

const nekoMark = `<svg class="neko-mark" viewBox="0 0 24 24" aria-hidden="true"><path fill-rule="evenodd" clip-rule="evenodd" fill="currentColor" d="M6.2 19.5C3.6 19.5 1.5 17.4 1.5 14.8C1.5 12.4 3.3 10.4 5.6 10.1C6.5 6.8 9.0 4.5 12.0 4.5C15.0 4.5 17.5 6.8 18.4 10.1C20.7 10.4 22.5 12.4 22.5 14.8C22.5 17.4 20.4 19.5 17.8 19.5ZM12.0 17.2C14.9 17.2 17.0 15.7 17.0 13.4C17.0 12.4 16.7 11.6 16.3 11.0L16.4 8.2C16.4 7.7 15.8 7.4 15.4 7.8L13.7 9.3C13.2 9.1 12.6 9.0 12.0 9.0C11.4 9.0 10.8 9.1 10.3 9.3L8.6 7.8C8.2 7.4 7.6 7.7 7.6 8.2L7.7 11.0C7.3 11.6 7.0 12.4 7.0 13.4C7.0 15.7 9.1 17.2 12.0 17.2Z"/><rect x="9.0" y="11.6" width="1.8" height="2.8" rx="0.9" fill="var(--neko-eye, var(--accent))"/><rect x="13.2" y="11.6" width="1.8" height="2.8" rx="0.9" fill="var(--neko-eye, var(--accent))"/></svg>`;

// ---- gate: first-run setup and sign-in ----
async function renderGate() {
  $("#app").hidden = true;
  const gate = $("#gate");
  gate.hidden = false;
  let needsSetup = false, version = "", requiresToken = false;
  try { ({ needsSetup, version, requiresToken = false } = await api("GET", ApiPaths.setupStatus)); } catch (e) {
    gate.innerHTML = `<div class="login"><div class="card2 glass"><span class="mark">${nekoMark}<span class="led bad"></span></span><h1>連不上伺服器</h1><p>${esc(e.message)}</p>
      <button class="btn pri" onclick="location.reload()">重試</button><div class="srv"><span class="led bad"></span>${esc(location.host)}</div></div></div>`;
    return;
  }
  const fld = (ic, input, extra = "") => `<label class="field">${icon(ic)}${input}${extra}</label>`;
  gate.innerHTML = `<div class="login"><div class="orb o1"></div><div class="orb o2"></div><div class="orb o3"></div>
    <form class="card2 glass" id="gateForm" novalidate>
    <span class="mark">${nekoMark}<span class="led ok"></span></span>
    ${needsSetup ? `<h1>建立管理員帳號</h1><p>這台伺服器還沒有任何帳號，第一個帳號會成為管理員。</p>` : `<h1>登入 Neko Cloud</h1><p>用 NAS 上的帳號登入</p>`}
    ${fld("person", `<input type="text" name="username" autocomplete="username" placeholder="帳號" aria-label="帳號" required autofocus>`)}
    ${fld("lock", `<input type="password" name="password" autocomplete="${needsSetup ? "new-password" : "current-password"}" placeholder="${needsSetup ? "密碼（8 到 72 個字元）" : "密碼"}" aria-label="密碼" required>`,
      `<button type="button" class="ib eye" id="eye" aria-label="顯示密碼" title="顯示密碼">${icon("visibility")}</button>`)}
    ${needsSetup && requiresToken ? fld("key", `<input type="text" name="setupToken" class="mono" autocomplete="off" placeholder="設定安全碼（見伺服器啟動日誌）" aria-label="設定安全碼" required>`) : ""}
    ${needsSetup ? "" : `<div class="opt"><span class="t">在這台電腦保持登入 30 天</span><button type="button" class="sw" role="switch" aria-checked="true" id="remember" aria-label="在這台電腦保持登入 30 天"></button></div>`}
    <p class="field-err" id="gateErr"></p>
    <button class="btn pri">${needsSetup ? "建立帳號並登入" : "登入"}</button>
    <div class="srv"><span class="led ok"></span>${esc(location.host)} · ${esc(version)}</div>
  </form></div>`;
  const form = $("#gateForm");
  $("#eye").onclick = (ev) => {
    const pw = form.elements.password, show = pw.type === "password";
    pw.type = show ? "text" : "password";
    ev.currentTarget.innerHTML = icon(show ? "visibility_off" : "visibility");
    ev.currentTarget.title = ev.currentTarget.ariaLabel = show ? "隱藏密碼" : "顯示密碼";
  };
  $("#remember")?.addEventListener("click", (ev) => ev.currentTarget.setAttribute("aria-checked", ev.currentTarget.getAttribute("aria-checked") !== "true"));
  form.onsubmit = (ev) => {
    ev.preventDefault();
    const remember = $("#remember")?.getAttribute("aria-checked") !== "false";
    const body = { ...Object.fromEntries(new FormData(form)), platform: "web", ...(needsSetup ? {} : { remember }) };
    $("#gateErr").textContent = "";
    busy(form.querySelector("button:not([type=button])"), async () => {
      try {
        const r = await api("POST", needsSetup ? ApiPaths.setup : ApiPaths.login, body);
        setToken(r.token, remember);
        if (needsSetup && location.hash !== "#/welcome") location.hash = "#/welcome"; // hashchange routes there
        else route(); // keep the hash, so a deep link survives signing in
      } catch (e) { $("#gateErr").textContent = e.message; }
    });
  };
}

// ---- sidebar ----
// Every library as one stacked bar (widths by capacity); a library over 80 % full gets a warn line.
const tb = (n) => (n >= 1e12 ? (n / 1e12).toFixed(2).replace(/\.?0+$/, "") + " TB" : fmtBytes(n));
function storageFooter() {
  const libs = drive.libs.filter((l) => l.total);
  if (!libs.length) return "";
  const total = libs.reduce((n, l) => n + l.total, 0), free = libs.reduce((n, l) => n + l.free, 0);
  const hot = libs.filter(isHot);
  return `<button class="store" id="store" aria-haspopup="dialog" title="查看儲存空間">
    <span class="top"><span class="led ${hot.length ? "warn" : "ok"}"></span><b>儲存空間</b><span class="num">剩 ${tb(free)}</span></span>
    <span class="stackbar" role="img" aria-label="已使用 ${Math.round((1 - free / total) * 100)}%">${libs.map((l) => `<span style="flex:${l.total / total}" title="${esc(l.name)}"><i class="${isHot(l) ? "hot" : ""}" style="width:${Math.round((1 - l.free / l.total) * 100)}%"></i></span>`).join("")}</span>
    ${hot.map((l) => `<span class="warnline">${icon("warning", "f")}${esc(l.name)}剩 ${tb(l.free)}</span>`).join("")}</button>`;
}

// The storage popover: every library as a bay, a warning for the full ones, and where to add or manage.
function storagePop(btn) {
  const libs = drive.libs, sized = libs.filter((l) => l.total);
  const total = sized.reduce((n, l) => n + l.total, 0), free = sized.reduce((n, l) => n + l.free, 0);
  const hot = sized.filter(isHot);
  btn.classList.add("on");
  popover(btn, `<div class="sp-h"><b>儲存空間</b><span class="dim num">共 ${tb(total)} · 剩 ${tb(free)}</span></div>
    ${libs.map((l) => bayHTML(l, l.id === lastFolder())).join("")}
    ${hot.map((l) => `<div class="note warn">${icon("warning", "f")}<div class="t">${esc(l.name)}只剩 ${tb(l.free)}，備份可能會停下來。</div></div>`).join("")}
    <div class="foot"><button class="btn txt" id="spAdd">${icon("add_circle")}連接儲存空間</button><span class="grow"></span>${session.me?.isAdmin ? `<button class="btn ton" id="spAdmin">管理</button>` : ""}</div>`, (m) => {
    $$("[data-lib]", m).forEach((b) => (b.onclick = () => { closeMenu(); location.hash = folderHash(b.dataset.lib); }));
    $("#spAdd", m).onclick = () => { closeMenu(); connectStorage(); };
    $("#spAdmin", m)?.addEventListener("click", () => { closeMenu(); location.hash = "#/admin/storage"; });
    new MutationObserver((_, o) => { if (!m.isConnected) { btn.classList.remove("on"); o.disconnect(); } }).observe(document.body, { childList: true });
  }, { left: true, up: true, cls: "storepop" });
}

// Spaces on the rail. A new one adds an entry here, a rail item in index.html and a branch in route().
const SPACES = { files: "檔案", photos: "相片", music: "音樂", admin: "管理" };
const plusBtn = (id, label) => `<button class="new" id="${id}" ${id === "newBtn" ? 'aria-haspopup="menu"' : ""}><span class="plus">${icon("add")}</span><span>${label}</span></button>`;
const newMenu = (at) => menu(at, [
  { icon: "create_new_folder", label: "新資料夾", hint: "Alt+C F", run: newFolder },
  { sep: 1 },
  { icon: "upload_file", label: "上傳檔案", hint: "Alt+C U", run: () => pickUpload(false) },
  { icon: "drive_folder_upload", label: "上傳資料夾", hint: "Alt+C I", run: () => pickUpload(true) },
  { sep: 1 },
  { icon: "add_photo_alternate", label: "新相簿", run: newAlbum },
  { icon: "add_circle", label: "連接儲存空間", run: connectStorage },
], { left: true });

function renderAside(space, current) {
  const a = (href, k, ic, label) => `<a href="${href}" class="${k === current ? "on" : ""}" ${k === current ? 'aria-current="page"' : ""}>${icon(ic, k === current ? "f" : "")}<span>${esc(label)}</span></a>`;
  $("#spaceTitle").textContent = SPACES[space] ?? "檔案";
  $("#q").placeholder = $("#q").ariaLabel = space === "photos" ? "搜尋相片、地點、人物" : space === "music" ? "搜尋歌曲、專輯、演出者" : "搜尋檔名、類型或擁有者";
  const sharedN = drive.shared?.length;
  $("#aside").innerHTML = space === "admin"
    ? `<nav aria-label="管理">${adminNav.map(([p, ic, label]) => a("#/admin" + (p ? "/" + p : ""), "admin:" + p, ic, label)).join("")}</nav>`
    : space === "music"
    ? `${plusBtn("musicUpBtn", "上傳")}
      <nav aria-label="音樂">${musicNav.map(([p, ic, label]) => a("#/music" + (p ? "/" + p : ""), "music:" + p, ic, label)).join("")}</nav>
      ${storageFooter()}`
    : space === "photos"
      ? `${plusBtn("photoUpBtn", "上傳")}
        <nav aria-label="相片">${photosNav.map((item) => item ? a("#/photos" + (item[0] ? "/" + item[0] : ""), "photos:" + item[0], item[1], item[2]) : `<div class="nav-gap"></div>`).join("")}</nav>
        ${storageFooter()}`
      : `${plusBtn("newBtn", "新增")}
        <nav aria-label="檔案">${a("#/", "home", "home", "首頁")}${a("#/files", "files", "folder_open", "所有檔案")}
          ${a("#/shared", "shared", "group", "共用").replace("</span></a>", `</span><span class="n" id="sharedN">${sharedN || ""}</span></a>`)}
          ${a("#/recent", "recent", "schedule", "最近")}${a("#/starred", "starred", "push_pin", "常用")}${a("#/trash", "trash", "delete", "垃圾桶")}</nav>
        ${storageFooter()}`;
  $$(".rail .ri").forEach((r) => r.classList.toggle("on", r.dataset.space === space));
  $("#photoUpBtn")?.addEventListener("click", pickPhotoUpload);
  $("#musicUpBtn")?.addEventListener("click", pickMusicUpload);
  $("#newBtn")?.addEventListener("click", (e) => newMenu(e.currentTarget));
  $("#store")?.addEventListener("click", (e) => storagePop(e.currentTarget));
  // The 共用 badge counts what others shared with me; fetched once, refreshed when 共用 opens.
  if (space === "files" && drive.shared == null) sharedWithMe().then((l) => { const n = $("#sharedN"); if (n) n.textContent = l.length || ""; }).catch(() => {});
}

// ---- header ----
const inFiles = () => !/^#\/(photos|music|admin)/.test(location.hash);
const sq = { q: "", kind: "", hl: -1, rows: [], total: 0, timer: 0, seq: 0, scope: "all" }; // scope: "all" | "lib" | "folder", offered inside a folder
// Where the search looks: { lib, path } (path "" for the whole library), or null for every library.
const scoped = () => { const h = hereFolder(); return !h || sq.scope === "all" ? null : { lib: h.lib, path: sq.scope === "folder" ? h.path : "" }; };
const scopeChips = () => {
  const h = hereFolder();
  if (!h) return "";
  const opts = [["all", "所有儲存空間"], ["lib", `整個「${libName(h.lib)}」`], ...(h.path !== "." ? [["folder", "此資料夾"]] : [])];
  if (!opts.some(([k]) => k === sq.scope)) sq.scope = "all";
  return `<div class="chips scope" role="group" aria-label="搜尋範圍">${opts.map(([k, l]) => `<button type="button" class="chip ${sq.scope === k ? "on" : ""}" data-scope="${k}" aria-pressed="${sq.scope === k}">${l}</button>`).join("")}</div>`;
};
const SCHIPS = [["pdf", "picture_as_pdf", "PDF"], ["image", "image", "圖片"], ["video", "movie", "影片"], ["folder", "folder", "資料夾"], ["shared", "group", "與我共用"], ["week", "event", "最近 7 天"]];
const sfilter = (e) => !sq.kind || (sq.kind === "shared" ? !isMe(e.owner) : sq.kind === "week" ? Date.now() - new Date(e.mtime) < 7 * 864e5 : kindOf(e)[0] === sq.kind);
const mark = (s, q) => { const i = s.toLowerCase().indexOf(q.toLowerCase()); return i < 0 || !q ? esc(s) : esc(s.slice(0, i)) + `<mark>${esc(s.slice(i, i + q.length))}</mark>` + esc(s.slice(i + q.length)); };

function closeSearch() { $("#sdrop")?.remove(); $("#find").classList.remove("open"); sq.hl = -1; }
// The search dropdown (files space only): type chips, names that match, photos whose content matches.
function paintSearch(files, photos) {
  const q = sq.q;
  let d = $("#sdrop");
  if (!d) {
    d = document.createElement("div");
    d.id = "sdrop";
    d.className = "sdrop glass";
    d.setAttribute("role", "listbox");
    $("#find").append(d);
  }
  $("#find").classList.add("open");
  if (files) sq.files = files;
  if (photos !== undefined) sq.photos = photos;
  const list = (sq.files ?? []).filter(sfilter).slice(0, 6), ph = sq.photos;
  sq.rows = [...list.map((e) => ({ e })), ...(ph?.assets?.length && !sq.kind ? [{ photos: true }] : [])];
  sq.hl = Math.min(sq.hl, sq.rows.length - 1);
  d.innerHTML = `${scopeChips()}<div class="chips">${SCHIPS.map(([k, ic, l]) => `<button type="button" class="chip ${sq.kind === k ? "on" : ""}" data-k="${k}">${icon(ic, k === "pdf" ? "f k-pdf c" : "")}${l}</button>`).join("")}</div>
    ${!q ? `<p class="dim pad">輸入檔名、類型或擁有者，按 Enter 搜尋。</p>` : sq.files == null ? `<p class="dim pad">搜尋中…</p>` : ""}
    ${list.length ? `<div class="lbl">檔案和資料夾</div>${list.map((e, i) => `<div class="sres ${sq.hl === i ? "hl" : ""}" data-r="${i}" role="option" aria-selected="${sq.hl === i}">${fileIcon(e)}<div class="t">${mark(e.name, q)}<small>${esc(where(e))}${e.dir ? ` · ${e.items ?? 0} 個項目` : ` · ${fmtTime(e.mtime)}`}${e.owner && !isMe(e.owner) ? ` · ${esc(e.owner)}` : ""}</small></div>${sq.hl === i ? `<span class="key">Enter</span>` : ""}</div>`).join("")}` : q && sq.files ? `<p class="dim pad">找不到名稱含「${esc(q)}」的檔案${sq.kind ? "（已套用篩選）" : ""}。</p>` : ""}
    ${sq.rows.at(-1)?.photos ? `<div class="lbl">相片內容</div><div class="sres ${sq.hl === sq.rows.length - 1 ? "hl" : ""}" data-r="${sq.rows.length - 1}" role="option"><img class="ph" alt="" src="${esc(apiURL(ApiPaths.photoThumb(ph.assets[0].id)))}"><div class="t">相片裡的「${esc(q)}」<small>相片庫 · ${fmtTime(ph.assets[0].takenAt)} · ${ph.assets.length} 張</small></div></div>` : ""}
    <div class="sfoot"><span>↑↓ 選擇 · Enter 開啟 · Tab 篩選</span>${q && sq.total ? `<button type="button" class="link" id="sAll">按 Enter 看全部 ${sq.total}${sq.more ? "+" : ""} 筆結果</button>` : ""}</div>`;
  $$("[data-k]", d).forEach((b) => (b.onmousedown = (ev) => { ev.preventDefault(); sq.kind = sq.kind === b.dataset.k ? "" : b.dataset.k; sq.hl = -1; paintSearch(); }));
  $$("[data-scope]", d).forEach((b) => (b.onmousedown = (ev) => { ev.preventDefault(); sq.scope = b.dataset.scope; sq.hl = -1; runSearch(); }));
  $$("[data-r]", d).forEach((r) => (r.onmousedown = (ev) => { ev.preventDefault(); openResult(+r.dataset.r); }));
  $("#sAll", d)?.addEventListener("mousedown", (ev) => { ev.preventDefault(); searchAll(); });
}
function openResult(i) {
  const r = sq.rows[i];
  closeSearch();
  $("#q").blur();
  if (r.photos) location.hash = "#/photos/search/" + encodeURIComponent(sq.q);
  else openEntry(r.e);
}
function searchAll() {
  closeSearch();
  $("#q").blur();
  const s = scoped();
  if (sq.q) location.hash = searchHash(sq.q, s?.lib, s?.path);
}
function runSearch() {
  const q = $("#q").value.trim(), seq = ++sq.seq;
  sq.q = q;
  sq.files = q ? null : [];
  sq.photos = null;
  paintSearch();
  if (!q) return;
  const s = scoped();
  api("GET", ApiPaths.fileSearch, null, s ? { q, lib: s.lib } : { q }).then((r) => {
    if (seq !== sq.seq || !$("#sdrop")) return;
    const hits = s ? r.entries.filter((e) => inScope(e, s.path)) : r.entries;
    sq.total = hits.length; sq.more = r.truncated; paintSearch(hits);
  }).catch(() => seq === sq.seq && $("#sdrop") && paintSearch([]));
  if (!s) api("GET", ApiPaths.photosSearch, null, { q }).then((r) => seq === sq.seq && $("#sdrop") && paintSearch(undefined, r)).catch(() => {});
}
$("#q").addEventListener("input", () => { if (!inFiles()) return; clearTimeout(sq.timer); sq.timer = setTimeout(runSearch, 180); });
$("#q").addEventListener("focus", () => inFiles() && runSearch());
$("#q").addEventListener("blur", () => setTimeout(closeSearch, 120));
$("#q").addEventListener("keydown", (e) => {
  if (!$("#sdrop")) return;
  if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); sq.hl = Math.max(-1, Math.min(sq.rows.length - 1, sq.hl + (e.key === "ArrowDown" ? 1 : -1))); paintSearch(); }
  else if (e.key === "Tab" && !e.shiftKey) { e.preventDefault(); const i = SCHIPS.findIndex(([k]) => k === sq.kind); sq.kind = i === SCHIPS.length - 1 ? "" : SCHIPS[i + 1][0]; sq.hl = -1; paintSearch(); }
  else if (e.key === "Escape") { closeSearch(); $("#q").blur(); }
  else if (e.key === "Enter" && sq.hl >= 0) { e.preventDefault(); openResult(sq.hl); }
});
$("#find").onsubmit = (e) => {
  e.preventDefault();
  const q = $("#q").value.trim();
  if (!q) return;
  if (inFiles()) return searchAll();
  location.hash = (location.hash.startsWith("#/photos") ? "#/photos/search/" : "#/music/search/") + encodeURIComponent(q);
};
$("#tune").onclick = () => $("#q").focus(); // focusing opens the dropdown with its type chips
addEventListener("keydown", (e) => {
  if (e.target.closest("input,textarea,select") || $("#dlg").open || $("#pv")) return;
  if (e.key === "/") { e.preventDefault(); $("#q").focus(); $("#q").select(); }
  else if (e.key === "?") { e.preventDefault(); showHelp(); }
});

// 說明: the keyboard shortcuts.
function showHelp() {
  const K = [["搜尋", "/"], ["新資料夾", "Alt+C F"], ["上傳檔案", "Alt+C U"], ["上傳資料夾", "Alt+C I"], ["預覽", "Space"], ["在新分頁開啟", "Enter"],
    ["分享連結", "Ctrl+Alt+A"], ["移到…", "Z"], ["重新命名", "F2"], ["加到常用", "S"], ["詳細資料", "Alt+V D"], ["移到垃圾桶", "Del"],
    ["全選", "Ctrl+A"], ["上一個 / 下一個", "↑ ↓"], ["取消選取", "Esc"], ["顯示這個說明", "?"]];
  sheet(`<h2>${icon("keyboard")}鍵盤快速鍵</h2><p class="lead">在「檔案」裡選取項目後就能使用。</p>
    <div class="keys">${K.map(([l, k]) => `<div class="kr"><span>${l}</span>${k.split(" ").map((x) => `<span class="key">${x}</span>`).join("")}</div>`).join("")}</div>
    <div class="foot"><span class="grow"></span><button type="button" class="btn pri" data-close>知道了</button></div>`, (form) => form.classList.add("wide"));
}
$("#help").onclick = showHelp;
$("#settings").onclick = (e) => menu(e.currentTarget, [
  { icon: "qr_code_2", label: "掃碼配對手機", run: () => openPairDialog() },
  { icon: "devices", label: "已登入裝置", run: openMyDevicesDialog },
  { icon: "key", label: "變更密碼", run: changePassword },
  ...(session.me?.isAdmin ? [{ sep: 1 }, { icon: "dns", label: "管理後台", run: () => (location.hash = "#/admin") }] : []),
]);
// Indexed / files on disk; the total is "—" until the NAS has counted them.
const indexCount = (indexed, total) => `${indexed.toLocaleString()} / ${total == null ? "—" : total.toLocaleString()}`;
$("#me").onclick = async (e) => {
  const at = e.currentTarget;
  const [photos, music] = await Promise.all([api("GET", ApiPaths.photosStatus).catch(() => null), api("GET", ApiPaths.music).catch(() => null)]);
  const info = (ic, label, st, indexed, total) => st && { icon: ic, label: st.scanning ? `${label}（掃描中）` : label, hint: indexCount(indexed, total), disabled: true, run: () => {} };
  menu(at, [
    { icon: "account_circle", label: session.me?.username ?? "", disabled: true, run: () => {} },
    { sep: 1 },
    info("photo_library", "相片索引", photos, photos?.indexed, photos?.total),
    info("library_music", "音樂索引", music, music?.tracks, music?.files),
    { sep: 1 },
    { icon: "logout", label: "登出", run: logout },
  ].filter(Boolean));
};

async function changePassword() {
  const r = await dialog({ title: "變更密碼", text: "其他裝置上的登入會被登出。", ok: "變更密碼", fields: [
    { label: "目前的密碼", name: "current", type: "password" }, { label: "新密碼（8 到 72 個字元）", name: "password", type: "password", min: 8 }] });
  if (r) busy(null, async () => { await api("POST", ApiPaths.changePassword, r); toast("密碼已變更"); });
}

async function logout() {
  try { await api("POST", ApiPaths.logout); } catch {}
  setToken(null);
  route();
}

// ---- routing ----
// #/ (首頁), #/files[/<lib>/<path…>], #/recent, #/starred, #/search/<q>, #/trash, #/shared[/links], #/admin[/<page>]
async function route() {
  const gen = ++nav.gen;
  $("#menu")?.remove();
  if (!session.token) return renderGate();
  try {
    if (!session.me) session.me = await api("GET", ApiPaths.me); // also hands the browser its read cookie
    drive.libs = await api("GET", ApiPaths.libraries);
  } catch (e) {
    if (session.token) { $("#gate").hidden = false; $("#gate").innerHTML = `<div class="login"><div class="card2 glass"><h1>無法載入</h1><p class="field-err">${esc(e.message)}</p><button class="btn pri" onclick="location.reload()">重試</button></div></div>`; }
    return;
  }
  if (gen !== nav.gen) return;
  if (location.hash === "#/welcome" && session.me.isAdmin) return renderWelcome();
  $("#gate").hidden = true;
  $("#app").hidden = false;
  $("#adminRail").hidden = $("#sysLed").hidden = !session.me.isAdmin;
  $("#me").textContent = session.me.username.slice(0, 1).toUpperCase();
  $("#me").title = session.me.username;

  const parts = location.hash.replace(/^#\/?/, "").split("/").filter(Boolean).map(decodeURIComponent);
  const [head = "", ...rest] = parts;
  try {
    if (head === "admin") {
      if (!session.me.isAdmin || !adminPages[rest[0] ?? ""]) return void (location.hash = "#/");
      renderAside("admin", "admin:" + (rest[0] ?? ""));
      await adminPages[rest[0] ?? ""](view);
    } else if (head === "photos") {
      const sub = rest[0] ?? "";
      renderAside("photos", "photos:" + photosNavKey(sub));
      $("#q").value = sub === "search" ? rest.slice(1).join("/") : "";
      await showPhotos(view, rest);
    } else if (head === "music") {
      renderAside("music", "music:" + musicNavKey(rest[0]));
      $("#q").value = rest[0] === "search" ? rest.slice(1).join("/") : "";
      await showMusic(view, rest);
    } else if (head === "shared") {
      if (rest[0] !== "links") await sharedWithMe(true).catch(() => {});
      renderAside("files", "shared");
      await showShares(view, rest[0] === "links" ? "links" : "");
    } else if (["recent", "starred", "search", "trash"].includes(head)) {
      renderAside("files", head);
      $("#q").value = head === "search" ? rest[0] ?? "" : "";
      await showDrive(view, parts);
    } else if (head === "files") {
      // A library I'm a member of, or one I reach through an item someone shared with me.
      // No id is never known: an item shared with me may carry no lib, and undefined === undefined.
      const known = (id) => !!id && (drive.libs.some((l) => l.id === id) || drive.shared?.some((s) => s.lib === id));
      if (rest[0] && !known(rest[0])) await sharedWithMe(true).catch(() => {});
      const lib = known(rest[0]) ? rest[0] : known(lastFolder()) ? lastFolder() : drive.libs[0]?.id;
      renderAside("files", "files");
      $("#q").value = "";
      if (!lib) return void (view.innerHTML = `<div class="empty full">${icon("folder_off")}<h3>還沒有可以使用的儲存空間</h3>
        <p>${session.me.isAdmin ? "選擇 NAS 上要放進 Neko Cloud 的資料夾。" : "請擁有者或管理員在「共用」把你加進他的儲存空間。"}</p>
        ${session.me.isAdmin ? `<a class="btn pri" href="#/welcome">選擇資料夾</a>` : ""}</div>`);
      await showDrive(view, ["files", lib, ...(lib === rest[0] ? rest.slice(1) : [])]);
    } else {
      renderAside("files", "home");
      $("#q").value = "";
      await showHome(view);
    }
  } catch (e) {
    if (gen === nav.gen) view.innerHTML = `<div class="empty full">${icon("error")}<h3>無法載入</h3><p>${esc(e.message)}</p></div>`;
  }
}

addEventListener("hashchange", route);
addEventListener("neko:signedout", route);
addEventListener("neko:libraries", () => api("GET", ApiPaths.libraries).then((l) => { drive.libs = l; }).catch(() => {}));
api("GET", ApiPaths.health).then((h) => ($("#ver").textContent = "v" + h.version)).catch(() => {});
route();
