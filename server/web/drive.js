// 檔案: browse, select, upload, preview, share, move, pin and trash across every library.
import { $, $$, esc, icon, api, apiURL, toast, busy, dialog, sheet, fmtBytes, fmtTime, nav, session } from "./core.js";
import { ApiPaths, NekoRules } from "./contract.js";
import { dirOf, collapseUploads } from "./recent.js";
export { dirOf };

export const drive = { libs: [], shared: null, recent: null, recentAt: 0 }; // libs: GET /libraries, refreshed by app.js
export const libName = (id) => drive.libs.find((l) => l.id === id)?.name ?? drive.shared?.find((s) => s.lib === id)?.libName ?? "";
// The server enforces access; the UI only hides what a viewer can't do anyway. A library that
// isn't in the list was reached through one shared item, which is read-only.
const canEdit = (lib) => ["owner", "edit"].includes(drive.libs.find((l) => l.id === lib)?.role);
const viewOnly = () => toast("你只能檢視這個項目，不能修改", true);

// ---- names, kinds and URLs ----

const extOf = (n) => { const i = n.lastIndexOf("."); return i > 0 ? n.slice(i).toLowerCase() : ""; };
const join = (dir, name) => (dir === "." || !dir ? name : dir + "/" + name);
const key = (e) => e.lib + "\n" + e.path;

// [kind, icon, label, extensions]
const KINDS = [
  ["image", "image", "圖片", [...NekoRules.imageExtensions, ".bmp", ".svg", ".ico"]],
  ["video", "movie", "影片", [...NekoRules.videoExtensions, ".ogv"]],
  ["audio", "graphic_eq", "音訊", [".mp3", ".m4a", ".aac", ".flac", ".wav", ".ogg", ".opus", ".wma"]],
  ["pdf", "picture_as_pdf", "PDF 文件", [".pdf"]],
  ["doc", "description", "文件", [".doc", ".docx", ".odt", ".rtf", ".pages"]],
  ["sheet", "table_chart", "試算表", [".xls", ".xlsx", ".ods", ".csv", ".numbers"]],
  ["slide", "slideshow", "簡報", [".ppt", ".pptx", ".odp", ".key"]],
  ["text", "article", "文字檔", [".txt", ".md", ".log", ".json", ".xml", ".yaml", ".yml", ".ini", ".conf", ".js", ".ts", ".go", ".py", ".rs", ".kt", ".swift", ".java", ".c", ".h", ".cpp", ".css", ".html", ".sh", ".sql", ".toml"]],
  ["archive", "folder_zip", "壓縮檔", [".zip", ".rar", ".7z", ".tar", ".gz", ".tgz", ".xz"]],
];
const FOLDER = ["folder", "folder", "資料夾"], OTHER = ["file", "draft", "檔案"];
export const kindOf = (e) => (e.dir ? FOLDER : KINDS.find((k) => k[3].includes(extOf(e.name))) ?? OTHER);
export const KIND_FILTERS = [["folder", "資料夾"], ...KINDS.map(([k, , l]) => [k, l])];

// What the browser itself can show; everything else falls back to the photo thumbnail, if any.
const SHOWS = {
  image: [".jpg", ".jpeg", ".png", ".gif", ".webp", ".avif", ".bmp", ".svg", ".ico"],
  video: [".mp4", ".webm", ".m4v", ".mov", ".ogv"],
  text: [...KINDS.find((k) => k[0] === "text")[3], ".csv"],
};

export const fileURL = (e, inline) => apiURL(ApiPaths.fileDownload, { lib: e.lib, path: e.path, inline: inline ? 1 : undefined });
export const thumbURL = (e) => (e.dir ? null : e.asset ? apiURL(ApiPaths.photoThumb(e.asset)) : SHOWS.image.includes(extOf(e.name)) && e.size < 8e6 ? fileURL(e, true) : null);
export const fileIcon = (e) => { const [k, ic] = kindOf(e); return `<span class="ft k-${k}">${icon(e.dir && e.shared ? "folder_shared" : ic, "f")}</span>`; };
export const where = (e) => [libName(e.lib), ...(dirOf(e.path) === "." ? [] : dirOf(e.path).split("/"))].join(" / ");
const parentName = (e) => (dirOf(e.path) === "." ? libName(e.lib) : dirOf(e.path).split("/").pop());
export const folderHash = (lib, p = ".") => "#/files/" + [lib, ...(p === "." ? [] : p.split("/"))].map(encodeURIComponent).join("/");

// Avatars: "我" for the signed-in user, a colour per name for everyone else.
const AV = ["#3CC07A,#22945A", "#F0A04B,#D07A1E", "#4FA3E0,#2B7BBE", "#E06C9F,#B84A7B", "#C9A43B,#9C7E22"];
export const isMe = (n) => !!n && n === session.me?.username;
export const av = (n) => {
  const me = isMe(n), g = me ? "#7C6CF2,#5B4BD6" : AV[[...(n || "?")].reduce((a, c) => a + c.codePointAt(0), 0) % AV.length];
  return `<span class="av" style="background:linear-gradient(145deg,${g})" aria-hidden="true">${me ? "我" : esc((n || "?").slice(0, 1).toUpperCase())}</span>`;
};
export const who = (n) => (n ? `<span class="who">${av(n)}${isMe(n) ? "我" : esc(n)}</span>` : `<span class="dim">—</span>`);

// A card's picture: the real thumbnail when there is one, else a drawing of the kind of file.
export function thumbArt(e) {
  const th = thumbURL(e), [k, ic] = kindOf(e);
  if (th) return `<div class="thumb"><img loading="lazy" alt="" src="${esc(th)}"></div>`;
  const lines = `<i class="h1"></i><i></i><i style="width:84%"></i><i></i><i style="width:60%"></i><i></i>`;
  if (k === "pdf" || k === "doc" || k === "text") return `<div class="thumb t-${k}"><div class="page">${lines}</div></div>`;
  if (k === "sheet") return `<div class="thumb t-sheet"><div class="page rows"><i class="h1"></i></div></div>`;
  if (k === "slide") return `<div class="thumb t-slide"><div class="page"><i class="h1"></i><b class="blk"></b></div></div>`;
  if (k === "image") return `<div class="thumb t-image"><div class="page warm"><i class="h1"></i><b class="blk"></b></div></div>`;
  return `<div class="thumb t-icon k-${k}"><span class="big">${icon(ic, "f")}</span></div>`;
}
// A thumbnail that fails (file gone, not really an image) falls back to the drawing instead of a broken image.
document.addEventListener("error", (ev) => {
  const img = ev.target;
  if (img.tagName !== "IMG") return;
  if (img.parentElement?.matches(".card > .thumb")) img.parentElement.outerHTML = `<div class="thumb t-image"><div class="page warm"><i class="h1"></i><b class="blk"></b></div></div>`;
  else if (img.matches("img.thumb-s")) img.outerHTML = `<span class="ft k-image">${icon("image", "f")}</span>`;
}, true);

// ---- time words ----

export const clock = (s) => new Date(s).toLocaleTimeString("zh-TW", { hour: "2-digit", minute: "2-digit", hour12: false });
const dayDiff = (s) => { const a = new Date(s), b = new Date(); a.setHours(0, 0, 0, 0); b.setHours(0, 0, 0, 0); return Math.round((b - a) / 864e5); };
export function ago(s) {
  const m = (Date.now() - new Date(s)) / 6e4, d = dayDiff(s);
  if (m < 1) return "剛剛";
  if (m < 60) return `${Math.floor(m)} 分鐘前`;
  if (d === 0) return `${Math.floor(m / 60)} 小時前`;
  return d === 1 ? "昨天" : `${d} 天前`;
}
const VERB = { open: "開過", upload: "上傳", modify: "修改", mkdir: "建立", copy: "複製", move: "移動", rename: "改名", restore: "還原" };
const VERBED = { open: "開過", upload: "上傳了", modify: "修改了", mkdir: "建立了", copy: "複製了", move: "移動了", rename: "重新命名了", restore: "還原了" };
// why a file is suggested: "你 3 小時前開過", "mom 昨天修改", "你這週常開"
export const whyLine = (r) => (r.mine && r.action === "open" && r.opens >= 3 ? "你這週常開" : `${r.mine ? "你" : r.by} ${ago(r.at)}${VERB[r.action] ?? ""}`);
const actionText = (e) => (e.n > 1 ? `${esc(e.by)} 新增了 ${e.n} 個項目` : (e.mine ? "你" : esc(e.by) + " ") + (VERBED[e.action] ?? ""));

// My recent activity, shared by 首頁, the folder suggestions and 最近; refetched after a minute.
export async function recentActivity(force) {
  if (force || !drive.recent || Date.now() - drive.recentAt > 6e4) {
    drive.recent = (await api("GET", ApiPaths.activityRecent, null, { kind: "all" })).entries;
    drive.recentAt = Date.now();
  }
  return drive.recent;
}
// My public links, for the 分享 line in the details.
let linksCache = null;
const myLinks = async (force) => (linksCache = !force && linksCache ? linksCache : await api("GET", ApiPaths.shares));
export const linkPill = (s) => {
  if (!s) return `<span class="pill">未分享</span>`;
  if (!s.expiresAt) return `<span class="pill ok">連結 · 永不過期</span>`;
  const d = Math.ceil((new Date(s.expiresAt) - Date.now()) / 864e5);
  return d <= 0 ? `<span class="pill">連結 · 已過期</span>` : `<span class="pill ${d <= 3 ? "warn" : "ok"}">連結 · 剩 ${d} 天</span>`;
};

function saveAs(url) {
  const a = document.createElement("a");
  a.href = url;
  a.download = "";
  document.body.append(a);
  a.click();
  a.remove();
}

export async function copyText(text, input) {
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
  filter: { kind: "", owner: "", days: 0, mine: false },
  recentKind: "",
  group: pref("group", "none"), // "none" | "kind" | "date" | "size", as the Apple app's FilesGrouping
  sugOpen: pref("sugg", "1") === "1",
  pendingOpen: null,      // a key to preview once the folder has loaded (search results, 首頁)
};
let view = null;           // <main>, set by showDrive
const selected = () => st.items.filter((e) => st.sel.has(key(e)));
const inTrash = () => st.at?.kind === "trash";
export const lastFolder = () => pref("lastLib", "");
// The folder on screen (for the search box's scope), or null.
export const hereFolder = () => (st.at?.kind === "folder" && location.hash.startsWith("#/files") ?{ lib: st.at.lib, path: st.at.path } : null);
// shortcut: folder scope filters the library's search hits (capped by the server), fine until folders hold more matches than the cap.
export const inScope = (e, path) => !path || path === "." || e.path === path || e.path.startsWith(path + "/");
export const searchHash = (q, lib, path) => "#/search/" + [q, ...(lib ? [lib, ...(path && path !== "." ? path.split("/") : [])] : [])].map(encodeURIComponent).join("/");

// ---- columns ----

const sizeCell = (e) => (e.dir ? (e.items != null ? `${e.items} 項` : "—") : fmtBytes(e.size));
const COLS = {
  owner: { label: "擁有者", cell: (e) => who(e.owner), by: (e) => e.owner || "" },
  mtime: { label: "修改時間", cell: (e) => fmtTime(e.mtime), by: (e) => e.mtime, cls: "dim num" },
  size: { label: "大小", cell: sizeCell, by: (e) => (e.dir ? -1e15 + (e.items ?? 0) : e.size), cls: "r num" },
  where: { label: "位置", cell: (e) => esc(where(e)), by: where, cls: "dim" },
  from: { label: "原位置", cell: (e) => esc(dirOf(e.from) === "." ? libName(e.lib) : libName(e.lib) + " / " + dirOf(e.from).replaceAll("/", " / ")), by: (e) => e.from, cls: "dim wide" },
  deleted: { label: "刪除時間", cell: (e) => fmtTime(e.deletedAt), by: (e) => e.deletedAt, cls: "dim num" },
  action: { label: "動作", cell: actionText, by: (e) => e.action, cls: "dim" },
  when: { label: "時間", cell: (e) => (dayDiff(e.at) < 2 ? clock(e.at) : fmtTime(e.at)), by: (e) => e.at, cls: "dim num" },
  loc: { label: "位置", cell: (e) => esc(parentName(e)), by: parentName, cls: "r" },
};
const VIEWS = {
  folder: { cols: ["owner", "mtime", "size"], empty: ["folder_open", "這個資料夾是空的", "把檔案拖進來，或按下面的按鈕上傳"] },
  starred: { title: "常用", cols: ["where", "mtime", "size"], empty: ["push_pin", "還沒有常用的項目", "在任何檔案或資料夾上按 S，就能加到常用。"] },
  recent: { title: "最近", cols: ["action", "when", "loc"], empty: ["schedule", "這裡還沒有東西", "開過、上傳或別人修改的檔案會依時間排在這裡。"] },
  search: { title: "搜尋結果", cols: ["where", "owner", "mtime", "size"], empty: ["search_off", "找不到符合的項目", "換個關鍵字試試，搜尋會比對所有儲存空間裡的檔名。"] },
  trash: { title: "垃圾桶", cols: ["from", "deleted", "size"], empty: ["delete", "垃圾桶是空的", "刪除的項目會先放在這裡 30 天，之後才會永久刪除。"] },
};

