// 檔案: browse, select, upload, preview, share, move, star and trash across every library.
import { $, $$, esc, icon, api, apiURL, toast, busy, dialog, sheet, fmtBytes, fmtTime, nav, session } from "./core.js";
import { ApiPaths, NekoRules } from "./contract.js";

export const drive = { libs: [] }; // GET /libraries, refreshed by app.js
const libName = (id) => drive.libs.find((l) => l.id === id)?.name ?? "";
// The server enforces access; the UI only hides what a viewer can't do anyway.
const canEdit = (lib) => drive.libs.find((l) => l.id === lib)?.role !== "view";
const viewOnly = () => toast("你只能檢視這個儲存空間，不能修改", true);

// ---- names, kinds and URLs ----

const extOf = (n) => { const i = n.lastIndexOf("."); return i > 0 ? n.slice(i).toLowerCase() : ""; };
const dirOf = (p) => { const i = p.lastIndexOf("/"); return i > 0 ? p.slice(0, i) : "."; };
const join = (dir, name) => (dir === "." || !dir ? name : dir + "/" + name);
const key = (e) => e.lib + "\n" + e.path;

// [kind, icon, label, extensions]
const KINDS = [
  ["image", "image", "圖片", [...NekoRules.imageExtensions, ".bmp", ".svg", ".ico"]],
  ["video", "movie", "影片", [...NekoRules.videoExtensions, ".ogv"]],
  ["audio", "music_note", "音訊", [".mp3", ".m4a", ".aac", ".flac", ".wav", ".ogg", ".opus", ".wma"]],
  ["pdf", "picture_as_pdf", "PDF", [".pdf"]],
  ["doc", "description", "文件", [".doc", ".docx", ".odt", ".rtf", ".pages"]],
  ["sheet", "table_chart", "試算表", [".xls", ".xlsx", ".ods", ".csv", ".numbers"]],
  ["slide", "slideshow", "簡報", [".ppt", ".pptx", ".odp", ".key"]],
  ["text", "article", "文字", [".txt", ".md", ".log", ".json", ".xml", ".yaml", ".yml", ".ini", ".conf", ".js", ".ts", ".go", ".py", ".rs", ".kt", ".swift", ".java", ".c", ".h", ".cpp", ".css", ".html", ".sh", ".sql", ".toml"]],
  ["archive", "folder_zip", "壓縮檔", [".zip", ".rar", ".7z", ".tar", ".gz", ".tgz", ".xz"]],
];
const FOLDER = ["folder", "folder", "資料夾"], OTHER = ["file", "draft", "檔案"];
const kindOf = (e) => (e.dir ? FOLDER : KINDS.find((k) => k[3].includes(extOf(e.name))) ?? OTHER);

// What the browser itself can show; everything else falls back to the photo thumbnail, if any.
const SHOWS = {
  image: [".jpg", ".jpeg", ".png", ".gif", ".webp", ".avif", ".bmp", ".svg", ".ico"],
  video: [".mp4", ".webm", ".m4v", ".mov", ".ogv"],
  text: [...KINDS.find((k) => k[0] === "text")[3], ".csv"],
};

const fileURL = (e, inline) => apiURL(ApiPaths.fileDownload, { lib: e.lib, path: e.path, inline: inline ? 1 : undefined });
const thumbURL = (e) => (e.asset ? apiURL(ApiPaths.photoThumb(e.asset)) : SHOWS.image.includes(extOf(e.name)) && e.size < 8e6 ? fileURL(e, true) : null);
const fileIcon = (e) => { const [k, ic] = kindOf(e); return `<span class="ft k-${k}">${icon(ic, "f")}</span>`; };
const where = (e) => [libName(e.lib), ...(dirOf(e.path) === "." ? [] : dirOf(e.path).split("/"))].join(" / ");
export const folderHash = (lib, p = ".") => "#/files/" + [lib, ...(p === "." ? [] : p.split("/"))].map(encodeURIComponent).join("/");

function saveAs(url) {
  const a = document.createElement("a");
  a.href = url;
  a.download = "";
  document.body.append(a);
  a.click();
  a.remove();
}

async function copyText(text, input) {
  try { await navigator.clipboard.writeText(text); } catch { input?.select(); document.execCommand("copy"); } // http:// on a LAN has no clipboard API
  toast("已複製連結");
}

// ---- state ----

const pref = (k, d) => { try { return localStorage.getItem("neko." + k) ?? d; } catch { return d; } };
const setPref = (k, v) => { try { localStorage.setItem("neko." + k, v); } catch {} };
const st = {
  at: null,               // { kind: "folder", lib, path } | { kind: "starred"|"recent"|"search"|"trash", q }
  items: [],
  sel: new Set(),
  anchor: null,
  view: pref("view", "list"),
  details: pref("details", "0") === "1",
  sort: null,             // { col, dir }; null keeps the server's order
};
let view = null;           // <main>, set by showDrive
const selected = () => st.items.filter((e) => st.sel.has(key(e)));
const inTrash = () => st.at?.kind === "trash";

// ---- columns ----

const COLS = {
  mtime: { label: "修改時間", cell: (e) => fmtTime(e.mtime), by: (e) => e.mtime },
  size: { label: "檔案大小", cell: (e) => (e.dir ? "—" : fmtBytes(e.size)), by: (e) => (e.dir ? -1 : e.size), cls: "r" },
  where: { label: "位置", cell: (e) => esc(where(e)), by: where },
  from: { label: "原本的位置", cell: (e) => esc(where({ lib: e.lib, path: e.from })), by: (e) => e.from },
  deleted: { label: "刪除時間", cell: (e) => fmtTime(e.deletedAt), by: (e) => e.deletedAt },
};
const VIEWS = {
  folder: { cols: ["mtime", "size"], empty: ["folder_open", "這個資料夾是空的", "把檔案或資料夾拖到這裡，或按左上角的「新增」上傳。"] },
  starred: { title: "已加星號", cols: ["where", "mtime", "size"], empty: ["star", "還沒有加星號的項目", "在檔案上按右鍵選「加上星號」，常用的檔案就會出現在這裡。"] },
  recent: { title: "最近", cols: ["where", "mtime", "size"], empty: ["schedule", "還沒有最近的檔案", "上傳或修改過的檔案會依時間排在這裡。"] },
  search: { title: "搜尋結果", cols: ["where", "mtime", "size"], empty: ["search_off", "找不到符合的項目", "換個關鍵字試試，搜尋會比對所有儲存空間裡的檔名。"] },
  trash: { title: "垃圾桶", cols: ["from", "deleted", "size"], empty: ["delete", "垃圾桶是空的", "刪除的檔案會先放在這裡 30 天，之後會永久刪除。還原後會回到原本的位置。"] },
};

function sorted(items) {
  const s = st.sort;
  if (!s) return items;
  const by = s.col === "name" ? (e) => e.name.toLowerCase() : COLS[s.col].by;
  return [...items].sort((a, b) => (a.dir !== b.dir && st.at.kind === "folder" ? (a.dir ? -1 : 1) : (by(a) > by(b) ? 1 : by(a) < by(b) ? -1 : 0) * s.dir));
}

// ---- actions: one list feeds the selection bar, the right-click menu and the ⋯ button ----