function sorted(items) {
  const s = st.sort;
  if (!s) return items;
  const by = s.col === "name" ? (e) => e.name.toLowerCase() : COLS[s.col].by;
  return [...items].sort((a, b) => (a.dir !== b.dir && st.at.kind === "folder" ? (a.dir ? -1 : 1) : (by(a) > by(b) ? 1 : by(a) < by(b) ? -1 : 0) * s.dir));
}

const GROUPABLE = ["folder", "search", "starred"];
const GROUPINGS = [["none", "不分組"], ["kind", "依種類"], ["date", "依日期"], ["size", "依大小"]];
const KIND_ORDER = [...KIND_FILTERS.map(([k]) => k), "file"];
// groupOf gives an item's group as [rank, title]; groups show in rank order, items keep the sort inside them.
function groupOf(e) {
  if (st.group === "kind") { const [k, , label] = kindOf(e); return [KIND_ORDER.indexOf(k), label]; }
  if (st.group === "size") {
    if (e.dir) return [0, "資料夾"];
    const i = [1e6, 1e8, 1e9].findIndex((b) => e.size < b);
    return i < 0 ? [4, "大於 1 GB"] : [i + 1, ["小於 1 MB", "1 MB – 100 MB", "100 MB – 1 GB"][i]];
  }
  const d = dayDiff(e.mtime), t = new Date(e.mtime), now = new Date();
  if (d <= 0) return [0, "今天"];
  if (d === 1) return [1, "昨天"];
  if (d < 7) return [2, "過去 7 天"];
  if (d < 30) return [3, "過去 30 天"];
  return [4 + now.getFullYear() * 12 + now.getMonth() - (t.getFullYear() * 12 + t.getMonth()), `${t.getFullYear()} 年 ${t.getMonth() + 1} 月`];
}
function grouped(items) {
  const m = new Map();
  for (const e of items) { const [r, t] = groupOf(e); if (!m.has(t)) m.set(t, { r, t, items: [] }); m.get(t).items.push(e); }
  return [...m.values()].sort((a, b) => a.r - b.r);
}

// The grid's chips: 類型, 擁有者, 修改時間 and 只看我的.
const filterOn = () => { const f = st.filter; return !!(f.kind || f.owner || f.days || f.mine); };
function filtered(items) {
  const f = st.filter;
  return items.filter((e) => (!f.kind || kindOf(e)[0] === f.kind) && (!f.owner || e.owner === f.owner)
    && (!f.days || Date.now() - new Date(e.mtime) < f.days * 864e5) && (!f.mine || isMe(e.owner)));
}

// ---- actions: one list feeds the selection bar, the right-click menu and the ⋯ button ----

function actionsFor(items) {
  if (!items.length) return [];
  if (inTrash()) return [
    { id: "restore", icon: "restore", label: "還原", run: () => restore(items) },
    { id: "forever", icon: "delete_forever", label: "永久刪除", run: () => deleteForever(items), danger: true },
  ];
  const one = items.length === 1 ? items[0] : null;
  const edit = items.every((e) => canEdit(e.lib)), pinned = items.every((e) => e.starred);
  return [
    one && { id: "open", icon: "visibility", label: one.dir ? "開啟" : "預覽", hint: "Space", run: () => open(one) },
    one && { id: "tab", icon: "open_in_new", label: "在新分頁開啟", hint: "Enter", run: () => openTab(one) },
    { id: "download", icon: "download", label: "下載", run: () => download(items) },
    { sep: 1 },
    edit && { id: "share", icon: "link", label: "分享連結", hint: "Ctrl+Alt+A", run: () => (one ? shareDialog(one) : toast("一次只能分享一個項目", true)), solo: true },
    edit && { id: "move", icon: "drive_file_move", label: "移到…", hint: "Z", run: () => moveDialog(items) },
    edit && one && { id: "rename", icon: "drive_file_rename_outline", label: "重新命名", hint: "F2", run: () => rename(one) },
    { id: "pin", icon: "push_pin", fill: pinned, label: pinned ? "從常用移除" : "加到常用", hint: "S", run: () => star(items, !pinned) },
    { id: "info", icon: "info", label: "詳細資料", hint: "Alt+V D", run: () => toggleDetails(true) },
    edit && one && !one.dir && { id: "versions", icon: "history", label: "版本紀錄", run: () => versionsDialog(one) },
    edit && one && { id: "copy", icon: "file_copy", label: "建立副本", run: () => copy(one) },
    one && st.at?.kind !== "folder" && { id: "locate", icon: "folder_open", label: "開啟所在位置", run: () => (location.hash = folderHash(one.lib, dirOf(one.path))) },
    { sep: 1 },
    edit && { id: "trash", icon: "delete", label: "移到垃圾桶", hint: "Del", run: () => trash(items), danger: true },
  ].filter(Boolean);
}

// ---- rendering ----

const cbHTML = (on) => `<span class="cb" role="checkbox" aria-checked="${on}" aria-label="選取">${icon("check")}</span>`;
const badges = (e) => (e.starred ? `<span class="badge">${icon("push_pin", "f")}常用</span>` : "") + (e.shared ? `<span class="badge">${icon("group")}共用</span>` : "");

// The library and the folders above the current one; a folder reached through a shared item
// starts at 與我共用 instead of the library, which the user can't open.
function crumbs() {
  const at = st.at, segs = at.path === "." ? [] : at.path.split("/");
  const own = drive.libs.some((l) => l.id === at.lib);
  const root = own ? null : drive.shared?.find((s) => s.lib === at.lib && s.dir && (at.path === s.path || at.path.startsWith(s.path + "/")));
  let parts = [[libName(at.lib), "."], ...segs.map((s, i) => [s, segs.slice(0, i + 1).join("/")])];
  if (!own) parts = [["與我共用", null], ...parts.filter(([, p]) => p && root && (p === root.path || p.startsWith(root.path + "/")))];
  return parts.map(([n, p], i) => {
    const last = i === parts.length - 1, lib = own && i === 0;
    if (last) return `<button class="c ${lib ? "lib" : ""}" id="${lib ? "libBtn" : "curBtn"}" data-drop="${esc(p ?? "")}" aria-haspopup="menu">${esc(n)}${icon("arrow_drop_down")}</button>`;
    const el = lib ? `<button class="lib" id="libBtn" data-drop="." aria-haspopup="menu">${esc(n)}</button>` : `<a href="${p == null ? "#/shared" : folderHash(at.lib, p)}" ${p ? `data-drop="${esc(p)}"` : ""}>${esc(n)}</a>`;
    return el + `<span class="sl">${icon("chevron_right")}</span>`;
  }).join("");
}

function frame() {
  const at = st.at, k = at.kind, v = VIEWS[k];
  const title = k === "search" ? `「${esc(at.q)}」的搜尋結果` : v.title;
  const tg = k === "trash" ? "" : `<div class="tg" role="group" aria-label="檢視方式"><button data-view="list" aria-label="清單" title="清單">${icon("view_list")}</button><button data-view="grid" aria-label="格狀" title="格狀">${icon("grid_view")}</button></div>`;
  view.innerHTML = `
    <div class="head">${k === "folder" ? `<nav class="path" aria-label="目前位置">${crumbs()}<span class="cnt" id="cnt"></span></nav>` : `<h1 class="ptitle">${title}</h1><span class="cnt" id="cnt"></span>`}
      ${k === "search" && at.lib ? `<a class="chip on" href="${searchHash(at.q)}" title="改為搜尋所有儲存空間">${icon("folder")}${esc([libName(at.lib), ...(at.path ? at.path.split("/") : [])].join(" / "))}${icon("close")}</a>` : ""}
      <span class="grow"></span>
      ${k === "trash" ? `<button class="btn txt bad-t" id="emptyTrash">${icon("delete_sweep")}清空垃圾桶</button>` : ""}
      ${tg}${GROUPABLE.includes(k) ? `<button class="ib ${st.group !== "none" ? "on" : ""}" id="grpBtn" aria-haspopup="menu" aria-label="分組方式" title="分組方式">${icon("segment")}</button>` : ""}${k === "trash" ? "" : `<button class="ib" id="infoBtn" aria-label="詳細資料" title="詳細資料 (Alt+V D)">${icon("info")}</button>`}
    </div>
    ${k === "recent" ? `<div class="chips" id="rchips">${[["", "全部"], ["opened", "我開過的"], ["uploaded", "我上傳的"], ["others", "別人修改的"]].map(([v2, l]) => `<button class="chip ${st.recentKind === v2 ? "on" : ""}" data-rk="${v2}">${l}</button>`).join("")}</div>` : ""}
    ${k === "trash" ? `<div class="note-wrap"><div class="note">${icon("info", "dim")}<div class="t">刪除的項目放在各儲存空間的 <span class="url">${NekoRules.trashDir}</span> 資料夾，清空之前都能還原到原位置。</div></div></div>` : ""}
    <div class="selbar" id="selbar" hidden></div>
    <div class="body">
      <div class="scroll" id="list" tabindex="-1"></div>
      <aside class="side" id="side" hidden></aside>
    </div>
    <div class="drop" id="drop" hidden></div>`;
  $$("[data-view]", view).forEach((b) => (b.onclick = () => { st.view = b.dataset.view; setPref(k === "starred" ? "viewStarred" : "view", st.view); draw(); }));
  $("#infoBtn")?.addEventListener("click", () => toggleDetails(!st.details));
  $("#grpBtn")?.addEventListener("click", (e) => menu(e.currentTarget, GROUPINGS.map(([g, label]) => ({ icon: st.group === g ? "check" : "", label, run: () => {
    st.group = g; setPref("group", g); $("#grpBtn").classList.toggle("on", g !== "none"); draw();
  } }))));
  $("#emptyTrash")?.addEventListener("click", (e) => emptyTrash(e.currentTarget));
  $("#libBtn")?.addEventListener("click", (e) => libMenu(e.currentTarget));
  $("#curBtn")?.addEventListener("click", (e) => folderMenu(e.currentTarget));
  $$("[data-rk]", view).forEach((b) => (b.onclick = () => { st.recentKind = b.dataset.rk; showDrive(view, ["recent"]); }));
  wireDrops();
}

function rowHTML(e, cols) {
  const k = key(e), on = st.sel.has(k), th = thumbURL(e);
  return `<tr data-k="${esc(k)}" class="${on ? "sel" : ""}" ${inTrash() ? "" : 'draggable="true"'} ${e.dir ? `data-drop="${esc(e.path)}"` : ""}>
    <td class="c-ic">${cbHTML(on)}${th ? `<img class="ft thumb-s" loading="lazy" alt="" src="${esc(th)}">` : fileIcon(e)}</td>
    <td class="c-name"><span class="nm">${esc(e.name)}</span>${badges(e)}</td>
    ${cols.map((c) => `<td class="${COLS[c].cls || ""}">${COLS[c].cell(e)}</td>`).join("")}
    <td class="c-act"><span class="ra">${inTrash()
      ? `<button class="ib" data-act="restore" title="還原">${icon("restore")}</button><button class="ib bad-t" data-act="forever" title="永久刪除">${icon("delete_forever")}</button>`
      : `${canEdit(e.lib) ? `<button class="ib" data-act="share" title="分享連結">${icon("link")}</button>` : ""}<button class="ib" data-act="download" title="下載">${icon("download")}</button><button class="ib" data-act="star" title="${e.starred ? "從常用移除" : "加到常用"}">${icon("push_pin", e.starred ? "f" : "")}</button><button class="ib" data-act="more" title="更多">${icon("more_vert")}</button>`}</span></td></tr>`;
}