function actionsFor(items) {
  if (!items.length) return [];
  if (inTrash()) return [
    { icon: "restore_from_trash", label: "還原", run: () => restore(items) },
    { icon: "delete_forever", label: "永久刪除", run: () => deleteForever(items), danger: true },
  ];
  const one = items.length === 1 ? items[0] : null;
  const allStarred = items.every((e) => e.starred);
  if (!items.every((e) => canEdit(e.lib))) return [
    one && { icon: "open_in_new", label: one.dir ? "開啟" : "預覽", run: () => open(one), menuOnly: true },
    { icon: "download", label: "下載", run: () => download(items) },
    { icon: allStarred ? "star" : "star_outline", label: allStarred ? "移除星號" : "加上星號", run: () => star(items, !allStarred) },
    { icon: "info", label: "詳細資訊", run: () => toggleDetails(true), menuOnly: true },
  ].filter(Boolean);
  return [
    one && { icon: "open_in_new", label: one.dir ? "開啟" : "預覽", run: () => open(one), menuOnly: true },
    one && { icon: "link", label: "分享連結", run: () => shareDialog(one) },
    { icon: "download", label: "下載", run: () => download(items) },
    { icon: "drive_file_move", label: "移到…", run: () => moveDialog(items) },
    { icon: allStarred ? "star" : "star_outline", label: allStarred ? "移除星號" : "加上星號", run: () => star(items, !allStarred) },
    one && { icon: "edit", label: "重新命名", run: () => rename(one), hint: "F2" },
    one && !one.dir && { icon: "history", label: "版本紀錄", run: () => versionsDialog(one), menuOnly: true },
    one && { icon: "file_copy", label: "建立副本", run: () => copy(one), menuOnly: true },
    one && st.at.kind !== "folder" && { icon: "folder_open", label: "開啟所在位置", run: () => (location.hash = folderHash(one.lib, dirOf(one.path))), menuOnly: true },
    { icon: "info", label: "詳細資訊", run: () => toggleDetails(true), menuOnly: true },
    { icon: "delete", label: "移到垃圾桶", run: () => trash(items), danger: true, hint: "Del" },
  ].filter(Boolean);
}

// ---- rendering ----

function crumbs() {
  const at = st.at;
  if (at.kind !== "folder") {
    const t = at.kind === "search" ? `「${esc(at.q)}」的搜尋結果` : VIEWS[at.kind].title;
    return `<span class="c">${t}</span>`;
  }
  const segs = at.path === "." ? [] : at.path.split("/");
  const parts = [[libName(at.lib), "."], ...segs.map((s, i) => [s, segs.slice(0, i + 1).join("/")])];
  return parts.map(([n, p], i) => i === parts.length - 1
    ? `<span class="c" data-drop="${esc(p)}">${esc(n)}</span>`
    : `<a href="${folderHash(at.lib, p)}" data-drop="${esc(p)}">${esc(n)}</a><span class="sl">${icon("chevron_right")}</span>`).join("");
}

function frame() {
  view.innerHTML = `
    <div class="head">
      <nav class="path" aria-label="目前位置">${crumbs()}</nav><span class="cnt" id="cnt"></span>
      <span class="grow"></span>
      ${inTrash() ? `<span class="psub">放超過 30 天的項目會自動永久刪除</span><button class="btn txt" id="emptyTrash">${icon("delete_forever")}清空垃圾桶</button>` : ""}
      <div class="tg" role="group" aria-label="檢視方式">
        <button data-view="list" aria-label="清單" title="清單">${icon("view_list")}</button>
        <button data-view="grid" aria-label="格狀" title="格狀">${icon("grid_view")}</button>
      </div>
      ${st.at.kind === "folder" && drive.libs.find((l) => l.id === st.at.lib)?.role === "owner" ? `<button class="btn ton sm" id="accessBtn" title="管理誰能存取「${esc(libName(st.at.lib))}」">${icon("group_add")}共用</button>` : ""}
      <button class="ib" id="infoBtn" aria-label="詳細資訊" title="詳細資訊">${icon("info")}</button>
      <div class="selbar" id="selbar" hidden></div>
    </div>
    <div class="body">
      <div class="scroll" id="list" tabindex="-1"></div>
      <aside class="side" id="side" hidden></aside>
    </div>
    <div class="drop" id="drop" hidden><div>${icon("upload", "f")}<b>放開以上傳到「${esc(st.at.kind === "folder" ? (st.at.path === "." ? libName(st.at.lib) : st.at.path.split("/").pop()) : "")}」</b></div></div>`;
  $$("[data-view]", view).forEach((b) => (b.onclick = () => { st.view = b.dataset.view; setPref("view", st.view); draw(); }));
  $("#infoBtn").onclick = () => toggleDetails(!st.details);
  $("#accessBtn")?.addEventListener("click", () => accessDialog(st.at.lib));
  if (inTrash()) $("#emptyTrash").onclick = (e) => emptyTrash(e.currentTarget);
  wireDrops();
}

function rowHTML(e, cols) {
  const k = key(e), th = thumbURL(e);
  return `<tr data-k="${esc(k)}" class="${st.sel.has(k) ? "sel" : ""}" ${inTrash() ? "" : 'draggable="true"'} ${e.dir ? `data-drop="${esc(e.path)}"` : ""}>
    <td class="c-name"><span class="cb" role="checkbox" aria-checked="${st.sel.has(k)}" aria-label="選取">${icon("check")}</span>${th && !e.dir ? `<img class="ft thumb-s" loading="lazy" alt="" src="${esc(th)}">` : fileIcon(e)}<span class="nm">${esc(e.name)}</span>${e.starred ? icon("star", "f star") : ""}</td>
    ${cols.map((c) => `<td class="${COLS[c].cls || ""} dim">${COLS[c].cell(e)}</td>`).join("")}
    <td class="c-act"><span class="ra">${inTrash() ? `<button class="ib" data-act="restore" title="還原">${icon("restore_from_trash")}</button>`
      : `<button class="ib" data-act="share" title="分享連結">${icon("link")}</button><button class="ib" data-act="download" title="下載">${icon("download")}</button><button class="ib" data-act="star" title="${e.starred ? "移除星號" : "加上星號"}">${icon(e.starred ? "star" : "star_outline", e.starred ? "f" : "")}</button>`}<button class="ib" data-act="more" title="更多">${icon("more_vert")}</button></span></td></tr>`;
}

function tileHTML(e) {
  const k = key(e), th = thumbURL(e);
  return `<div class="tile ${e.dir ? "dir" : ""} ${st.sel.has(k) ? "sel" : ""}" data-k="${esc(k)}" ${inTrash() ? "" : 'draggable="true"'} ${e.dir ? `data-drop="${esc(e.path)}"` : ""} tabindex="-1">
    ${e.dir ? "" : `<div class="tthumb">${th ? `<img loading="lazy" alt="" src="${esc(th)}">` : `<span class="big k-${kindOf(e)[0]}">${icon(kindOf(e)[1], "f")}</span>`}</div>`}
    <div class="tmeta">${fileIcon(e)}<span class="nm">${esc(e.name)}</span>${e.starred ? icon("star", "f star") : ""}<button class="ib" data-act="more" title="更多">${icon("more_vert")}</button></div></div>`;
}

function draw() {
  const v = VIEWS[st.at.kind], items = sorted(st.items), list = $("#list");
  $$("[data-view]", view).forEach((b) => b.classList.toggle("on", b.dataset.view === st.view));
  $("#cnt").textContent = st.items.length ? `${st.items.length} 個項目` : "";
  if (!items.length) {
    const [ic, h, p] = v.empty;
    list.innerHTML = `<div class="empty">${icon(ic)}<h3>${h}</h3><p>${p}</p></div>`;
  } else if (st.view === "grid") {
    const dirs = items.filter((e) => e.dir), files = items.filter((e) => !e.dir);
    list.innerHTML = (dirs.length ? `<div class="sec">資料夾</div><div class="tiles dirs">${dirs.map(tileHTML).join("")}</div>` : "")
      + (files.length ? `<div class="sec">檔案</div><div class="tiles">${files.map(tileHTML).join("")}</div>` : "");
  } else {
    const head = (c, label, cls = "") => {
      const on = st.sort?.col === c;
      return `<th class="${cls}"><button class="sort ${on ? "on" : ""}" data-sort="${c}">${label}${on ? icon(st.sort.dir > 0 ? "arrow_upward" : "arrow_downward") : ""}</button></th>`;
    };
    list.innerHTML = `<table class="files"><thead><tr>${head("name", "名稱")}${v.cols.map((c) => head(c, COLS[c].label, COLS[c].cls)).join("")}<th></th></tr></thead>
      <tbody>${items.map((e) => rowHTML(e, v.cols)).join("")}</tbody></table>`;
    $$("[data-sort]", list).forEach((b) => (b.onclick = () => {
      const c = b.dataset.sort;
      st.sort = st.sort?.col === c ? { col: c, dir: -st.sort.dir } : { col: c, dir: c === "name" ? 1 : -1 };
      draw();
    }));
  }
  wireItems(list);
  paintSelection();
}

function paintSelection() {
  $$("[data-k]", view).forEach((el) => {
    const on = st.sel.has(el.dataset.k);
    el.classList.toggle("sel", on);
    el.querySelector(".cb")?.setAttribute("aria-checked", on);
  });
  const items = selected(), bar = $("#selbar");
  bar.hidden = !items.length;
  if (items.length) {
    const acts = actionsFor(items).filter((a) => !a.menuOnly);
    bar.innerHTML = `<button class="ib" id="clearSel" aria-label="取消選取" title="取消選取 (Esc)">${icon("close")}</button><b class="cnt">已選取 ${items.length} 個</b>
      ${acts.map((a, i) => `<button class="act ${a.danger ? "bad-t" : ""}" data-i="${i}">${icon(a.icon)}${a.label}</button>`).join("")}
      <span class="sz">${fmtBytes(items.reduce((n, e) => n + (e.dir ? 0 : e.size), 0))}</span>
      <button class="ib" id="selInfo" aria-label="詳細資訊" title="詳細資訊">${icon("info")}</button>`;
    $("#clearSel").onclick = () => select([]);
    $("#selInfo").onclick = () => toggleDetails(!st.details); // the bar covers the header's info button
    $$("[data-i]", bar).forEach((b) => (b.onclick = () => acts[b.dataset.i].run()));
  }
  renderDetails();
}

function select(keys, anchor) {
  st.sel = new Set(keys);
  if (anchor !== undefined) st.anchor = anchor;
  paintSelection();
}

// ---- details panel ----

function toggleDetails(on) {
  st.details = on;
  setPref("details", on ? "1" : "0");
  renderDetails();
}

function renderDetails() {
  const side = $("#side");
  if (!side) return;
  side.hidden = !st.details;
  $("#infoBtn")?.classList.toggle("on", st.details);
  if (!st.details) return;
  const items = selected();
  if (items.length !== 1) {
    side.innerHTML = `<div class="side-h"><b>${items.length ? `已選取 ${items.length} 個項目` : "詳細資訊"}</b><button class="ib" data-close-side aria-label="關閉">${icon("close")}</button></div>
      <div class="side-empty">${icon("info")}<p>${items.length ? `共 ${fmtBytes(items.reduce((n, e) => n + (e.dir ? 0 : e.size), 0))}` : "選取一個檔案或資料夾，查看它的詳細資訊。"}</p></div>`;
  } else {
    const e = items[0], th = thumbURL(e), [, ic, label] = kindOf(e);
    const rows = [["類型", label], ["大小", e.dir ? "—" : `${fmtBytes(e.size)}（${e.size.toLocaleString("zh-TW")} 位元組）`],
      ["位置", inTrash() ? "垃圾桶" : where(e)], ["修改時間", new Date(e.mtime).toLocaleString("zh-TW", { hour12: false })]];
    if (inTrash()) rows.push(["原本的位置", where({ lib: e.lib, path: e.from })], ["刪除時間", new Date(e.deletedAt).toLocaleString("zh-TW", { hour12: false })]);
    side.innerHTML = `<div class="side-h">${fileIcon(e)}<b class="nm">${esc(e.name)}</b><button class="ib" data-close-side aria-label="關閉">${icon("close")}</button></div>
      <div class="side-pv">${th && !e.dir ? `<img alt="" src="${esc(th)}">` : `<span class="big k-${kindOf(e)[0]}">${icon(ic, "f")}</span>`}</div>
      <dl>${rows.map(([k, v]) => `<dt>${k}</dt><dd>${esc(v)}</dd>`).join("")}</dl>
      ${inTrash() ? "" : `<div class="side-acts">${canEdit(e.lib) ? `<button class="btn ton" data-side="share">${icon("link")}分享連結</button>` : ""}<button class="btn ton" data-side="star">${icon(e.starred ? "star" : "star_outline", e.starred ? "f" : "")}${e.starred ? "移除星號" : "加上星號"}</button></div>`}`;
    side.querySelector('[data-side="share"]')?.addEventListener("click", () => shareDialog(e));
    side.querySelector('[data-side="star"]')?.addEventListener("click", () => star([e], !e.starred));
  }
  side.querySelector("[data-close-side]").onclick = () => toggleDetails(false);
}

// ---- pointer and keyboard ----

const byKey = (k) => st.items.find((e) => key(e) === k);

function wireItems(list) {
  list.onclick = (ev) => {
    const el = ev.target.closest("[data-k]");
    if (!el) { if (!ev.target.closest("button")) select([]); return; }
    const k = el.dataset.k, e = byKey(k), act = ev.target.closest("[data-act]")?.dataset.act;
    if (act) {
      if (!st.sel.has(k)) select([k], k);
      if (act === "more") return menu(ev.target.closest("[data-act]"), actionsFor(selected()));
      return { share: () => shareDialog(e), download: () => download([e]), star: () => star([e], !e.starred), restore: () => restore([e]) }[act]();
    }
    if (ev.target.closest(".cb") || ev.ctrlKey || ev.metaKey) {
      const s = new Set(st.sel);
      s.has(k) ? s.delete(k) : s.add(k);
      return select(s, k);
    }
    if (ev.shiftKey && st.anchor) {
      const order = sorted(st.items).map(key), a = order.indexOf(st.anchor), b = order.indexOf(k);
      return select(order.slice(Math.min(a, b), Math.max(a, b) + 1));
    }
    select([k], k);
  };
  list.ondblclick = (ev) => {
    const el = ev.target.closest("[data-k]");
    if (el && !ev.target.closest("button")) open(byKey(el.dataset.k));
  };
  list.oncontextmenu = (ev) => {
    const el = ev.target.closest("[data-k]");
    if (!el) return;
    ev.preventDefault();
    if (!st.sel.has(el.dataset.k)) select([el.dataset.k], el.dataset.k);
    menu({ x: ev.clientX, y: ev.clientY }, actionsFor(selected()));
  };
  $$("[draggable]", list).forEach((el) => (el.ondragstart = (ev) => {
    if (!st.sel.has(el.dataset.k)) select([el.dataset.k], el.dataset.k);
    ev.dataTransfer.setData("application/x-neko", "1");
    ev.dataTransfer.effectAllowed = "move";
  }));
}