function tableHTML(items, cols, sortable = true) {
  const th = (c, label, cls = "") => {
    if (!sortable) return `<th class="${cls}">${label}</th>`;
    const on = st.sort?.col === c;
    return `<th class="${cls}"><button class="sort ${on ? "on" : ""}" data-sort="${c}">${label}${on ? icon(st.sort.dir > 0 ? "arrow_upward" : "arrow_downward") : ""}</button></th>`;
  };
  return `<table class="files"><thead><tr><th class="c-ic"></th>${th("name", "名稱")}${cols.map((c) => th(c, COLS[c].label, COLS[c].cls?.includes("r") ? "r" : "")).join("")}<th class="c-act"></th></tr></thead>
    <tbody>${items.map((e) => rowHTML(e, cols)).join("")}</tbody></table>`;
}

const ftileHTML = (e) => `<div class="ftile ${st.sel.has(key(e)) ? "sel" : ""}" data-k="${esc(key(e))}" ${inTrash() ? "" : 'draggable="true"'} data-drop="${esc(e.path)}" tabindex="-1">
  ${cbHTML(st.sel.has(key(e)))}${fileIcon(e)}<span class="nm">${esc(e.name)}</span>${st.at.kind === "starred" ? icon("push_pin", "f dim pinmark") : ""}</div>`;
export const cardHTML = (e, why, attrs = "") => `<div class="card ${st.sel.has(key(e)) ? "sel" : ""}" data-k="${esc(key(e))}" ${attrs || (inTrash() ? "" : 'draggable="true"')} tabindex="-1">
  ${thumbArt(e)}<span class="cbx">${cbHTML(st.sel.has(key(e)))}</span><div class="meta">${fileIcon(e)}<span class="nm">${esc(e.name)}</span><span class="why">${esc(why ?? `${fmtBytes(e.size)} · ${fmtTime(e.mtime)}`)}</span></div></div>`;

function gridHTML(items) {
  const dirs = items.filter((e) => e.dir), files = items.filter((e) => !e.dir);
  return (dirs.length ? `<div class="sec">資料夾</div><div class="fgrid">${dirs.map(ftileHTML).join("")}</div>` : "")
    + (files.length ? `<div class="sec">檔案</div><div class="fgrid">${files.map((e) => cardHTML(e, st.at.kind === "starred" ? fmtTime(e.mtime) : undefined)).join("")}</div>` : "");
}

function chipsHTML() {
  const f = st.filter, owners = [...new Set(st.items.map((e) => e.owner).filter(Boolean))];
  const lbl = (on, text) => `${on ? icon("check") : ""}${text}${icon("arrow_drop_down")}`;
  return `<div class="chips fchips">
    <button class="chip ${f.kind ? "on" : ""}" data-f="kind">${lbl(f.kind, f.kind ? KIND_FILTERS.find(([k]) => k === f.kind)[1] : "類型")}</button>
    ${owners.length > 1 || f.owner ? `<button class="chip ${f.owner ? "on" : ""}" data-f="owner">${lbl(f.owner, f.owner ? (isMe(f.owner) ? "我" : esc(f.owner)) : "擁有者")}</button>` : `<button class="chip" data-f="owner">${lbl(false, "擁有者")}</button>`}
    <button class="chip ${f.days ? "on" : ""}" data-f="days">${lbl(f.days, f.days ? { 1: "今天", 7: "最近 7 天", 30: "最近 30 天", 365: "最近一年" }[f.days] : "修改時間")}</button>
    <button class="chip ${f.mine ? "on" : ""}" data-f="mine">${f.mine ? icon("check") : ""}只看我的</button>
    ${filterOn() ? `<button class="chip ghost" data-f="clear">${icon("close")}清除</button>` : ""}</div>`;
}

function wireChips(list) {
  $$("[data-f]", list).forEach((b) => (b.onclick = () => {
    const f = st.filter, set = (k, v) => { f[k] = v; draw(); };
    const k = b.dataset.f;
    if (k === "mine") return set("mine", !f.mine);
    if (k === "clear") { st.filter = { kind: "", owner: "", days: 0, mine: false }; return draw(); }
    if (k === "kind") return menu(b, [{ label: "所有類型", icon: "apps", run: () => set("kind", "") }, ...KIND_FILTERS.map(([v, l]) => ({ label: l, icon: v === "folder" ? "folder" : KINDS.find((x) => x[0] === v)[1], run: () => set("kind", v) }))], { left: true });
    if (k === "owner") return menu(b, [{ label: "所有人", icon: "group", run: () => set("owner", "") }, ...[...new Set(st.items.map((e) => e.owner).filter(Boolean))].map((o) => ({ label: isMe(o) ? "我" : o, icon: "person", run: () => set("owner", o) }))], { left: true });
    if (k === "days") return menu(b, [[0, "不限"], [1, "今天"], [7, "最近 7 天"], [30, "最近 30 天"], [365, "最近一年"]].map(([d, l]) => ({ label: l, icon: "event", run: () => set("days", d) })), { left: true });
  }));
}

// Files of this folder something happened to lately: opened, changed by someone else, pinned.
function suggestions(items) {
  const reasons = new Map((drive.recent ?? []).map((r) => [key(r), r]));
  return items.filter((e) => !e.dir && (reasons.has(key(e)) || e.starred))
    .map((e) => ({ e, r: reasons.get(key(e)) }))
    .sort((a, b) => (b.r ? new Date(b.r.at) : 0) - (a.r ? new Date(a.r.at) : 0)).slice(0, 4)
    .map(({ e, r }) => ({ e, why: r ? whyLine(r) : "加到常用" }));
}

function draw() {
  const k = st.at.kind, v = VIEWS[k], list = $("#list");
  if (!list) return;
  const items = sorted(filtered(st.items));
  $$("[data-view]", view).forEach((b) => b.classList.toggle("on", b.dataset.view === st.view));
  const cnt = $("#cnt");
  if (cnt) cnt.textContent = st.items.length ? `${filterOn() ? `${items.length} / ` : ""}${st.items.length} 個項目` : k === "folder" ? "0 個項目" : "";
  const grid = st.view === "grid" && k !== "trash";
  const chips = (grid || filterOn()) && (k === "folder" || k === "search") ? chipsHTML() : "";
  let html = "";
  if (!st.items.length && k === "folder") {
    html = `<div class="empty-folder"><div><div class="art"><div class="f0"></div><div class="f1"></div><div class="pg"></div><div class="f2">${icon("upload")}</div></div>
      <h2>這個資料夾是空的</h2><p>把檔案拖進來，或按下面的按鈕上傳</p>
      ${canEdit(st.at.lib) ? `<div class="row-c"><button class="btn pri" id="emUp">${icon("upload_file")}上傳檔案</button><button class="btn ton" id="emDir">${icon("create_new_folder")}新資料夾</button></div>` : ""}</div></div>`;
  } else if (!items.length) {
    const [ic, h, p] = filterOn() ? ["filter_alt_off", "沒有符合篩選的項目", "換個條件，或清除篩選。"] : v.empty;
    html = chips + `<div class="empty">${icon(ic)}<h3>${h}</h3><p>${p}</p></div>`;
  } else if (GROUPABLE.includes(k) && st.group !== "none") {
    const why = (e) => (k === "starred" ? fmtTime(e.mtime) : undefined);
    html = chips + grouped(items).map(({ t, items: g }, i) => `<div class="grp-h">${esc(t)}<span class="dim num">${g.length}</span></div>${grid
      ? [g.filter((e) => e.dir).map(ftileHTML), g.filter((e) => !e.dir).map((e) => cardHTML(e, why(e)))].filter((x) => x.length).map((x) => `<div class="fgrid">${x.join("")}</div>`).join("")
      : tableHTML(g, v.cols, i === 0)}`).join("");
  } else if (grid) {
    html = chips + gridHTML(items);
  } else if (k === "recent") {
    const groups = [["今天", (d) => d === 0], ["昨天", (d) => d === 1], ["這週", (d) => d > 1 && d < 7], ["更早", (d) => d >= 7]];
    html = groups.map(([t, test]) => { const g = items.filter((e) => test(dayDiff(e.at))); return g.length ? `<div class="grp-h">${t}</div>${tableHTML(g, v.cols, false)}` : ""; }).join("");
  } else {
    const sugg = k === "folder" && !filterOn() ? suggestions(st.items) : [];
    html = chips + (sugg.length ? `<button class="sec sec-t" id="sugT" aria-expanded="${st.sugOpen}">${icon(st.sugOpen ? "expand_more" : "chevron_right")}建議</button>
      ${st.sugOpen ? `<div class="sugg">${sugg.map(({ e, why }) => cardHTML(e, why, 'data-sugg="1"')).join("")}</div>` : ""}` : "")
      + tableHTML(items, v.cols);
  }
  list.innerHTML = html;
  $("#emUp")?.addEventListener("click", () => pickUpload(false));
  $("#emDir")?.addEventListener("click", newFolder);
  $("#sugT")?.addEventListener("click", () => { st.sugOpen = !st.sugOpen; setPref("sugg", st.sugOpen ? "1" : "0"); draw(); });
  $$("[data-sort]", list).forEach((b) => (b.onclick = () => {
    const c = b.dataset.sort;
    st.sort = st.sort?.col === c ? { col: c, dir: -st.sort.dir } : { col: c, dir: c === "name" || c === "owner" ? 1 : -1 };
    draw();
  }));
  wireChips(list);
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
  if (!bar) return;
  bar.hidden = !items.length;
  if (items.length) {
    const acts = actionsFor(items), ids = inTrash() ? ["restore", "forever"] : ["share", "download", "move", "trash"];
    const barActs = ids.map((id) => acts.find((a) => a.id === id)).filter(Boolean);
    const more = acts.filter((a) => !barActs.includes(a) && !(a.id === "open" || a.id === "tab") || (items.length === 1 && (a.id === "open" || a.id === "tab")));
    bar.innerHTML = `<button class="ib" id="clearSel" aria-label="取消選取" title="取消選取 (Esc)">${icon("close")}</button><b class="cnt">已選取 ${items.length} 個</b>
      ${barActs.map((a) => `<button class="act ${a.danger ? "bad-t" : ""}" data-i="${a.id}" ${a.solo && items.length > 1 ? "disabled" : ""}>${icon(a.icon)}${a.label}</button>`).join("")}
      <button class="ib" id="selMore" aria-label="更多" title="更多">${icon("more_horiz")}</button>
      <span class="sz">${fmtBytes(items.reduce((n, e) => n + (e.dir ? 0 : e.size), 0))}</span>`;
    $("#clearSel").onclick = () => select([]);
    $("#selMore").onclick = (ev) => menu(ev.currentTarget, more, { left: true });
    $$("[data-i]", bar).forEach((b) => (b.onclick = () => acts.find((a) => a.id === b.dataset.i).run()));
  }
  renderDetails();
}

function select(keys, anchor) {
  st.sel = new Set(keys);
  if (anchor !== undefined) st.anchor = anchor;
  paintSelection();
}

// ---- details pane ----

function toggleDetails(on) {
  st.details = on;
  setPref("details", on ? "1" : "0");
  renderDetails();
}

// kv rows shared by the details pane and the preview's side panel.
async function detailRows(e, { size = true } = {}) {
  const [, , label] = kindOf(e);
  const [links, hist] = await Promise.all([myLinks().catch(() => []), api("GET", ApiPaths.fileActivity, null, { lib: e.lib, path: e.path }).then((r) => r.entries).catch(() => [])]);
  const link = links.find((s) => s.lib === e.lib && s.file === e.path);
  const born = [...hist].reverse().find((a) => a.path === e.path && ["upload", "mkdir", "copy"].includes(a.action));
  const rows = [["類型", e.dir ? `資料夾${e.items != null ? ` · ${e.items} 項` : ""}` : label + (e.pages ? ` · ${e.pages} 頁` : "")]];
  if (size) rows.push(["大小", e.dir ? "—" : fmtBytes(e.size)]);
  rows.push(["位置", esc(where(e))], ["擁有者", isMe(e.owner) ? "我" : esc(e.owner || "—")], ["修改時間", fmtTime(e.mtime)],
    ["建立時間", born ? fmtTime(born.at) : "—"], ["分享", linkPill(link) + (e.shared ? ` <span class="pill">已與家人共用</span>` : "")], ["常用", e.starred ? "是" : "否"]);
  return { kv: `<dl class="kv">${rows.map(([k, v]) => `<dt>${k}</dt><dd>${v}</dd>`).join("")}</dl>`, hist };
}