function onKey(ev) {
  if (!view?.isConnected || $("#dlg").open || $("#pv") || ev.target.closest?.("input,textarea,select")) return;
  const items = selected(), order = sorted(st.items);
  const mod = ev.ctrlKey || ev.metaKey;
  if (ev.key === "Escape") { closeMenu(); select([]); }
  else if (mod && ev.key.toLowerCase() === "a") { ev.preventDefault(); select(order.map(key)); }
  else if ((ev.key === "Delete" || (ev.key === "Backspace" && mod)) && items.length) { ev.preventDefault(); inTrash() ? deleteForever(items) : trash(items); }
  else if (ev.key === "F2" && items.length === 1 && !inTrash()) { ev.preventDefault(); rename(items[0]); }
  else if (ev.key === "Enter" && items.length === 1) { ev.preventDefault(); open(items[0]); }
  else if ((ev.key === "ArrowDown" || ev.key === "ArrowUp") && order.length) {
    ev.preventDefault();
    const at = order.findIndex((e) => key(e) === st.anchor);
    const next = order[Math.max(0, Math.min(order.length - 1, at < 0 ? 0 : at + (ev.key === "ArrowDown" ? 1 : -1)))];
    if (ev.shiftKey && st.anchor) {
      const s = new Set(st.sel); s.add(key(next)); st.anchor = key(next); select(s);
    } else select([key(next)], key(next));
    $(`[data-k="${CSS.escape(key(next))}"]`, view)?.scrollIntoView({ block: "nearest" });
  }
}
addEventListener("keydown", onKey);

// ---- context menu ----

function closeMenu() { $("#menu")?.remove(); }
addEventListener("click", (e) => !e.target.closest("#menu,[data-act=more]") && closeMenu());
addEventListener("resize", closeMenu);

// at: an element to sit under, or {x, y} for a right-click.
export function menu(at, acts) {
  closeMenu();
  const m = document.createElement("div");
  m.id = "menu";
  m.className = "pop glass";
  m.setAttribute("role", "menu");
  m.innerHTML = acts.map((a, i) => `${a.danger && i ? '<div class="hr"></div>' : ""}<button class="mi ${a.danger ? "bad-t" : ""}" role="menuitem" data-i="${i}">${icon(a.icon)}${a.label}${a.hint ? `<span class="k">${a.hint}</span>` : ""}</button>`).join("");
  document.body.append(m);
  const r = at.getBoundingClientRect ? at.getBoundingClientRect() : { left: at.x, right: at.x, bottom: at.y, top: at.y };
  const w = m.offsetWidth, h = m.offsetHeight;
  m.style.left = Math.max(8, Math.min(innerWidth - w - 8, at.getBoundingClientRect ? r.right - w : r.left)) + "px";
  m.style.top = (r.bottom + h + 8 > innerHeight ? Math.max(8, r.top - h) : r.bottom + (at.getBoundingClientRect ? 4 : 0)) + "px";
  $$("[data-i]", m).forEach((b) => (b.onclick = () => { closeMenu(); acts[b.dataset.i].run(); }));
  m.querySelector("button")?.focus();
  m.onkeydown = (e) => {
    const bs = $$("button", m), i = bs.indexOf(document.activeElement);
    if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); bs[(i + (e.key === "ArrowDown" ? 1 : bs.length - 1)) % bs.length].focus(); }
    if (e.key === "Escape") closeMenu();
  };
}

// ---- operations ----

const reload = () => load(true);
async function each(items, fn) {
  let done = 0;
  for (const e of items) { await fn(e); done++; }
  return done;
}

function open(e) {
  if (e.dir) {
    if (inTrash()) return toast("資料夾在垃圾桶裡，請先還原再開啟");
    location.hash = folderHash(e.lib, e.path);
  } else preview(e);
}

function download(items) {
  if (items.length === 1 && !items[0].dir) return saveAs(fileURL(items[0]));
  const byLib = Map.groupBy(items, (e) => e.lib);
  for (const [lib, list] of byLib) saveAs(apiURL(ApiPaths.fileZip, { lib, path: list.map((e) => e.path) }));
  toast(items.length === 1 ? "正在打包資料夾…" : `正在打包 ${items.length} 個項目…`);
}

async function star(items, on) {
  await busy(null, async () => {
    await each(items, (e) => (on ? api("PUT", ApiPaths.fileStar, { lib: e.lib, path: e.path }) : api("DELETE", ApiPaths.fileUnstar, null, { lib: e.lib, path: e.path })));
    items.forEach((e) => (e.starred = on));
    toast(on ? "已加上星號" : "已移除星號");
    st.at.kind === "starred" ? reload() : draw();
  });
}

async function trash(items) {
  await busy(null, async () => {
    const gone = [];
    const n = await each(items, async (e) => { const r = await api("DELETE", ApiPaths.fileDelete, null, { lib: e.lib, path: e.path }); gone.push({ lib: e.lib, path: r.trash }); });
    toast(`已將 ${n} 個項目移到垃圾桶`, false, { label: "復原", run: () => restore(gone) });
    select([]);
    reload();
  });
}

async function restore(items) {
  let first;
  await busy(null, async () => {
    const n = await each(items, async (e) => { const r = await api("POST", ApiPaths.fileRestore, { lib: e.lib, path: e.path }); first ??= { lib: e.lib, path: r.path }; });
    toast(`已還原 ${n} 個項目`, false, { label: "開啟位置", run: () => (location.hash = folderHash(first.lib, dirOf(first.path))) });
  });
  select([]);
  reload();
}

async function deleteForever(items) {
  const ok = await dialog({ title: `永久刪除 ${items.length === 1 ? `「${items[0].name}」` : `${items.length} 個項目`}？`, text: "刪除後就無法復原。", ok: "永久刪除", danger: true });
  if (!ok) return;
  await busy(null, async () => {
    await each(items, (e) => api("DELETE", ApiPaths.fileDelete, null, { lib: e.lib, path: e.path, permanent: 1 }));
    toast("已永久刪除");
  });
  select([]);
  reload();
}

async function emptyTrash(btn) {
  const ok = await dialog({ title: "清空垃圾桶？", text: "垃圾桶裡的所有項目都會永久刪除，無法復原。相片的「最近刪除」不受影響。", ok: "清空垃圾桶", danger: true });
  if (ok) busy(btn, async () => { await api("DELETE", ApiPaths.fileTrashEmpty); toast("垃圾桶已清空"); select([]); await reload(); });
}

const badName = (n) => !n.trim() || /[\\/]/.test(n) || n.startsWith(".neko") || n === "." || n === "..";

async function rename(e) {
  const stem = e.dir ? e.name.length : e.name.length - extOf(e.name).length;
  const r = await dialog({ title: "重新命名", fields: [{ label: "名稱", name: "name", value: e.name }], ok: "重新命名", select: () => [0, stem || e.name.length] });
  if (!r || r.name === e.name) return;
  if (badName(r.name)) return toast("名稱不能是空白，也不能有 / 或 \\", true);
  await busy(null, async () => {
    const to = join(dirOf(e.path), r.name.trim());
    await api("POST", ApiPaths.fileMove, { lib: e.lib, from: e.path, to });
    select([e.lib + "\n" + to], e.lib + "\n" + to);
    await reload();
  });
}

async function copy(e) {
  await busy(null, async () => {
    const r = await api("POST", ApiPaths.fileCopy, { lib: e.lib, path: e.path });
    toast(`已建立「${r.name}」`);
    select([key(r)], key(r));
    await reload();
  });
}

export async function newFolder() {
  if (st.at?.kind !== "folder") return toast("請先開啟一個資料夾", true);
  if (!canEdit(st.at.lib)) return viewOnly();
  const at = st.at;
  const r = await dialog({ title: "新資料夾", fields: [{ label: "名稱", name: "name", value: "未命名資料夾" }], ok: "建立" });
  if (!r) return;
  if (badName(r.name)) return toast("名稱不能是空白，也不能有 / 或 \\", true);
  await busy(null, async () => {
    const p = join(at.path, r.name.trim());
    await api("POST", ApiPaths.fileMkdir, { lib: at.lib, path: p });
    select([at.lib + "\n" + p], at.lib + "\n" + p);
    await reload();
  });
}

async function move(items, lib, to) {
  if (items.some((e) => e.lib !== lib)) return toast("只能在同一個儲存空間裡移動", true);
  const moving = items.filter((e) => dirOf(e.path) !== to);
  if (moving.some((e) => to === e.path || to.startsWith(e.path + "/"))) return toast("不能把資料夾移到它自己裡面", true);
  if (!moving.length) return;
  await busy(null, async () => {
    const n = await each(moving, (e) => api("POST", ApiPaths.fileMove, { lib, from: e.path, to: join(to, e.name) }));
    toast(`已將 ${n} 個項目移到「${to === "." ? libName(lib) : to.split("/").pop()}」`, false, { label: "開啟", run: () => (location.hash = folderHash(lib, to)) });
    select([]);
    await reload();
  });
}

async function moveDialog(items) {
  const lib = items[0].lib;
  if (items.some((e) => e.lib !== lib)) return toast("只能在同一個儲存空間裡移動", true);
  let cur = dirOf(items[0].path);
  const blocked = (p) => items.some((e) => e.dir && (p === e.path || p.startsWith(e.path + "/")));
  const dest = await sheet(`<h3>移動 ${items.length === 1 ? `「${esc(items[0].name)}」` : `${items.length} 個項目`}</h3>
    <div class="picker"><div class="pk-h"><button type="button" class="ib" id="pkUp" aria-label="上一層">${icon("arrow_back")}</button><b id="pkAt"></b></div><div class="pk-list" id="pkList"></div></div>
    <div class="row"><button type="button" class="btn txt" data-close>取消</button><button type="button" class="btn pri" id="pkGo">移到這裡</button></div>`, (form, close) => {
    const show = async () => {
      $("#pkAt", form).textContent = cur === "." ? libName(lib) : cur.split("/").pop();
      $("#pkUp", form).disabled = cur === ".";
      $("#pkGo", form).disabled = blocked(cur) || items.every((e) => dirOf(e.path) === cur);
      $("#pkList", form).innerHTML = `<p class="dim">載入中…</p>`;
      const r = await api("GET", ApiPaths.files, null, { lib, path: cur });
      const dirs = r.entries.filter((e) => e.dir && e.path !== NekoRules.trashDir);
      $("#pkList", form).innerHTML = dirs.length ? dirs.map((e) => `<button type="button" class="pk-i" data-p="${esc(e.path)}" ${blocked(e.path) ? "disabled" : ""}>${icon("folder", "f")}<span>${esc(e.name)}</span>${icon("chevron_right")}</button>`).join("")
        : `<p class="dim">這裡沒有其他資料夾</p>`;
      $$("[data-p]", form).forEach((b) => (b.onclick = () => { cur = b.dataset.p; show().catch((e) => toast(e.message, true)); }));
    };
    $("#pkUp", form).onclick = () => { cur = dirOf(cur); show(); };
    $("#pkGo", form).onclick = () => close(cur);
    show().catch((e) => toast(e.message, true));
  });
  if (dest != null) await move(items, lib, dest);
}

// accessDialog: the library owner decides who else can view or edit it.
async function accessDialog(lib) {
  const levels = (edit) => `<option value="0">可以檢視</option><option value="1" ${edit ? "selected" : ""}>可以編輯</option>`;
  await sheet(`<h3>共用「${esc(libName(lib))}」</h3><p>加入的人登入後，就能在「檔案」和「相片」看到這個儲存空間裡的所有內容。</p>
    <div id="mem"><p class="dim">載入中…</p></div>
    <div class="new-link"><select id="who" aria-label="要加入的使用者"></select><select id="lvl" aria-label="權限">${levels(false)}</select>
    <button type="button" class="btn pri" id="addMem">${icon("person_add")}加入</button></div>
    <div class="row"><button type="button" class="btn txt" data-close>完成</button></div>`, (form) => {
    const set = (username, edit) => api("PUT", ApiPaths.libraryMemberPut(lib), { username, canEdit: edit });
    const paint = async () => {
      const [r, users] = await Promise.all([api("GET", ApiPaths.libraryMembers(lib)), api("GET", ApiPaths.users)]);
      $("#mem", form).innerHTML = `<div class="box-list"><div class="vrow">${icon("shield_person")}<span class="n">${esc(r.owner ?? "管理員")}</span><span class="dim">擁有者</span></div>
        ${r.members.map((m) => `<div class="vrow" data-u="${esc(m.id)}" data-n="${esc(m.username)}">${icon("person")}<span class="n">${esc(m.username)}</span>
          <select aria-label="${esc(m.username)} 的權限">${levels(m.canEdit)}</select><button type="button" class="ib" data-rm title="移除 ${esc(m.username)}">${icon("close")}</button></div>`).join("")}</div>`;
      const inside = new Set(r.members.map((m) => m.username));
      const left = users.filter((u) => !inside.has(u) && u !== r.owner);
      $("#who", form).innerHTML = left.length ? left.map((u) => `<option>${esc(u)}</option>`).join("") : `<option value="">沒有其他使用者</option>`;
      $("#addMem", form).disabled = !left.length;
      $$("[data-u]", form).forEach((row) => {
        row.querySelector("select").onchange = (ev) => busy(null, async () => { await set(row.dataset.n, ev.target.value === "1"); toast("已更新權限"); });
        row.querySelector("[data-rm]").onclick = (ev) => busy(ev.currentTarget, async () => {
          await api("DELETE", ApiPaths.libraryMemberDelete(lib, row.dataset.u));
          toast(`已移除 ${row.dataset.n}`);
          await paint();
        });
      });
    };
    $("#addMem", form).onclick = (ev) => busy(ev.currentTarget, async () => {
      await set($("#who", form).value, $("#lvl", form).value === "1");
      toast(`已加入 ${$("#who", form).value}`);
      await paint();
    });
    paint().catch((err) => toast(err.message, true));
  });
}