const ACT = { open: "開過這個檔案", upload: "上傳了這個檔案", modify: "修改了這個檔案", mkdir: "建立了這個資料夾", copy: "建立了這份副本", move: "移動到這裡", rename: "重新命名", restore: "從垃圾桶還原", link: "建立了分享連結", share: "分享給 ", delete: "移到垃圾桶" };
export const actRow = (a, item) => `<div class="act-row">${av(a.by)}<div>${a.mine ? "你" : esc(a.by) + " "}${ACT[a.action] ?? a.action}${a.action === "share" ? esc(a.detail) : ""}${item && a.path !== item.path ? `<span class="dim">：${esc(a.path.split("/").pop())}</span>` : ""}<small>${fmtTime(a.at)}</small></div></div>`;

async function renderDetails() {
  const side = $("#side");
  if (!side) return;
  side.hidden = !st.details;
  view.classList.toggle("with-side", st.details);
  $("#infoBtn")?.classList.toggle("on", st.details);
  if ($("#infoBtn")) $("#infoBtn").innerHTML = icon("info", st.details ? "f acc" : "");
  if (!st.details) return;
  const items = selected();
  const head = (e) => `<div class="top">${e ? fileIcon(e) : icon("info")}<b class="nm">${e ? esc(e.name) : items.length ? `已選取 ${items.length} 個項目` : "詳細資料"}</b><button class="ib" data-close-side aria-label="關閉">${icon("close")}</button></div>`;
  if (items.length !== 1) {
    side.innerHTML = head(null) + `<div class="side-empty">${icon("info")}<p>${items.length ? `共 ${fmtBytes(items.reduce((n, e) => n + (e.dir ? 0 : e.size), 0))}` : "選取一個檔案或資料夾，查看它的詳細資料。"}</p></div>`;
  } else {
    const e = items[0];
    side.innerHTML = head(e) + thumbArt(e) + `<div class="tabs2" role="tablist"><button class="${side.dataset.tab !== "act" ? "on" : ""}" data-tab="info">詳細資料</button><button class="${side.dataset.tab === "act" ? "on" : ""}" data-tab="act">活動</button></div><div id="sideBody"><p class="dim">載入中…</p></div>`;
    if (inTrash()) {
      $("#sideBody", side).innerHTML = `<dl class="kv"><dt>類型</dt><dd>${kindOf(e)[2]}</dd><dt>大小</dt><dd>${e.dir ? "—" : fmtBytes(e.size)}</dd><dt>原位置</dt><dd>${COLS.from.cell(e)}</dd><dt>刪除時間</dt><dd>${fmtTime(e.deletedAt)}</dd></dl>`;
    } else {
      const { kv, hist } = await detailRows(e);
      if (selected()[0] !== e || !side.isConnected) return; // the selection moved on meanwhile
      const body = $("#sideBody", side);
      const paint = () => {
        body.innerHTML = side.dataset.tab === "act"
          ? (hist.length ? hist.map((a) => actRow(a, e)).join("") : `<p class="dim">還沒有活動紀錄。</p>`)
          : kv + (hist.length ? `<div class="lbl">最近活動</div>${hist.slice(0, 3).map((a) => actRow(a, e)).join("")}` : "");
      };
      paint();
      $$("[data-tab]", side).forEach((b) => (b.onclick = () => { side.dataset.tab = b.dataset.tab; $$("[data-tab]", side).forEach((x) => x.classList.toggle("on", x === b)); paint(); }));
    }
  }
  side.querySelector("[data-close-side]").onclick = () => toggleDetails(false);
}

// ---- pointer and keyboard ----

const byKey = (k) => st.items.find((e) => key(e) === k);
let lastClick = { k: null, t: 0 };

function wireItems(list) {
  list.onclick = (ev) => {
    const el = ev.target.closest("[data-k]");
    if (!el) { if (!ev.target.closest("button")) select([]); return; }
    const k = el.dataset.k, e = byKey(k), act = ev.target.closest("[data-act]")?.dataset.act;
    if (!e) return;
    if (act) {
      if (!st.sel.has(k)) select([k], k);
      if (act === "more") return menu(ev.target.closest("[data-act]"), actionsFor(selected()));
      return { share: () => shareDialog(e), download: () => download([e]), star: () => star([e], !e.starred), restore: () => restore([e]), forever: () => deleteForever([e]) }[act]();
    }
    // A selection bar appearing moves the rows, so the second click of a double-click is matched by time, not by row.
    if (ev.detail === 2 && lastClick.k && Date.now() - lastClick.t < 600) return open(byKey(lastClick.k) ?? e);
    lastClick = { k, t: Date.now() };
    if (el.dataset.sugg) return open(e);
    if (ev.target.closest(".cb") || ev.ctrlKey || ev.metaKey) {
      const s = new Set(st.sel);
      s.has(k) ? s.delete(k) : s.add(k);
      return select(s, k);
    }
    if (ev.shiftKey && st.anchor) {
      const order = sorted(filtered(st.items)).map(key), a = order.indexOf(st.anchor), b = order.indexOf(k);
      return select(order.slice(Math.min(a, b), Math.max(a, b) + 1));
    }
    select([k], k);
  };
  list.oncontextmenu = (ev) => {
    const el = ev.target.closest("[data-k]");
    if (!el || !byKey(el.dataset.k)) return;
    ev.preventDefault();
    if (!st.sel.has(el.dataset.k)) select([el.dataset.k], el.dataset.k);
    menu({ x: ev.clientX, y: ev.clientY }, actionsFor(selected()));
  };
  $$("[draggable]", list).forEach((el) => (el.ondragstart = (ev) => {
    if (!st.sel.has(el.dataset.k)) select([el.dataset.k], el.dataset.k);
    ev.dataTransfer.setData("application/x-neko", "1");
    ev.dataTransfer.effectAllowed = "move";
    const items = selected(), g = document.createElement("div");
    g.className = "ghost glass";
    g.innerHTML = items.slice(0, 2).map(fileIcon).join("") + `<span>${esc(items[0].name)}${items.length > 1 ? " 等" : ""}</span>${items.length > 1 ? `<span class="n">${items.length}</span>` : ""}`;
    document.body.append(g);
    ev.dataTransfer.setDragImage(g, 20, 20);
    setTimeout(() => g.remove());
  }));
}

let chord = null; // "c" or "v" after Alt+C / Alt+V, for the two-key shortcuts
function onKey(ev) {
  if (!view?.isConnected || !st.at || $("#dlg").open || $("#pv") || ev.target.closest?.("input,textarea,select,[contenteditable]")) return;
  const items = selected(), order = sorted(filtered(st.items)), k = ev.key.toLowerCase();
  const mod = ev.ctrlKey || ev.metaKey, one = items.length === 1 ? items[0] : null;
  const edit = items.length && items.every((e) => canEdit(e.lib)) && !inTrash();
  if (chord) {
    const c = chord; chord = null;
    const run = c === "c" ? { f: newFolder, u: () => pickUpload(false), i: () => pickUpload(true) }[k] : c === "v" && k === "d" ? () => toggleDetails(!st.details) : null;
    if (run) { ev.preventDefault(); return run(); }
  }
  if (ev.altKey && !mod && (k === "c" || k === "v")) { ev.preventDefault(); chord = k; setTimeout(() => (chord = null), 1500); return; }
  if (ev.key === "Escape") { closeMenu(); select([]); }
  else if (mod && ev.altKey && k === "a" && one && edit) { ev.preventDefault(); shareDialog(one); }
  else if (mod && k === "a") { ev.preventDefault(); select(order.map(key)); }
  else if ((ev.key === "Delete" || (ev.key === "Backspace" && mod)) && items.length) { ev.preventDefault(); inTrash() ? deleteForever(items) : edit ? trash(items) : viewOnly(); }
  else if (ev.key === "F2" && one && !inTrash()) { ev.preventDefault(); edit ? rename(one) : viewOnly(); }
  else if (ev.key === " " && one) { ev.preventDefault(); open(one); }
  else if (ev.key === "Enter" && one) { ev.preventDefault(); one.dir ? open(one) : openTab(one); }
  else if (k === "z" && !mod && items.length && !inTrash()) { ev.preventDefault(); edit ? moveDialog(items) : viewOnly(); }
  else if (k === "s" && !mod && items.length && !inTrash()) { ev.preventDefault(); star(items, !items.every((e) => e.starred)); }
  else if ((ev.key === "ArrowDown" || ev.key === "ArrowUp") && order.length) {
    ev.preventDefault();
    const at = order.findIndex((e) => key(e) === st.anchor);
    const next = order[Math.max(0, Math.min(order.length - 1, at < 0 ? 0 : at + (ev.key === "ArrowDown" ? 1 : -1)))];
    if (ev.shiftKey && st.anchor) {
      const s = new Set(st.sel); s.add(key(next)); st.anchor = key(next); select(s);
    } else select([key(next)], key(next));
    $(`#list [data-k="${CSS.escape(key(next))}"]`, view)?.scrollIntoView({ block: "nearest" });
  }
}
addEventListener("keydown", onKey);

// ---- menus and popovers ----

export function closeMenu() { $("#menu")?.remove(); }
addEventListener("click", (e) => !e.target.closest("#menu,[data-act=more],[aria-haspopup]") && closeMenu());
addEventListener("resize", closeMenu);

// place puts a popover under (or above) an element, or at {x, y} for a right-click.
function place(m, at, { left = false, up = false } = {}) {
  const r = at.getBoundingClientRect ? at.getBoundingClientRect() : { left: at.x, right: at.x, bottom: at.y, top: at.y };
  const w = m.offsetWidth, h = m.offsetHeight, el = !!at.getBoundingClientRect;
  m.style.left = Math.max(8, Math.min(innerWidth - w - 8, el && !left ? r.right - w : r.left)) + "px";
  m.style.top = (up || r.bottom + h + 8 > innerHeight ? Math.max(8, r.top - h - (el ? 6 : 0)) : r.bottom + (el ? 6 : 0)) + "px";
}

// popover shows custom content in the one floating layer; wire(el) hooks it up.
export function popover(at, html, wire = () => {}, opts = {}) {
  closeMenu();
  const m = document.createElement("div");
  m.id = "menu";
  m.className = "pop glass " + (opts.cls || "");
  m.innerHTML = html;
  document.body.append(m);
  place(m, at, opts);
  wire(m);
  return m;
}

// menu: acts are {icon, label, run, hint, danger, fill} or {sep: 1}; at is an element or {x, y}.
export function menu(at, acts, opts = {}) {
  const list = acts.filter((a, i) => !a.sep || (i > 0 && i < acts.length - 1 && !acts[i - 1].sep && !acts.slice(i + 1).every((x) => x.sep)));
  const m = popover(at, list.map((a, i) => a.sep ? `<div class="hr"></div>`
    : `<button class="mi ${a.danger ? "bad-t" : ""}" role="menuitem" data-i="${i}" ${a.disabled ? "disabled" : ""}>${icon(a.icon, a.fill ? "f" : "")}${esc(a.label)}${a.hint ? `<span class="k">${a.hint}</span>` : ""}</button>`).join(""), () => {}, { ...opts, cls: "menu" });
  m.setAttribute("role", "menu");
  $$("[data-i]", m).forEach((b) => (b.onclick = () => { closeMenu(); list[b.dataset.i].run(); }));
  m.querySelector("button")?.focus();
  m.onkeydown = (e) => {
    const bs = $$("button", m), i = bs.indexOf(document.activeElement);
    if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); bs[(i + (e.key === "ArrowDown" ? 1 : bs.length - 1)) % bs.length].focus(); }
    if (e.key === "Escape") closeMenu();
  };
}