async function shareDialog(e) {
  const linkRow = (s) => `<div class="link-row" data-t="${esc(s.token)}"><input class="url" readonly value="${esc(location.origin + s.path)}">
    <button type="button" class="btn ton sm" data-copy>${icon("content_copy")}複製</button><button type="button" class="ib" data-stop title="停止分享">${icon("link_off")}</button>
    <small class="dim">${s.expiresAt ? `${fmtTime(s.expiresAt)} 到期` : "不會過期"}</small></div>`;
  let links = [];
  await sheet(`<h3>分享「${esc(e.name)}」</h3><p>知道連結的人不用登入就能${e.dir ? "瀏覽和下載這個資料夾" : "查看和下載這個檔案"}。</p>
    <div id="links"><p class="dim">載入中…</p></div>
    <div class="new-link"><select id="days" aria-label="有效期限"><option value="0">不會過期</option><option value="1">1 天後到期</option><option value="7" selected>7 天後到期</option><option value="30">30 天後到期</option></select>
    <button type="button" class="btn pri" id="mk">${icon("add_link")}建立連結</button></div>
    <div class="row"><button type="button" class="btn txt" data-close>完成</button></div>`, (form) => {
    const paint = () => {
      $("#links", form).innerHTML = links.length ? links.map(linkRow).join("") : `<p class="dim">還沒有分享連結。</p>`;
      $$("[data-t]", form).forEach((row) => {
        row.querySelector("[data-copy]").onclick = () => copyText(row.querySelector("input").value, row.querySelector("input"));
        row.querySelector("[data-stop]").onclick = (ev) => busy(ev.currentTarget, async () => {
          await api("DELETE", ApiPaths.shareDelete(row.dataset.t));
          links = links.filter((s) => s.token !== row.dataset.t);
          paint();
          toast("已停止分享");
        });
      });
    };
    api("GET", ApiPaths.shares).then((all) => { links = all.filter((s) => s.lib === e.lib && s.file === e.path); paint(); }).catch((err) => toast(err.message, true));
    $("#mk", form).onclick = (ev) => busy(ev.currentTarget, async () => {
      const s = await api("POST", ApiPaths.shareCreate, { lib: e.lib, path: e.path, days: +$("#days", form).value });
      links.unshift(s);
      paint();
      const input = $(`[data-t="${CSS.escape(s.token)}"] input`, form);
      await copyText(input.value, input);
    });
  });
}

async function versionsDialog(e) {
  await sheet(`<h3>「${esc(e.name)}」的版本紀錄</h3><p>檔案被覆寫時，舊版會保留在這裡，最多 20 個。還原舊版時，目前的版本也會留在紀錄裡。</p>
    <div id="vers"><p class="dim">載入中…</p></div>
    <div class="row"><button type="button" class="btn ton" id="newVer">${icon("upload")}上傳新版本</button><span class="grow"></span><button type="button" class="btn txt" data-close>完成</button></div>`, (form, close) => {
    const paint = async () => {
      const r = await api("GET", ApiPaths.fileVersions, null, { lib: e.lib, path: e.path });
      $("#vers", form).innerHTML = r.entries.length ? `<div class="box-list">${r.entries.map((v) => `<div class="vrow" data-v="${esc(v.path)}">${icon("history")}
        <span class="n">${fmtTime(v.mtime)}</span><span class="dim">${fmtBytes(v.size)}</span>
        <a class="ib" href="${esc(fileURL(v))}" download="${esc(e.name)}" title="下載這個版本">${icon("download")}</a>
        <button type="button" class="btn txt sm" data-restore>還原</button></div>`).join("")}</div>` : `<p class="dim">還沒有舊版本。</p>`;
      $$("[data-v]", form).forEach((row) => (row.querySelector("[data-restore]").onclick = (ev) => busy(ev.currentTarget, async () => {
        await api("POST", ApiPaths.fileVersionRestore, { lib: e.lib, path: e.path, version: row.dataset.v });
        toast("已還原這個版本");
        await paint();
        reload();
      })));
    };
    paint().catch((err) => toast(err.message, true));
    $("#newVer", form).onclick = () => {
      const input = document.createElement("input");
      input.type = "file";
      input.onchange = () => {
        if (!input.files[0]) return;
        upload([{ file: input.files[0], rel: e.name }], { lib: e.lib, path: dirOf(e.path) }, true);
        close();
      };
      input.click();
    };
  });
}

// ---- preview ----

function preview(e) {
  const list = sorted(st.items).filter((x) => !x.dir);
  let i = list.findIndex((x) => key(x) === key(e));
  const pv = document.createElement("div");
  pv.id = "pv";
  pv.className = "pv";
  pv.setAttribute("role", "dialog");
  pv.setAttribute("aria-modal", "true");
  document.body.append(pv);
  const show = () => {
    const f = list[i], x = extOf(f.name), [k, ic] = kindOf(f);
    pv.setAttribute("aria-label", f.name);
    pv.innerHTML = `<div class="pv-top glass"><button class="ib" data-pv="close" aria-label="關閉 (Esc)">${icon("arrow_back")}</button>${fileIcon(f)}<b class="nm">${esc(f.name)}</b>
      <span class="dim">${fmtBytes(f.size)} · ${fmtTime(f.mtime)}</span><span class="grow"></span>
      ${inTrash() ? "" : `<button class="ib" data-pv="share" title="分享連結">${icon("link")}</button>`}<button class="ib" data-pv="download" title="下載">${icon("download")}</button></div>
      <div class="pv-stage" id="pvStage"></div>
      ${list.length > 1 ? `<button class="ib pv-nav prev" data-pv="prev" aria-label="上一個">${icon("chevron_left")}</button><button class="ib pv-nav next" data-pv="next" aria-label="下一個">${icon("chevron_right")}</button>` : ""}`;
    const stage = $("#pvStage", pv);
    if (SHOWS.image.includes(x)) stage.innerHTML = `<img alt="${esc(f.name)}" src="${esc(fileURL(f, true))}">`;
    else if (SHOWS.video.includes(x)) stage.innerHTML = `<video controls autoplay playsinline src="${esc(fileURL(f, true))}" ${f.asset ? `poster="${esc(apiURL(ApiPaths.photoThumb(f.asset)))}"` : ""}></video>`;
    else if (k === "audio") stage.innerHTML = `<div class="pv-card">${icon("music_note", "f big")}<b>${esc(f.name)}</b><audio controls autoplay src="${esc(fileURL(f, true))}"></audio></div>`;
    else if (k === "pdf") stage.innerHTML = `<iframe title="${esc(f.name)}" src="${esc(fileURL(f, true))}"></iframe>`;
    else if (SHOWS.text.includes(x)) {
      stage.innerHTML = `<pre class="pv-text">載入中…</pre>`;
      const max = 256 * 1024;
      fetch(fileURL(f, true), { headers: { Range: `bytes=0-${max - 1}` } }).then((r) => r.text()).then((t) => {
        if (pv.isConnected && list[i] === f) $("pre", stage).textContent = t + (f.size > max ? "\n\n…只顯示前 256 KB，完整內容請下載。" : "");
      }).catch(() => ($("pre", stage).textContent = "無法載入這個檔案。"));
    } else if (f.asset) stage.innerHTML = `<img alt="${esc(f.name)}" src="${esc(apiURL(ApiPaths.photoThumb(f.asset)))}">`;
    else stage.innerHTML = `<div class="pv-card">${icon(ic, "f big")}<b>${esc(f.name)}</b><p class="dim">這種檔案無法在瀏覽器裡預覽。</p><button class="btn pri" data-pv="download">${icon("download")}下載</button></div>`;
    select([key(f)], key(f));
  };
  const close = () => { pv.remove(); removeEventListener("keydown", keys, true); };
  const step = (d) => { i = (i + d + list.length) % list.length; show(); };
  const keys = (ev) => {
    if ($("#dlg").open) return;
    if (ev.key === "Escape") { ev.stopPropagation(); close(); }
    else if (ev.key === "ArrowLeft") step(-1);
    else if (ev.key === "ArrowRight") step(1);
  };
  pv.onclick = (ev) => {
    const a = ev.target.closest("[data-pv]")?.dataset.pv;
    if (!a && ev.target.id === "pvStage") return close();
    ({ close, prev: () => step(-1), next: () => step(1), download: () => download([list[i]]), share: () => shareDialog(list[i]) })[a]?.();
  };
  addEventListener("keydown", keys, true);
  addEventListener("hashchange", close, { once: true });
  show();
}