// A library as a drive bay: LED, name, used / total and a meter (warn above 80 %).
const hot = (l) => l.total && (l.total - l.free) / l.total > 0.8;
const fill = (frac, cls) => `<i class="${cls}" style="width:${Math.round(frac * 100)}%"></i>`;
const tb = (n) => (n >= 1e12 ? (n / 1e12).toFixed(2).replace(/\.?0+$/, "") + " TB" : fmtBytes(n));
export const bayHTML = (l, on) => `<button class="bay2 ${on ? "on" : ""}" data-lib="${esc(l.id)}"><span class="top"><span class="led ${hot(l) ? "warn" : "ok"}"></span><b>${esc(l.name)}</b>
  <span class="num">${l.total ? `${tb(l.total - l.free)} / ${tb(l.total)}` : "容量不明"}</span></span><span class="meter2">${fill(l.total ? 1 - l.free / l.total : 0, hot(l) ? "u hot" : "u")}</span></button>`;
export const isHot = hot;
const connectStorage = () => (session.me?.isAdmin ? (location.hash = "#/admin/storage") : toast("只有管理員可以連接新的儲存空間", true));
export { connectStorage };

// 切換儲存空間: every library as a bay, plus where to add one.
function libMenu(at) {
  popover(at, `<div class="lbl">切換儲存空間</div>${drive.libs.map((l) => bayHTML(l, l.id === st.at?.lib)).join("")}<div class="hr"></div>
    <button class="mi" id="lmAdd">${icon("add_circle")}連接儲存空間</button>${session.me?.isAdmin ? `<button class="mi" id="lmAdmin">${icon("dns")}在管理後台設定</button>` : ""}
    ${drive.libs.find((l) => l.id === st.at?.lib)?.role === "owner" ? `<button class="mi" id="lmAccess">${icon("group_add")}管理「${esc(libName(st.at.lib))}」的存取權</button>` : ""}`, (m) => {
    $$("[data-lib]", m).forEach((b) => (b.onclick = () => { closeMenu(); location.hash = folderHash(b.dataset.lib); }));
    $("#lmAdd", m).onclick = () => { closeMenu(); connectStorage(); };
    $("#lmAdmin", m)?.addEventListener("click", () => { closeMenu(); location.hash = "#/admin/storage"; });
    $("#lmAccess", m)?.addEventListener("click", () => { closeMenu(); accessDialog(st.at.lib); });
  }, { left: true, cls: "libpop" });
}

// The current folder's own actions, from the ▾ next to its name.
function folderMenu(at) {
  const here = { lib: st.at.lib, path: st.at.path, name: st.at.path.split("/").pop(), dir: true, mtime: "", size: 0 };
  const edit = canEdit(st.at.lib);
  menu(at, [
    edit && { icon: "create_new_folder", label: "新資料夾", hint: "Alt+C F", run: newFolder },
    edit && { icon: "upload_file", label: "上傳檔案", hint: "Alt+C U", run: () => pickUpload(false) },
    edit && { icon: "drive_folder_upload", label: "上傳資料夾", hint: "Alt+C I", run: () => pickUpload(true) },
    { sep: 1 },
    edit && { icon: "link", label: "分享連結", run: () => shareDialog(here) },
    { icon: "download", label: "下載資料夾", run: () => download([here]) },
    edit && { icon: "drive_file_rename_outline", label: "重新命名", run: () => rename(here) },
    { icon: "info", label: "詳細資料", run: () => { select([]); toggleDetails(true); } },
  ].filter(Boolean), { left: true });
}

// ---- operations ----

const reload = () => load(true);
async function each(items, fn) {
  let done = 0;
  for (const e of items) { await fn(e); done++; }
  return done;
}

const opened = (e) => api("POST", ApiPaths.fileOpened, { lib: e.lib, path: e.path }).then(() => (drive.recentAt = 0)).catch(() => {});

export function open(e) {
  if (e.dir) {
    if (inTrash()) return toast("資料夾在垃圾桶裡，請先還原再開啟");
    location.hash = folderHash(e.lib, e.path);
  } else {
    const list = st.at?.kind === "folder" || st.items.includes(e) ? sorted(filtered(st.items)).filter((x) => !x.dir) : [e];
    preview(list.includes(e) ? list : [e], Math.max(0, list.indexOf(e)));
  }
}

function openTab(e) {
  if (e.dir) return open(e);
  opened(e);
  window.open(fileURL(e, true), "_blank", "noopener");
}

// openEntry goes to an item from anywhere (search, 首頁): a folder opens, a file previews in its folder.
export function openEntry(e) {
  if (e.dir) return void (location.hash = folderHash(e.lib, e.path));
  const target = folderHash(e.lib, dirOf(e.path));
  if (location.hash === target && st.at?.kind === "folder") return open(st.items.find((x) => key(x) === key(e)) ?? e);
  st.pendingOpen = key(e);
  location.hash = target;
}

function download(items) {
  items.filter((e) => !e.dir).forEach(opened);
  if (items.length === 1 && !items[0].dir) return saveAs(fileURL(items[0]));
  const byLib = Map.groupBy(items, (e) => e.lib);
  for (const [lib, list] of byLib) saveAs(apiURL(ApiPaths.fileZip, { lib, path: list.map((e) => e.path) }));
  toast(items.length === 1 ? "正在打包資料夾…" : `正在打包 ${items.length} 個項目…`);
}