// ---- drag and drop: OS files upload here, items move into folders ----

function wireDrops() {
  const drop = $("#drop");
  let depth = 0;
  const external = (ev) => [...ev.dataTransfer.types].includes("Files");
  const internal = (ev) => [...ev.dataTransfer.types].includes("application/x-neko");
  view.ondragenter = (ev) => {
    if (external(ev) && st.at.kind === "folder") { depth++; drop.hidden = false; }
  };
  view.ondragleave = (ev) => {
    if (external(ev) && --depth <= 0) { depth = 0; drop.hidden = true; }
  };
  view.ondragover = (ev) => {
    if (external(ev) && st.at.kind === "folder") { ev.preventDefault(); ev.dataTransfer.dropEffect = "copy"; return; }
    const t = ev.target.closest("[data-drop]");
    $$(".drop-on", view).forEach((x) => x !== t && x.classList.remove("drop-on"));
    if (internal(ev) && t && st.at.kind === "folder" && !st.sel.has(st.at.lib + "\n" + t.dataset.drop)) {
      ev.preventDefault();
      ev.dataTransfer.dropEffect = "move";
      t.classList.add("drop-on");
    }
  };
  view.ondrop = async (ev) => {
    $$(".drop-on", view).forEach((x) => x.classList.remove("drop-on"));
    depth = 0;
    drop.hidden = true;
    if (internal(ev)) {
      const t = ev.target.closest("[data-drop]");
      if (t) { ev.preventDefault(); canEdit(st.at.lib) ? move(selected(), st.at.lib, t.dataset.drop) : viewOnly(); }
      return;
    }
    if (!external(ev) || st.at.kind !== "folder") return;
    ev.preventDefault();
    if (!canEdit(st.at.lib)) return viewOnly();
    const at = { ...st.at };
    upload(await filesFromDrop(ev.dataTransfer), at);
  };
}

async function filesFromDrop(dt) {
  const entries = [...dt.items].map((i) => i.webkitGetAsEntry?.()).filter(Boolean); // must be read before any await
  if (!entries.length) return [...dt.files].map((file) => ({ file, rel: file.name }));
  const out = [];
  const walk = async (entry, prefix) => {
    if (entry.isFile) out.push({ file: await new Promise((res, rej) => entry.file(res, rej)), rel: prefix + entry.name });
    else if (entry.isDirectory) {
      const reader = entry.createReader();
      for (let batch; (batch = await new Promise((res, rej) => reader.readEntries(res, rej))).length;) {
        for (const e of batch) await walk(e, prefix + entry.name + "/");
      }
    }
  };
  for (const e of entries) await walk(e, "");
  return out;
}

// ---- uploads ----

const up = { rows: [], running: 0, open: true, timer: 0 };

export function pickUpload(folder) {
  if (st.at?.kind !== "folder") return toast("請先開啟一個資料夾", true);
  if (!canEdit(st.at.lib)) return viewOnly();
  const input = document.createElement("input");
  input.type = "file";
  input.multiple = true;
  input.webkitdirectory = folder;
  const at = { ...st.at };
  input.onchange = () => upload([...input.files].map((file) => ({ file, rel: file.webkitRelativePath || file.name })), at);
  input.click();
}

// replace: overwrite the existing file (its old copy goes to the version history) instead of keeping both.
function upload(files, at, replace = false) {
  if (!files.length) return;
  for (const { file, rel } of files) up.rows.push({ file, lib: at.lib, path: join(at.path, rel), replace, state: "wait", sent: 0 });
  up.open = true;
  pump();
  paintUploads();
}

function pump() {
  while (up.running < 3) {
    const row = up.rows.find((r) => r.state === "wait");
    if (!row) return;
    up.running++;
    row.state = "run";
    const xhr = new XMLHttpRequest();
    row.xhr = xhr;
    xhr.open("PUT", apiURL(ApiPaths.fileUpload, { lib: row.lib, path: row.path, ...(row.replace ? { overwrite: 1 } : { rename: 1 }) }));
    xhr.setRequestHeader("Authorization", "Bearer " + session.token);
    xhr.setRequestHeader("X-Mtime", String(row.file.lastModified));
    xhr.upload.onprogress = (e) => { row.sent = e.loaded; paintUploads(); };
    xhr.onloadend = () => {
      up.running--;
      if (xhr.status === 201) row.state = "done";
      else if (row.state !== "cancel") { row.state = "fail"; try { row.err = JSON.parse(xhr.responseText).error; } catch { row.err = xhr.status ? `伺服器回應 ${xhr.status}` : "連線中斷"; } }
      clearTimeout(up.timer);
      up.timer = setTimeout(() => {
        if (st.at?.kind === "folder" && up.rows.some((r) => r.state === "done" && r.lib === st.at.lib && dirOf(r.path).startsWith(st.at.path === "." ? "" : st.at.path))) reload();
      }, 400);
      pump();
      paintUploads();
    };
    xhr.send(row.file);
  }
}

function paintUploads() {
  let el = $("#uploads");
  if (!up.rows.length) return el?.remove();
  if (!el) {
    el = document.createElement("section");
    el.id = "uploads";
    el.className = "tx glass";
    el.setAttribute("aria-label", "上傳");
    document.body.append(el);
  }
  const left = up.rows.filter((r) => r.state === "wait" || r.state === "run");
  const failed = up.rows.filter((r) => r.state === "fail").length;
  const total = left.reduce((n, r) => n + r.file.size, 0), sent = left.reduce((n, r) => n + r.sent, 0);
  el.innerHTML = `<div class="th"><span class="led ${failed ? "warn" : left.length ? "busy" : "ok"}"></span>
    <b>${left.length ? `正在上傳 ${left.length} 個項目` : `已上傳 ${up.rows.length - failed} 個項目`}</b>
    <span class="sub">${left.length ? `${fmtBytes(sent)} / ${fmtBytes(total)}` : failed ? `${failed} 個失敗` : ""}</span><span class="grow"></span>
    <button class="ib" data-u="toggle" aria-label="${up.open ? "收合" : "展開"}">${icon(up.open ? "expand_more" : "expand_less")}</button>
    <button class="ib" data-u="close" aria-label="${left.length ? "取消全部" : "關閉"}">${icon("close")}</button></div>
    ${up.open ? `<div class="tx-list">${up.rows.slice(-50).map((r, i) => {
      const pct = r.file.size ? Math.round((r.sent / r.file.size) * 100) : 100;
      const sub = { wait: "等待中", run: `${pct}%`, done: `已上傳 · ${fmtBytes(r.file.size)}`, fail: `失敗：${r.err}`, cancel: "已取消" }[r.state];
      return `<div class="r">${fileIcon({ name: r.path })}<span class="n">${esc(r.path.split("/").pop())}</span>
        ${r.state === "done" ? icon("check_circle", "f ok") : r.state === "fail" ? `<button class="ib" data-retry="${up.rows.length - Math.min(50, up.rows.length) + i}" title="重試">${icon("refresh")}</button>` : `<span class="s">${sub}</span>`}
        ${r.state === "done" || r.state === "fail" ? `<span class="s wide ${r.state === "fail" ? "bad-t" : ""}">${esc(sub)}</span>` : `<span class="bar"><i style="width:${r.state === "run" ? pct : 0}%"></i></span>`}</div>`;
    }).join("")}</div>` : ""}`;
  el.querySelector('[data-u="toggle"]').onclick = () => { up.open = !up.open; paintUploads(); };
  el.querySelector('[data-u="close"]').onclick = () => {
    up.rows.forEach((r) => { if (r.state === "run") { r.state = "cancel"; r.xhr.abort(); } else if (r.state === "wait") r.state = "cancel"; });
    if (!left.length) up.rows = [];
    paintUploads();
  };
  $$("[data-retry]", el).forEach((b) => (b.onclick = () => { const r = up.rows[b.dataset.retry]; r.state = "wait"; r.sent = 0; pump(); paintUploads(); }));
}
addEventListener("beforeunload", (e) => { if (up.running) e.preventDefault(); }); // leaving would cut the uploads off

// ---- loading a place ----

async function load(keepSel) {
  const g = nav.gen, at = st.at;
  const data = await {
    folder: () => api("GET", ApiPaths.files, null, { lib: at.lib, path: at.path }),
    starred: () => api("GET", ApiPaths.fileStarred),
    recent: () => api("GET", ApiPaths.fileRecent),
    search: () => api("GET", ApiPaths.fileSearch, null, { q: at.q }),
    trash: () => api("GET", ApiPaths.fileTrash),
  }[at.kind]();
  if (g !== nav.gen) return;
  st.items = data.entries.filter((e) => !(at.kind === "folder" && e.path === NekoRules.trashDir));
  if (!keepSel) st.sel = new Set();
  else st.sel = new Set([...st.sel].filter((k) => st.items.some((e) => key(e) === k)));
  draw();
  if (data.truncated) toast("結果太多，只列出前面的部分。請用更精確的關鍵字。");
}

// parts: ["files", lib, ...path] | ["starred"] | ["recent"] | ["search", q] | ["trash"]
export async function showDrive(main, parts) {
  view = main;
  const [kind, ...rest] = parts;
  if (kind === "files") {
    const lib = rest[0] && drive.libs.some((l) => l.id === rest[0]) ? rest[0] : drive.libs[0]?.id;
    if (!lib) {
      view.innerHTML = `<div class="empty full">${icon("hard_drive")}<h3>還沒有儲存空間</h3><p>${session.me?.isAdmin ? `到<a href="#/admin/storage">管理 › 儲存空間</a>新增伺服器上的資料夾，就能在這裡瀏覽和上傳檔案。` : "請管理員新增儲存空間，之後就能在這裡瀏覽和上傳檔案。"}</p></div>`;
      return;
    }
    st.at = { kind: "folder", lib, path: rest[0] === lib && rest.length > 1 ? rest.slice(1).join("/") : "." };
  } else st.at = { kind, q: rest.join("/") };
  st.sort = kind === "files" ? { col: "name", dir: 1 } : null;
  st.anchor = null;
  frame();
  $("#list").innerHTML = `<div class="loading">${icon("progress_activity")}</div>`;
  await load(false);
}

// 我分享的: every link this account made, files and photos alike.
export async function showShares(main) {
  view = main;
  st.at = null;
  const g = nav.gen;
  const draw = async () => {
    const links = await api("GET", ApiPaths.shares);
    if (g !== nav.gen) return;
    const binned = (s) => s.file?.startsWith(NekoRules.trashDir + "/"); // the link sleeps until the item is restored
    const what = (s) => (binned(s) ? "在垃圾桶" : s.file != null ? where({ lib: s.lib, path: s.file }) : s.albumId ? "相片 · 相簿" : `相片 · ${s.count} 張`);
    main.innerHTML = `<div class="head"><nav class="path"><span class="c">我分享的</span></nav><span class="cnt">${links.length ? `${links.length} 個連結` : ""}</span></div>
      <div class="scroll">${links.length ? `<table class="files"><thead><tr><th>名稱</th><th>位置</th><th>建立時間</th><th>到期</th><th></th></tr></thead><tbody>
      ${links.map((s) => `<tr data-t="${esc(s.token)}"><td class="c-name">${s.file != null ? fileIcon({ name: s.title }) : `<span class="ft k-image">${icon("photo_library", "f")}</span>`}<span class="nm">${esc(s.title)}</span></td>
        <td class="dim" title="${binned(s) ? "項目在垃圾桶裡，連結暫時打不開；還原後就恢復" : esc(what(s))}">${esc(what(s))}</td><td class="dim">${fmtTime(s.createdAt)}</td><td class="dim">${s.expiresAt ? fmtTime(s.expiresAt) : "不會過期"}</td>
        <td class="c-act"><span class="ra on"><input class="url sr" readonly value="${esc(location.origin + s.path)}" tabindex="-1" aria-hidden="true">
          <button class="ib" data-copy title="複製連結">${icon("content_copy")}</button>
          ${s.file != null ? `<a class="ib" href="${binned(s) ? "#/trash" : folderHash(s.lib, dirOf(s.file))}" title="開啟所在位置">${icon("folder_open")}</a>` : ""}
          <button class="ib" data-stop title="停止分享">${icon("link_off")}</button></span></td></tr>`).join("")}</tbody></table>`
      : `<div class="empty">${icon("link")}<h3>還沒有分享連結</h3><p>在檔案或資料夾上按右鍵選「分享連結」，就能把它傳給沒有帳號的人。</p></div>`}</div>`;
    $$("[data-t]", main).forEach((row) => {
      row.querySelector("[data-copy]").onclick = () => copyText(row.querySelector("input").value, row.querySelector("input"));
      row.querySelector("[data-stop]").onclick = (ev) => busy(ev.currentTarget, async () => {
        await api("DELETE", ApiPaths.shareDelete(row.dataset.t));
        toast("已停止分享");
        await draw();
      });
    });
  };
  await draw();
}