async function star(items, on) {
  await busy(null, async () => {
    await each(items, (e) => (on ? api("PUT", ApiPaths.fileStar, { lib: e.lib, path: e.path }) : api("DELETE", ApiPaths.fileUnstar, null, { lib: e.lib, path: e.path })));
    items.forEach((e) => (e.starred = on));
    toast(on ? "已加到常用" : "已從常用移除");
    st.at?.kind === "starred" ? reload() : view?.isConnected && draw();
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
  if (e.path === ".") return toast("儲存空間的名稱請到管理後台修改", true);
  const stem = e.dir ? e.name.length : e.name.length - extOf(e.name).length;
  const r = await dialog({ title: "重新命名", fields: [{ label: "名稱", name: "name", value: e.name }], ok: "重新命名", select: () => [0, stem || e.name.length] });
  if (!r || r.name === e.name) return;
  if (badName(r.name)) return toast("名稱不能是空白，也不能有 / 或 \\", true);
  await busy(null, async () => {
    const to = join(dirOf(e.path), r.name.trim());
    await api("POST", ApiPaths.fileMove, { lib: e.lib, from: e.path, to });
    if (st.at?.kind === "folder" && st.at.path === e.path) return void (location.hash = folderHash(e.lib, to));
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
  if (st.at?.kind !== "folder" || !view?.isConnected) return toast("請先在「所有檔案」開啟一個資料夾", true);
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

export async function newAlbum() {
  const r = await dialog({ title: "新相簿", fields: [{ label: "相簿名稱", name: "name", value: "" }], ok: "建立" });
  if (!r) return;
  await busy(null, async () => {
    const a = await api("POST", ApiPaths.albumCreate, { name: r.name.trim() });
    toast(`已建立相簿「${a.name}」`, false, { label: "開啟", run: () => (location.hash = "#/photos/album/" + encodeURIComponent(a.id)) });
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

// 移動: browse folders (「N 項 ›」 goes in), pick one, or make a new one right there.
async function moveDialog(items) {
  const lib = items[0].lib;
  if (items.some((e) => e.lib !== lib)) return toast("只能在同一個儲存空間裡移動", true);
  let cur = dirOf(items[0].path), pick = null;
  const blocked = (p) => items.some((e) => e.dir && (p === e.path || p.startsWith(e.path + "/")));
  const names = items.slice(0, 3).map((e) => e.name).join("、") + (items.length > 3 ? ` 等 ${items.length} 個` : "");
  const dest = await sheet(`<h2>${items.length === 1 ? `移動「${esc(items[0].name)}」` : `移動 ${items.length} 個項目`}</h2><p class="lead">${esc(names)}</p>
    <nav class="path sm" id="mvPath"></nav><div class="mvlist" id="mvList"></div>
    <div class="mvnew" id="mvNew" hidden><input type="text" id="mvName" value="未命名資料夾" aria-label="新資料夾名稱"><button type="button" class="btn ton" id="mvMk">建立</button></div>
    <div class="foot"><button type="button" class="btn txt" id="mvNewBtn">${icon("create_new_folder")}新資料夾</button><span class="grow"></span><button type="button" class="btn out" data-close>取消</button><button type="button" class="btn pri" id="mvGo"></button></div>`, (form, close) => {
    form.classList.add("wide");
    const target = () => pick ?? cur;
    const paintGo = () => {
      const t = target();
      $("#mvGo", form).textContent = `移到「${t === "." ? libName(lib) : t.split("/").pop()}」`;
      $("#mvGo", form).disabled = blocked(t) || items.every((e) => dirOf(e.path) === t);
    };
    const show = async () => {
      const segs = cur === "." ? [] : cur.split("/");
      const parts = [[libName(lib), "."], ...segs.map((s, i) => [s, segs.slice(0, i + 1).join("/")])];
      $("#mvPath", form).innerHTML = parts.map(([n, p], i) => i === parts.length - 1 ? `<span class="c">${esc(n)}</span>` : `<a href="#" data-to="${esc(p)}">${esc(n)}</a><span class="sl">${icon("chevron_right")}</span>`).join("");
      $$("[data-to]", form).forEach((a) => (a.onclick = (ev) => { ev.preventDefault(); cur = a.dataset.to; pick = null; show(); }));
      $("#mvList", form).innerHTML = `<p class="dim pad">載入中…</p>`;
      paintGo();
      const r = await api("GET", ApiPaths.files, null, { lib, path: cur });
      const dirs = r.entries.filter((e) => e.dir && e.path !== NekoRules.trashDir);
      $("#mvList", form).innerHTML = dirs.length ? dirs.map((e) => `<div class="mi ${pick === e.path ? "on" : ""} ${blocked(e.path) ? "dis" : ""}" data-p="${esc(e.path)}" role="option" tabindex="0">
        ${icon(e.shared ? "folder_shared" : "folder", "f")}<span class="n">${esc(e.name)}</span><button type="button" class="k in" data-in="${esc(e.path)}" title="打開「${esc(e.name)}」">${e.items ?? 0} 項 ${icon("chevron_right")}</button></div>`).join("")
        : `<p class="dim pad">這裡沒有其他資料夾</p>`;
      $$("[data-p]", form).forEach((b) => (b.onclick = (ev) => {
        if (b.classList.contains("dis")) return;
        if (ev.target.closest("[data-in]")) { cur = b.dataset.p; pick = null; return void show().catch((err) => toast(err.message, true)); }
        pick = pick === b.dataset.p ? null : b.dataset.p;
        $$("[data-p]", form).forEach((x) => x.classList.toggle("on", x.dataset.p === pick));
        paintGo();
      }));
      $$("[data-p]", form).forEach((b) => (b.ondblclick = () => { if (!b.classList.contains("dis")) { cur = b.dataset.p; pick = null; show(); } }));
    };
    $("#mvNewBtn", form).onclick = () => { $("#mvNew", form).hidden = false; $("#mvName", form).select(); };
    $("#mvMk", form).onclick = (ev) => busy(ev.currentTarget, async () => {
      const n = $("#mvName", form).value;
      if (badName(n)) return toast("名稱不能是空白，也不能有 / 或 \\", true);
      const p = join(cur, n.trim());
      await api("POST", ApiPaths.fileMkdir, { lib, path: p });
      $("#mvNew", form).hidden = true;
      pick = p;
      await show();
    });
    $("#mvGo", form).onclick = () => close(target());
    show().catch((e) => toast(e.message, true));
  });
  if (dest != null) await move(items, lib, dest);
}

// accessDialog: the library owner decides who else can view or edit the whole library.
async function accessDialog(lib) {
  const levels = (edit) => `<option value="0">可以檢視</option><option value="1" ${edit ? "selected" : ""}>可以編輯</option>`;
  await sheet(`<h2>共用「${esc(libName(lib))}」</h2><p class="lead">加入的人登入後，就能在「檔案」和「相片」看到這個儲存空間裡的所有內容。</p>
    <div id="mem"><p class="dim">載入中…</p></div>
    <div class="new-link"><select id="who" aria-label="要加入的使用者"></select><select id="lvl" aria-label="權限">${levels(false)}</select>
    <button type="button" class="btn pri" id="addMem">${icon("person_add")}加入</button></div>
    <div class="foot"><span class="grow"></span><button type="button" class="btn pri" data-close>完成</button></div>`, (form) => {
    const set = (username, edit) => api("PUT", ApiPaths.libraryMemberPut(lib), { username, canEdit: edit });
    const paint = async () => {
      const [r, users] = await Promise.all([api("GET", ApiPaths.libraryMembers(lib)), api("GET", ApiPaths.users)]);
      $("#mem", form).innerHTML = `<div class="opt">${av(r.owner ?? "管理員")}<div class="t">${esc(r.owner ?? "管理員")}<small>擁有者</small></div></div>
        ${r.members.map((m) => `<div class="opt" data-u="${esc(m.id)}" data-n="${esc(m.username)}">${av(m.username)}<div class="t">${esc(m.username)}<small>${esc(libName(lib))} 的使用者</small></div>
          <select class="sel-chip" aria-label="${esc(m.username)} 的權限">${levels(m.canEdit)}</select><button type="button" class="ib" data-rm title="移除 ${esc(m.username)}">${icon("close")}</button></div>`).join("")}`;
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

// 分享: family members by account name, and one public link with expiry, password and download options.
// e is a file or folder; a photo or album link (from 我分享的連結) passes {link} and only gets the link part.
export async function shareDialog(e, { link: only } = {}) {
  const isItem = !only;
  const title = isItem ? e.name : only.title;
  let link = only ?? null;
  const url = (s) => s.url || location.origin + s.path;
  await sheet(`<h2>${isItem ? fileIcon(e) : `<span class="ft k-image">${icon("photo_album", "f")}</span>`}分享「${esc(title)}」</h2>
    ${isItem ? `<div class="lbl">家人</div>
    <label class="field">${icon("person_add")}<input type="text" id="shWho" list="shUsers" placeholder="輸入帳號名稱" autocomplete="off" aria-label="輸入帳號名稱"><datalist id="shUsers"></datalist>
      <button type="button" class="btn ton sm" id="shAdd" hidden>加入</button></label>
    <div id="shPeople"><p class="dim">載入中…</p></div>` : ""}
    <div class="lbl">公開連結</div>
    <div class="field" id="shLink"></div>
    <div id="shOpts"></div>
    <div class="foot"><button type="button" class="btn txt bad-t" id="shStop">${icon("link_off")}停用連結</button><span class="grow"></span><button type="button" class="btn pri" data-close>完成</button></div>`, (form) => {
    form.classList.add("wide");
    const days = (s) => (!s?.expiresAt ? 0 : Math.max(1, Math.round((new Date(s.expiresAt) - new Date(s.createdAt)) / 864e5)));
    const left = (s) => (!s.expiresAt ? "永不" : (() => { const d = Math.ceil((new Date(s.expiresAt) - Date.now()) / 864e5); return d <= 0 ? "已過期" : `剩 ${d} 天`; })());
    const put = async (body) => { link = await api("PUT", ApiPaths.shareUpdate(link.token), body); linksCache = null; paintLink(); };
    const paintLink = () => {
      $("#shStop", form).hidden = !link;
      $("#shLink", form).innerHTML = link
        ? `${icon("link")}<input class="v mono" readonly value="${esc(url(link))}" aria-label="公開連結"><button type="button" class="btn ton sm" id="shCopy">${icon("content_copy")}複製</button>`
        : `${icon("link")}<span class="v dim">還沒有公開連結，知道連結的人不用登入就能${e?.dir ? "瀏覽這個資料夾" : "查看"}</span><button type="button" class="btn ton sm" id="shMake">${icon("add_link")}建立連結</button>`;
      $("#shOpts", form).innerHTML = link ? `
        <div class="opt">${icon("event", "dim")}<div class="t">到期時間<small>${link.expiresAt ? `${fmtTime(link.expiresAt)} 到期 · ${left(link)}` : "到期後連結自動失效"}</small></div><button type="button" class="sel-chip" id="shDays" aria-haspopup="menu">${link.expiresAt ? `${days(link)} 天` : "永不"}${icon("arrow_drop_down")}</button></div>
        <div class="opt">${icon("lock", "dim")}<div class="t">需要密碼${link.hasPassword ? "<small>開啟連結時要先輸入密碼</small>" : ""}</div><button type="button" class="sw" role="switch" aria-checked="${link.hasPassword}" id="shPw" aria-label="需要密碼"></button></div>
        <div class="pwrow" id="shPwRow" hidden><input type="password" id="shPwIn" placeholder="設定連結密碼（4 到 72 個字元）" autocomplete="new-password" aria-label="連結密碼"><button type="button" class="btn pri sm" id="shPwSet">設定</button></div>
        <div class="opt">${icon("download", "dim")}<div class="t">允許下載<small>關閉後只能線上預覽</small></div><button type="button" class="sw" role="switch" aria-checked="${link.allowDownload !== false}" id="shDl" aria-label="允許下載"></button></div>` : "";
      $("#shCopy", form)?.addEventListener("click", () => copyText(url(link), $("#shLink input", form)));
      $("#shMake", form)?.addEventListener("click", (ev) => busy(ev.currentTarget, async () => {
        link = await api("POST", ApiPaths.shareCreate, { lib: e.lib, path: e.path, days: 30 });
        linksCache = null;
        paintLink();
        await copyText(url(link), $("#shLink input", form));
      }));
      $("#shDays", form)?.addEventListener("click", (ev) => menu(ev.currentTarget, [[1, "1 天"], [7, "7 天"], [30, "30 天"], [90, "90 天"], [0, "永不過期"]].map(([d, l]) => ({ icon: "event", label: l, run: () => busy(null, () => put({ days: d })) }))));
      $("#shPw", form)?.addEventListener("click", () => {
        if (link.hasPassword) return busy(null, async () => { await put({ password: "" }); toast("已移除密碼"); });
        $("#shPwRow", form).hidden = false;
        $("#shPw", form).setAttribute("aria-checked", "true");
        $("#shPwIn", form).focus();
      });
      const setPw = (ev) => busy(ev?.currentTarget, async () => { await put({ password: $("#shPwIn", form).value }); toast("已設定密碼"); });
      $("#shPwSet", form)?.addEventListener("click", setPw);
      $("#shPwIn", form)?.addEventListener("keydown", (ev) => ev.key === "Enter" && (ev.preventDefault(), setPw()));
      $("#shDl", form)?.addEventListener("click", () => busy(null, () => put({ allowDownload: link.allowDownload === false })));
    };
    $("#shStop", form).onclick = (ev) => busy(ev.currentTarget, async () => {
      await api("DELETE", ApiPaths.shareDelete(link.token));
      linksCache = null;
      link = null;
      toast("已停用連結");
      if (only) return form.closest("dialog").close();
      paintLink();
    });
    const paintPeople = async () => {
      const [r, users] = await Promise.all([api("GET", ApiPaths.fileMembers, null, { lib: e.lib, path: e.path }), api("GET", ApiPaths.users).catch(() => [])]);
      const taken = new Set([r.owner, ...r.libraryUsers.map((u) => u.username), ...r.members.map((m) => m.username)]);
      $("#shUsers", form).innerHTML = users.filter((u) => !taken.has(u)).map((u) => `<option value="${esc(u)}">`).join("");
      $("#shPeople", form).innerHTML = `${r.owner ? `<div class="opt">${av(r.owner)}<div class="t">${isMe(r.owner) ? "我" : esc(r.owner)}<small>擁有者</small></div></div>` : ""}
        ${r.libraryUsers.filter((u) => u.username !== r.owner).map((u) => `<div class="opt">${av(u.username)}<div class="t">${isMe(u.username) ? "我" : esc(u.username)}<small>${esc(r.library)} 的使用者</small></div><span class="sel-chip static">${u.canEdit ? "可編輯" : "可檢視"}</span></div>`).join("")}
        ${r.members.map((m) => `<div class="opt" data-m="${esc(m.id)}" data-n="${esc(m.username)}">${av(m.username)}<div class="t">${isMe(m.username) ? "我" : esc(m.username)}<small>只能看到這個${e.dir ? "資料夾" : "檔案"}</small></div><button type="button" class="sel-chip" aria-haspopup="menu">可檢視${icon("arrow_drop_down")}</button></div>`).join("")}`;
      $$("[data-m]", form).forEach((row) => (row.querySelector("button").onclick = (ev) => menu(ev.currentTarget, [
        { icon: "visibility", label: "可檢視", run: () => {} },
        { sep: 1 },
        { icon: "person_remove", label: "移除存取權", danger: true, run: () => busy(null, async () => {
          await api("DELETE", ApiPaths.fileMemberRemove, null, { lib: e.lib, path: e.path, user: row.dataset.m });
          toast(`已移除 ${row.dataset.n}`);
          await paintPeople();
        }) },
      ])));
    };
    if (isItem) {
      const add = (ev) => busy(ev?.currentTarget ?? $("#shAdd", form), async () => {
        const username = $("#shWho", form).value.trim();
        if (!username) return;
        await api("PUT", ApiPaths.fileMemberAdd, { lib: e.lib, path: e.path, username });
        $("#shWho", form).value = "";
        $("#shAdd", form).hidden = true;
        toast(`已分享給 ${username}`);
        await paintPeople();
      });
      $("#shWho", form).oninput = () => ($("#shAdd", form).hidden = !$("#shWho", form).value.trim());
      $("#shWho", form).onkeydown = (ev) => ev.key === "Enter" && (ev.preventDefault(), add());
      $("#shAdd", form).onclick = add;
      paintPeople().catch((err) => ($("#shPeople", form).innerHTML = `<p class="dim">${esc(err.message)}</p>`));
      myLinks(true).then((all) => { link = all.find((s) => s.lib === e.lib && s.file === e.path) ?? null; paintLink(); }).catch((err) => toast(err.message, true));
    }
    paintLink();
  });
  if (view?.isConnected && st.at) reload().catch(() => {});
}

async function versionsDialog(e) {
  await sheet(`<h2>「${esc(e.name)}」的版本紀錄</h2><p class="lead">檔案被覆寫時，舊版會保留在這裡，最多 20 個。還原舊版時，目前的版本也會留在紀錄裡。</p>
    <div id="vers"><p class="dim">載入中…</p></div>
    <div class="foot"><button type="button" class="btn ton" id="newVer">${icon("upload")}上傳新版本</button><span class="grow"></span><button type="button" class="btn pri" data-close>完成</button></div>`, (form, close) => {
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

// PDF page count from the file itself (page objects), good enough for the pager; null when unsure.
async function pdfPages(f) {
  if (f.size > 30e6) return null;
  try {
    const t = await (await fetch(fileURL(f, true))).text();
    const n = (t.match(/\/Type\s*\/Page(?![s\w])/g) || []).length;
    return n || null;
  } catch { return null; }
}

export function preview(list, i = 0) {
  $("#pv")?.remove();
  const pv = document.createElement("div");
  pv.id = "pv";
  pv.className = "pv";
  pv.setAttribute("role", "dialog");
  pv.setAttribute("aria-modal", "true");
  document.body.append(pv);
  let zoom = 1, page = 1, pages = null, sideOn = pref("pvSide", "1") === "1", tab = "info";
  const show = () => {
    const f = list[i], x = extOf(f.name), [k] = kindOf(f);
    zoom = 1; page = 1; pages = null;
    pv.setAttribute("aria-label", f.name);
    opened(f);
    const isPdf = k === "pdf", isImg = SHOWS.image.includes(x) || (!SHOWS.video.includes(x) && f.asset && k === "image");
    pv.classList.toggle("noside", !sideOn);
    pv.innerHTML = `<div class="bar"><button class="ib" data-pv="close" aria-label="返回 (Esc)" title="返回 (Esc)">${icon("arrow_back")}</button>${fileIcon(f)}<b class="nm">${esc(f.name)}</b><span class="dim">${fmtBytes(f.size)}</span><span class="grow"></span>
      ${canEdit(f.lib) ? `<button class="btn ton" data-pv="share">${icon("link")}分享連結</button>` : ""}<button class="ib" data-pv="download" title="下載">${icon("download")}</button>
      <button class="ib" data-pv="print" title="列印">${icon("print")}</button><button class="ib ${sideOn ? "on" : ""}" data-pv="side" title="詳細資料">${icon("info", sideOn ? "f acc" : "")}</button><button class="ib" data-pv="more" title="更多" aria-haspopup="menu">${icon("more_vert")}</button></div>
      <div class="stagep" id="pvStage"></div>
      ${list.length > 1 ? `<button class="nav glass prev" data-pv="prev" aria-label="上一個">${icon("chevron_left")}</button><button class="nav glass next" data-pv="next" aria-label="下一個">${icon("chevron_right")}</button>` : ""}
      ${isPdf || isImg ? `<div class="pager glass" id="pvPager"></div>` : ""}
      <aside class="side pvside" id="pvSide"></aside>`;
    const stage = $("#pvStage", pv);
    if (isPdf) stage.innerHTML = `<iframe title="${esc(f.name)}" id="pvFrame"></iframe>`;
    else if (SHOWS.image.includes(x)) stage.innerHTML = `<img id="pvImg" alt="${esc(f.name)}" src="${esc(fileURL(f, true))}">`;
    else if (SHOWS.video.includes(x)) stage.innerHTML = `<video controls autoplay playsinline src="${esc(fileURL(f, true))}" ${f.asset ? `poster="${esc(apiURL(ApiPaths.photoThumb(f.asset)))}"` : ""}></video>`;
    else if (k === "audio") stage.innerHTML = `<div class="pv-card">${icon("graphic_eq", "f big")}<b>${esc(f.name)}</b><audio controls autoplay src="${esc(fileURL(f, true))}"></audio></div>`;
    else if (SHOWS.text.includes(x)) {
      stage.innerHTML = `<pre class="pv-text">載入中…</pre>`;
      const max = 256 * 1024;
      fetch(fileURL(f, true), { headers: { Range: `bytes=0-${max - 1}` } }).then((r) => r.text()).then((t) => {
        if (pv.isConnected && list[i] === f) $("pre", stage).textContent = t + (f.size > max ? "\n\n…只顯示前 256 KB，完整內容請下載。" : "");
      }).catch(() => ($("pre", stage).textContent = "無法載入這個檔案。"));
    } else if (f.asset) stage.innerHTML = `<img id="pvImg" alt="${esc(f.name)}" src="${esc(apiURL(ApiPaths.photoThumb(f.asset)))}">`;
    else stage.innerHTML = `<div class="pv-card">${fileIcon(f)}<b>${esc(f.name)}</b><p class="dim">這種檔案無法在瀏覽器裡預覽。</p><button class="btn pri" data-pv="download">${icon("download")}下載</button></div>`;
    if (isPdf) { pdfPages(f).then((n) => { if (list[i] === f) { pages = n; f.pages = n; pager(); paintSide(); } }); }
    pager();
    paintSide();
    if (st.items.includes(f)) select([key(f)], key(f));
  };
  // PDFs use the browser's viewer with its toolbar hidden; page and zoom go in the URL fragment.
  const pager = () => {
    const f = list[i], el = $("#pvPager", pv);
    if (!el) return;
    const isPdf = kindOf(f)[0] === "pdf";
    if (isPdf) {
      const fr = $("#pvFrame", pv), src = fileURL(f, true) + `#page=${page}&zoom=${Math.round(zoom * 100)}&toolbar=0&navpanes=0`;
      if (fr.dataset.src !== src) { fr.dataset.src = src; fr.src = "about:blank"; setTimeout(() => (fr.src = src)); }
    } else $("#pvImg", pv)?.style.setProperty("transform", `scale(${zoom})`);
    el.innerHTML = (isPdf ? `<button class="ib" data-pv="pgPrev" title="上一頁" ${page <= 1 ? "disabled" : ""}>${icon("remove")}</button><span class="num">${page} / ${pages ?? "?"}</span><button class="ib" data-pv="pgNext" title="下一頁" ${pages && page >= pages ? "disabled" : ""}>${icon("add")}</button><span class="vr"></span>` : "")
      + `<button class="ib" data-pv="zOut" title="縮小">${icon("zoom_out")}</button><button class="num zbtn" data-pv="zReset" title="原始大小">${Math.round(zoom * 100)}%</button><button class="ib" data-pv="zIn" title="放大">${icon("zoom_in")}</button>`;
  };
  const paintSide = async () => {
    const side = $("#pvSide", pv), f = list[i];
    if (!side || !sideOn) return;
    side.innerHTML = `<div class="tabs2"><button class="${tab === "info" ? "on" : ""}" data-tab="info">詳細資料</button><button class="${tab === "act" ? "on" : ""}" data-tab="act">活動</button></div><div class="sb"><p class="dim">載入中…</p></div>`;
    $$("[data-tab]", side).forEach((b) => (b.onclick = () => { tab = b.dataset.tab; paintSide(); }));
    const { kv, hist } = await detailRows(f, { size: false }).catch(() => ({ kv: "", hist: [] }));
    if (list[i] !== f || !side.isConnected) return;
    const sibs = list.filter((x) => x !== f).slice(0, 6);
    $(".sb", side).innerHTML = tab === "act" ? (hist.length ? hist.map((a) => actRow(a, f)).join("") : `<p class="dim">還沒有活動紀錄。</p>`)
      : kv + (sibs.length ? `<div class="lbl">同資料夾</div>${sibs.map((g) => `<button class="mi" data-go="${list.indexOf(g)}">${fileIcon(g)}<span class="n">${esc(g.name)}</span></button>`).join("")}` : "");
    $$("[data-go]", side).forEach((b) => (b.onclick = () => { i = +b.dataset.go; show(); }));
  };
  const close = () => { pv.remove(); removeEventListener("keydown", keys, true); };
  const step = (d) => { i = (i + d + list.length) % list.length; show(); };
  const setZoom = (z) => { zoom = Math.min(4, Math.max(0.25, Math.round(z * 100) / 100)); pager(); };
  const print = () => {
    const f = list[i], fr = $("#pvFrame", pv);
    if (fr) { try { return fr.contentWindow.print(); } catch {} }
    const w = window.open(fileURL(f, true), "_blank");
    w?.addEventListener("load", () => w.print());
  };
  const keys = (ev) => {
    if ($("#dlg").open || $("#menu")) return;
    if (ev.key === "Escape") { ev.stopPropagation(); close(); }
    else if (ev.key === "ArrowLeft") step(-1);
    else if (ev.key === "ArrowRight") step(1);
    else if (ev.key === "+" || ev.key === "=") setZoom(zoom + 0.25);
    else if (ev.key === "-") setZoom(zoom - 0.25);
  };
  pv.onclick = (ev) => {
    const a = ev.target.closest("[data-pv]")?.dataset.pv, f = list[i];
    if (!a && ev.target.id === "pvStage") return close();
    ({
      close, prev: () => step(-1), next: () => step(1), download: () => download([f]), share: () => shareDialog(f), print,
      side: () => { sideOn = !sideOn; setPref("pvSide", sideOn ? "1" : "0"); show(); },
      more: () => menu(ev.target.closest("[data-pv]"), [
        { icon: "open_in_new", label: "在新分頁開啟", run: () => openTab(f) },
        canEdit(f.lib) && st.items.includes(f) && { icon: "drive_file_move", label: "移到…", run: () => { close(); moveDialog([f]); } },
        canEdit(f.lib) && st.items.includes(f) && { icon: "drive_file_rename_outline", label: "重新命名", run: () => { close(); rename(f); } },
        { icon: "push_pin", fill: f.starred, label: f.starred ? "從常用移除" : "加到常用", run: () => star([f], !f.starred) },
        st.at?.kind !== "folder" && { icon: "folder_open", label: "開啟所在位置", run: () => { close(); location.hash = folderHash(f.lib, dirOf(f.path)); } },
        canEdit(f.lib) && st.items.includes(f) && { sep: 1 },
        canEdit(f.lib) && st.items.includes(f) && { icon: "delete", label: "移到垃圾桶", danger: true, run: () => { close(); trash([f]); } },
      ].filter(Boolean)),
      pgPrev: () => { page = Math.max(1, page - 1); pager(); },
      pgNext: () => { page = pages ? Math.min(pages, page + 1) : page + 1; pager(); },
      zIn: () => setZoom(zoom + 0.25), zOut: () => setZoom(zoom - 0.25), zReset: () => setZoom(1),
    })[a]?.();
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
  const here = () => {
    const at = st.at, l = drive.libs.find((x) => x.id === at.lib);
    const name = at.path === "." ? libName(at.lib) : at.path.split("/").pop();
    drop.innerHTML = `<div><div class="big">${icon("cloud_upload")}</div><h2>放開就上傳到「${esc(name)}」</h2><p>${esc([libName(at.lib), ...(at.path === "." ? [] : at.path.split("/"))].join(" / "))}${l?.total ? ` · 剩餘 ${tb(l.free)}` : ""}</p></div>`;
  };
  // Browsers hide file names until the drop, so the chip shows the item types and count only.
  let ghost = null;
  const ghostOff = () => { ghost?.remove(); ghost = null; };
  const ghostOn = (dt) => {
    const items = [...dt.items].filter((i) => i.kind === "file");
    if (!items.length) return;
    const ext = (t) => (t === "application/pdf" ? "pdf" : /^(image|video|audio)\//.test(t) ? { image: "jpg", video: "mp4", audio: "mp3" }[t.split("/")[0]] : "bin");
    const kinds = [...new Set(items.map((i) => ext(i.type)))].slice(0, 2);
    ghost = document.createElement("div");
    ghost.className = "ghost glass follow";
    ghost.innerHTML = kinds.map((x) => fileIcon({ name: "x." + x })).join("") + `<span>${items.length} 個項目</span>`;
    document.body.append(ghost);
  };
  view.ondragenter = (ev) => {
    if (external(ev) && st.at.kind === "folder" && canEdit(st.at.lib)) { if (!depth++) { here(); ghostOn(ev.dataTransfer); } drop.hidden = false; }
  };
  view.ondragleave = (ev) => {
    if (external(ev) && --depth <= 0) { depth = 0; drop.hidden = true; ghostOff(); }
  };
  view.ondragover = (ev) => {
    if (external(ev) && st.at.kind === "folder") {
      ev.preventDefault(); ev.dataTransfer.dropEffect = "copy";
      if (ghost) ghost.style.transform = `translate(${ev.clientX + 16}px, ${ev.clientY + 12}px)`;
      return;
    }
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
    ghostOff();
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

const up = { rows: [], running: 0, open: true, timer: 0, dest: "" };

export function pickUpload(folder) {
  if (st.at?.kind !== "folder" || !view?.isConnected) return toast("請先在「所有檔案」開啟一個資料夾", true);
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
  if (!up.rows.some((r) => r.state === "wait" || r.state === "run")) up.rows = up.rows.filter((r) => r.state === "fail");
  for (const { file, rel } of files) up.rows.push({ file, lib: at.lib, path: join(at.path, rel), replace, state: "wait", sent: 0 });
  up.dest = at.path === "." ? libName(at.lib) : at.path.split("/").pop();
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
    row.t0 = performance.now();
    const xhr = new XMLHttpRequest();
    row.xhr = xhr;
    xhr.open("PUT", apiURL(ApiPaths.fileUpload, { lib: row.lib, path: row.path, ...(row.replace ? { overwrite: 1 } : { rename: 1 }) }));
    xhr.setRequestHeader("Authorization", "Bearer " + session.token);
    xhr.setRequestHeader("X-Mtime", String(row.file.lastModified));
    xhr.upload.onprogress = (e) => { row.sent = e.loaded; paintUploads(); };
    xhr.onloadend = () => {
      up.running--;
      if (xhr.status === 201) { row.state = "done"; row.sent = row.file.size; }
      else if (row.state !== "cancel") { row.state = "fail"; try { row.err = JSON.parse(xhr.responseText).error; } catch { row.err = xhr.status ? `伺服器回應 ${xhr.status}` : "連線中斷"; } }
      clearTimeout(up.timer);
      up.timer = setTimeout(() => {
        drive.recentAt = 0;
        if (st.at?.kind === "folder" && view?.isConnected && up.rows.some((r) => r.state === "done" && r.lib === st.at.lib && dirOf(r.path).startsWith(st.at.path === "." ? "" : st.at.path))) reload();
      }, 400);
      pump();
      paintUploads();
    };
    xhr.send(row.file);
  }
}

const rate = (r) => r.sent / Math.max(0.001, (performance.now() - r.t0) / 1000);
const dur = (s) => (s < 60 ? `${Math.max(1, Math.round(s))} 秒` : s < 3600 ? `${Math.round(s / 60)} 分鐘` : `${(s / 3600).toFixed(1)} 小時`);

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
  const left = up.rows.filter((r) => r.state === "wait" || r.state === "run"), done = up.rows.filter((r) => r.state === "done").length;
  const failed = up.rows.filter((r) => r.state === "fail").length;
  const run = up.rows.filter((r) => r.state === "run"), speed = run.reduce((n, r) => n + rate(r), 0);
  const remain = left.reduce((n, r) => n + r.file.size - r.sent, 0);
  const sub = left.length ? `${done}/${up.rows.length}${speed > 0 ? ` · 約 ${dur(remain / speed)}` : ""}` : failed ? `${failed} 個失敗` : `${done} 個完成`;
  let queue = 0;
  const scrolled = $(".tx-list", el)?.scrollTop ?? 0; // every progress tick redraws the list
  el.innerHTML = `<div class="th"><span class="led ${failed ? "warn" : left.length ? "ok busy2" : "ok"}"></span><b>${left.length ? `上傳到「${esc(up.dest)}」` : `已上傳到「${esc(up.dest)}」`}</b><span class="sub">${sub}</span><span class="grow"></span>
    <button class="ib" data-u="toggle" aria-label="${up.open ? "收合" : "展開"}">${icon(up.open ? "expand_more" : "expand_less")}</button>
    <button class="ib" data-u="close" aria-label="${left.length ? "取消全部" : "關閉"}">${icon("close")}</button></div>
    ${up.open ? `<div class="tx-list">${up.rows.slice(-50).map((r, i) => {
      const pct = r.file.size ? Math.round((r.sent / r.file.size) * 100) : 100;
      const idx = up.rows.length - Math.min(50, up.rows.length) + i;
      const right = r.state === "done" ? icon("check_circle", "f okc") : r.state === "fail" ? `<button class="ib" data-retry="${idx}" title="重試">${icon("refresh")}</button>`
        : `<span class="s">${r.state === "run" ? `${pct}% · ${fmtBytes(rate(r))}/s` : r.state === "cancel" ? "已取消" : "等待中"}</span>`;
      const line = r.state === "run" ? `<div class="m2">${fill(pct / 100, "u")}</div>`
        : `<span class="s wide ${r.state === "fail" ? "bad-t" : ""}">${r.state === "done" ? `已上傳 ${fmtBytes(r.file.size)}` : r.state === "fail" ? esc("失敗：" + r.err) : r.state === "wait" ? `排在第 ${++queue} 個` : "已取消"}</span>`;
      return `<div class="r">${fileIcon({ name: r.path })}<span class="n">${esc(r.path.split("/").pop())}</span>${right}${line}</div>`;
    }).join("")}</div>` : ""}`;
  const list = $(".tx-list", el);
  if (list) list.scrollTop = scrolled;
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
  const [data] = await Promise.all([{
    folder: () => api("GET", ApiPaths.files, null, { lib: at.lib, path: at.path }),
    starred: () => api("GET", ApiPaths.fileStarred),
    recent: () => api("GET", ApiPaths.activityRecent, null, { kind: st.recentKind || "all" }),
    search: () => api("GET", ApiPaths.fileSearch, null, at.lib ? { q: at.q, lib: at.lib } : { q: at.q }).then((r) => ({ ...r, entries: r.entries.filter((e) => inScope(e, at.path)) })),
    trash: () => api("GET", ApiPaths.fileTrash),
  }[at.kind](), at.kind === "folder" ? recentActivity().catch(() => []) : null]);
  if (g !== nav.gen) return;
  st.items = at.kind === "recent" ? collapseUploads(data.entries, libName) :data.entries.filter((e) => !(at.kind === "folder" && e.path === NekoRules.trashDir));
  if (!keepSel) st.sel = new Set();
  else st.sel = new Set([...st.sel].filter((k) => st.items.some((e) => key(e) === k)));
  draw();
  if (data.truncated) toast("結果太多，只列出前面的部分。請用更精確的關鍵字。");
  if (st.pendingOpen) {
    const e = st.items.find((x) => key(x) === st.pendingOpen);
    st.pendingOpen = null;
    if (e) { select([key(e)], key(e)); open(e); }
  }
}

// parts: ["files", lib, ...path] | ["starred"] | ["recent"] | ["search", q, lib?, ...path] | ["trash"]
export async function showDrive(main, parts) {
  view = main;
  view.classList.remove("with-side");
  const [kind, ...rest] = parts;
  if (kind === "files") {
    const lib = rest[0] ?? drive.libs[0]?.id;
    if (!lib) {
      view.innerHTML = `<div class="empty full">${icon("hard_drive")}<h3>還沒有儲存空間</h3><p>${session.me?.isAdmin ? `到<a href="#/admin/storage">管理 › 儲存空間</a>新增伺服器上的資料夾，就能在這裡瀏覽和上傳檔案。` : "請擁有者或管理員在「共用」把你加進他的儲存空間。"}</p></div>`;
      return;
    }
    if (drive.libs.some((l) => l.id === lib)) setPref("lastLib", lib);
    st.at = { kind: "folder", lib, path: rest.length > 1 ? rest.slice(1).join("/") : "." };
    st.view = pref("view", "list");
  } else if (kind === "search") {
    st.at = { kind, q: rest[0] ?? "", lib: rest[1] ?? "", path: rest.slice(2).join("/") };
    st.view = pref("view", "list");
  } else {
    st.at = { kind, q: rest.join("/") };
    st.view = kind === "starred" ? pref("viewStarred", "grid") : kind === "trash" ? "list" : pref("view", "list");
  }
  if (kind !== "files") st.filter = { kind: "", owner: "", days: 0, mine: false };
  st.sort = kind === "files" ? { col: "name", dir: 1 } : null;
  st.anchor = null;
  frame();
  $("#list").innerHTML = `<div class="loading">${icon("progress_activity")}</div>`;
  await load(false);
  if (kind === "starred" && view.isConnected) $("#list").insertAdjacentHTML("beforeend", `<div class="note top">${icon("info", "dim")}<div class="t">在任何檔案或資料夾上按 <span class="key">S</span> 就能加到常用；手機 App 也會同步顯示。</div></div>`);
}

// ---- 共用: 與我共用 and 我分享的連結 ----

export async function sharedWithMe(force) {
  if (force || !drive.shared) drive.shared = (await api("GET", ApiPaths.filesSharedWithMe)).entries;
  return drive.shared;
}

export async function showShares(main, tab = "") {
  view = main;
  st.at = null;
  view.classList.remove("with-side");
  const g = nav.gen;
  let linkFilter = "";
  const paint = async () => {
    const [mine, links] = await Promise.all([sharedWithMe(true), myLinks(true)]);
    if (g !== nav.gen) return;
    const expired = (s) => s.expiresAt && new Date(s.expiresAt) < Date.now();
    const live = links.filter((s) => !expired(s)), dead = links.filter(expired);
    const shownLinks = linkFilter === "live" ? live : linkFilter === "dead" ? dead : links;
    const chips = `<div class="chips"><a class="chip ${tab ? "" : "on"}" href="#/shared">與我共用 ${mine.length}</a><a class="chip ${tab ? "on" : ""}" href="#/shared/links">我分享的連結 ${links.length}</a>
      ${tab ? `<span class="vsep"></span><button class="chip ${linkFilter === "live" ? "on" : ""}" data-lf="live">有效 ${live.length}</button><button class="chip ${linkFilter === "dead" ? "on" : ""}" data-lf="dead">已過期 ${dead.length}</button>` : ""}</div>`;
    const icn = (s) => s.kind === "album" ? `<span class="ft k-album">${icon("photo_album", "f")}</span>` : s.kind === "library" ? `<span class="ft k-folder">${icon("folder_shared", "f")}</span>` : fileIcon(s);
    const linkIcon = (s) => s.file != null ? fileIcon({ name: s.title, dir: !/\.[a-z0-9]+$/i.test(s.file) }) : `<span class="ft k-album">${icon(s.albumId ? "photo_album" : "photo_library", "f")}</span>`;
    const pill = (s) => !s.expiresAt ? `<span class="pill">永不過期</span>` : expired(s) ? `<span class="pill">已過期</span>` : (() => { const d = Math.ceil((new Date(s.expiresAt) - Date.now()) / 864e5); return `<span class="pill ${d <= 3 ? "warn" : "ok"}">剩 ${d} 天</span>`; })();
    const linkUrl = (s) => s.url || location.origin + s.path; // url: the server's public link, so every client copies the same address
    main.innerHTML = `<div class="head"><h1 class="ptitle">共用</h1><span class="grow"></span></div>${chips}<div class="scroll">${!tab
      ? (mine.length ? `<table class="files plain"><thead><tr><th class="c-ic"></th><th>名稱</th><th>分享者</th><th>分享日期</th><th class="r">大小</th><th class="c-act"></th></tr></thead><tbody>
        ${mine.map((s, i) => `<tr data-i="${i}"><td class="c-ic">${icn(s)}</td><td class="c-name"><span class="nm">${esc(s.name)}</span>${s.kind === "album" ? `<span class="badge">相簿</span>` : s.kind === "library" ? `<span class="badge">儲存空間</span>` : ""}</td>
          <td>${who(s.by)}</td><td class="dim num">${fmtTime(s.at)}</td><td class="r num">${s.dir || s.kind !== "item" ? `${s.items ?? 0} 項` : fmtBytes(s.size)}</td><td class="c-act"></td></tr>`).join("")}</tbody></table>`
        : `<div class="empty">${icon("group")}<h3>還沒有人分享東西給你</h3><p>家人把檔案、資料夾、儲存空間或相簿分享給你之後，就會出現在這裡。</p></div>`)
      : (shownLinks.length ? `<table class="files plain"><thead><tr><th class="c-ic"></th><th>項目</th><th>連結</th><th>建立</th><th>期限</th><th class="r">瀏覽</th><th class="c-act"></th></tr></thead><tbody>
        ${shownLinks.map((s) => `<tr data-t="${esc(s.token)}"><td class="c-ic">${linkIcon(s)}</td><td class="c-name"><span class="nm">${esc(s.title)}</span>${s.hasPassword ? icon("lock", "dim lockmark") : ""}${s.file?.startsWith(NekoRules.trashDir + "/") ? `<span class="badge">在垃圾桶</span>` : ""}</td>
          <td class="c-url"><span class="url">${esc(linkUrl(s).replace(/^https?:\/\//, ""))}</span><input class="url sr" readonly value="${esc(linkUrl(s))}" tabindex="-1" aria-hidden="true"></td><td class="dim num">${fmtTime(s.createdAt)}</td><td>${pill(s)}</td><td class="r num">${s.views ?? 0}</td>
          <td class="c-act"><span class="ra on"><button class="ib" data-copy title="複製連結">${icon("content_copy")}</button><button class="ib" data-tune title="設定">${icon("tune")}</button><button class="ib" data-stop title="停用">${icon("link_off")}</button></span></td></tr>`).join("")}</tbody></table>`
        : `<div class="empty">${icon("link")}<h3>${linkFilter ? "沒有符合的連結" : "還沒有分享連結"}</h3><p>在檔案或資料夾上按右鍵選「分享連結」，就能把它傳給沒有帳號的人。</p></div>`)}</div>`;
    $$("[data-lf]", main).forEach((b) => (b.onclick = () => { linkFilter = linkFilter === b.dataset.lf ? "" : b.dataset.lf; paint(); }));
    $$("tr[data-i]", main).forEach((row) => (row.onclick = () => {
      const s = mine[row.dataset.i];
      if (s.kind === "album") location.hash = "#/photos/album/" + encodeURIComponent(s.album);
      else if (s.kind === "library") location.hash = folderHash(s.lib);
      else if (s.dir) location.hash = folderHash(s.lib, s.path);
      else preview([{ ...s, mtime: s.mtime }], 0);
    }));
    $$("tr[data-t]", main).forEach((row) => {
      const s = links.find((x) => x.token === row.dataset.t);
      row.querySelector("[data-copy]").onclick = () => copyText(row.querySelector("input").value, row.querySelector("input"));
      row.querySelector("[data-tune]").onclick = () => (s.file != null ? shareDialog({ lib: s.lib, path: s.file, name: s.title, dir: !/\.[a-z0-9]+$/i.test(s.file) }) : shareDialog(null, { link: s })).then(paint);
      row.querySelector("[data-stop]").onclick = (ev) => busy(ev.currentTarget, async () => {
        await api("DELETE", ApiPaths.shareDelete(s.token));
        linksCache = null;
        toast("已停用連結");
        await paint();
      });
    });
  };
  await paint();
}
