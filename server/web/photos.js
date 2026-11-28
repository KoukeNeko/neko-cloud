// Neko Cloud web Photos: 時間軸 (day / month / year), 相簿, 人物, 地點, 最近刪除, plus search, duplicates,
// share links, the viewer (info panel, faces, mini map, editor), the memory player and upload.
import { $, $$, esc, icon, api, apiURL, session, nav, toast, busy, dialog, sheet, fmtBytes, fmtTime } from "./core.js";
import { ApiPaths, NekoRules } from "./contract.js";
import { drive, menu } from "./drive.js";
import { copyExif } from "./exif.js";

export const photosNav = [
  ["", "photo_library", "時間軸"],
  ["albums", "photo_album", "相簿"],
  ["people", "face", "人物"],
  ["places", "location_on", "地點"],
  ["deleted", "delete", "最近刪除"],
];

// Which sidebar item a #/photos/<sub> page belongs to: the collections live on the 相簿 page.
export const photosNavKey = (sub) => ({ album: "albums", favorites: "albums", videos: "albums", duplicates: "albums", shares: "albums", person: "people", place: "places" })[sub] ?? (photosNav.some((x) => x[0] === sub) ? sub : "");

const pref = (k, d) => { try { return localStorage.getItem("neko." + k) ?? d; } catch { return d; } };
const setPref = (k, v) => { try { localStorage.setItem("neko." + k, v); } catch {} };

const state = {
  favs: new Set(),
  favsLoaded: false,
  selected: new Set(),
  lastClicked: null,
};

// The photo grid shared by 時間軸, a person, an album, search and a place: one per page.
const tl = {
  q: {},          // timeline/months filters (paged from the server) …
  list: null,     // … or a fixed list (album, search)
  assets: [], next: "", loading: false,
  scale: "day", months: [], memories: [],
  mode: "all",    // all | person | album | search | place | deleted
  album: null,
};

const WD = "日一二三四五六";
const pad2 = (n) => String(n).padStart(2, "0");
const thumbURL = (id) => apiURL(ApiPaths.photoThumb(id));
const faceURL = (id) => apiURL(ApiPaths.personFace(id));

async function ensureFavs() {
  if (state.favsLoaded) return;
  try {
    state.favs = new Set((await api("GET", ApiPaths.photosFavorites)) || []);
    state.favsLoaded = true;
  } catch {}
}

function photoLib() {
  return drive.libs.find((l) => l.photos) || drive.libs[0] || null;
}

function ratioOf(a) {
  const r = a.width && a.height ? a.width / a.height : NekoRules.aspectRatioDefault;
  return Math.max(NekoRules.aspectRatioMin, Math.min(NekoRules.aspectRatioMax, r));
}

function fmtDur(ms) {
  if (!ms) return "";
  const s = Math.max(0, Math.round(ms / 1000));
  return `${Math.floor(s / 60)}:${pad2(s % 60)}`;
}

function dayKey(iso) {
  const d = iso ? new Date(iso) : null;
  return d && !isNaN(d) ? `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}` : "";
}

// 「11月26日 週四」, with the year when it isn't this year.
function dayHead(key) {
  if (!key) return "未知日期";
  const [y, m, d] = key.split("-").map(Number);
  const w = WD[new Date(y, m - 1, d).getDay()];
  return `${y === new Date().getFullYear() ? "" : y + "年"}${m}月${d}日 週${w}`;
}

const monthHead = (key) => `${Number(key.slice(0, 4))}年${Number(key.slice(5, 7))}月`;
const hm = (iso) => { const d = new Date(iso); return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`; };

// 「11月24–26日」 for the span of a set of photos.
function spanLabel(list) {
  const ts = list.map((a) => new Date(a.takenAt)).filter((d) => !isNaN(d)).sort((a, b) => a - b);
  if (!ts.length) return "";
  const [a, b] = [ts[0], ts[ts.length - 1]];
  const y = (d) => (d.getFullYear() === new Date().getFullYear() ? "" : d.getFullYear() + "年");
  if (a.toDateString() === b.toDateString()) return `${y(a)}${a.getMonth() + 1}月${a.getDate()}日`;
  if (a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth()) return `${y(a)}${a.getMonth() + 1}月${a.getDate()}–${b.getDate()}日`;
  return `${y(a)}${a.getMonth() + 1}月${a.getDate()}日 – ${y(b)}${b.getMonth() + 1}月${b.getDate()}日`;
}

// The most frequent places among photos, most first.
function topPlaces(list, n = 3) {
  const c = new Map();
  for (const a of list) if (a.place) c.set(a.place, (c.get(a.place) || 0) + 1);
  return [...c].sort((a, b) => b[1] - a[1]).slice(0, n).map((x) => x[0]);
}

const baseName = (p) => String(p || "").split("/").pop() || "photo";
const extOf = (p) => { const n = baseName(p).toLowerCase(), i = n.lastIndexOf("."); return i >= 0 ? n.slice(i) : ""; };
const isRawExt = (p) => [".dng", ".arw", ".cr2", ".cr3", ".nef", ".raf"].includes(extOf(p));
const avatar = (name) => `<span class="ph-av" style="--h:${[...name].reduce((n, c) => n + c.charCodeAt(0), 0) % 360}">${esc(name.slice(0, 1).toUpperCase())}</span>`;

// ---- Upload ----

export function pickPhotoUpload() {
  const lib = photoLib();
  if (!lib) return toast("尚未設定相片儲存空間", true);
  const inp = document.createElement("input");
  inp.type = "file";
  inp.multiple = true;
  inp.accept = "image/*,video/*";
  inp.onchange = () => {
    const files = [...(inp.files || [])];
    if (files.length) uploadPhotoFiles(files);
  };
  inp.click();
}

async function uploadPhotoFiles(files) {
  const lib = photoLib();
  if (!lib) return toast("尚未設定相片儲存空間", true);
  const media = files.filter((f) => {
    const ext = extOf(f.name);
    return NekoRules.imageExtensions.has(ext) || NekoRules.videoExtensions.has(ext) || f.type.startsWith("image/") || f.type.startsWith("video/");
  });
  if (!media.length) return toast("沒有可上傳的相片或影片", true);
  let ok = 0;
  toast(`正在上傳 ${media.length} 個項目…`);
  for (const f of media) {
    try {
      const res = await fetch(apiURL(ApiPaths.fileUpload, { lib: lib.id, path: f.name }), {
        method: "PUT",
        headers: { ...(session.token ? { Authorization: "Bearer " + session.token } : {}), "Content-Type": f.type || "application/octet-stream" },
        body: f,
      });
      if (!res.ok) throw new Error((await res.json().catch(() => null))?.error || `上傳失敗 (${res.status})`);
      ok++;
    } catch (e) {
      toast(`${f.name}：${e.message}`, true);
    }
  }
  if (ok > 0) {
    toast(`已上傳 ${ok} 個項目，正在建立縮圖`);
    dispatchEvent(new HashChangeEvent("hashchange"));
  }
}

function wireDropUpload(view) {
  let depth = 0;
  view.ondragenter = (e) => {
    if (!e.dataTransfer?.types?.includes("Files")) return;
    e.preventDefault();
    if (++depth === 1 && !$(".drop", view)) {
      const d = document.createElement("div");
      d.className = "drop";
      d.innerHTML = `<div>${icon("upload")}<b>放開以上傳相片</b></div>`;
      view.append(d);
    }
  };
  view.ondragover = (e) => { if (e.dataTransfer?.types?.includes("Files")) e.preventDefault(); };
  view.ondragleave = () => { if (--depth <= 0) { depth = 0; $(".drop", view)?.remove(); } };
  view.ondrop = (e) => {
    if (!e.dataTransfer?.types?.includes("Files")) return;
    e.preventDefault();
    depth = 0;
    $(".drop", view)?.remove();
    const files = [...(e.dataTransfer?.files || [])];
    if (files.length) uploadPhotoFiles(files);
  };
}

// ---- Router entry ----

export async function showPhotos(view, parts) {
  const gen = nav.gen;
  state.selected.clear();
  state.lastClicked = null;
  tl.album = null;
  closeOverlays();
  await ensureFavs();
  if (gen !== nav.gen) return;
  view.ondragenter = view.ondragover = view.ondragleave = view.ondrop = null;
  const [sub = "", arg = ""] = parts;
  if (sub === "albums") return renderAlbums(view);
  if (sub === "album" && arg) return renderAlbum(view, arg);
  if (sub === "people") return renderPeople(view);
  if (sub === "person" && arg) return renderPerson(view, arg);
  if (sub === "places") return renderPlaces(view);
  if (sub === "place" && arg) return renderTimeline(view, { mode: "place", title: arg, q: { place: arg }, back: true });
  if (sub === "favorites") return renderTimeline(view, { mode: "fav", title: "我的最愛", q: { fav: "1" }, back: true });
  if (sub === "videos") return renderTimeline(view, { mode: "video", title: "影片", q: { kind: "video" }, back: true });
  if (sub === "search") return renderSearch(view, parts.slice(1).join("/"));
  if (sub === "duplicates") return renderDuplicates(view);
  if (sub === "shares") return renderPhotoShares(view);
  if (sub === "deleted") return renderDeleted(view);
  return renderTimeline(view, { mode: "all", title: "相片", q: {} });
}

function closeOverlays() {
  $$(".ph-overlay").forEach((o) => o._close?.() ?? o.remove());
}

// A page: optional head, the selection bar, the scrolling body and an optional date scrubber.
function pageHTML({ head = "", top = "", scrub = false }) {
  return `${head}<div class="selbar ph-selbar" id="phSel" hidden></div>
    <div class="ph-wrap"><div class="ph-scroll${scrub ? " has-scrub" : ""}" id="phScroll" tabindex="-1">${top}<div id="phBody"><div class="loading">${icon("progress_activity")}</div></div></div>
    ${scrub ? `<div class="ph-scrub" id="phScrub" aria-label="跳到日期"></div>` : ""}</div>`;
}

const headHTML = (title, cnt = "", right = "", back = false) => `<div class="head ph-head" id="phHead">${back ? `<button class="ib" id="phBack" title="返回">${icon("arrow_back")}</button>` : ""}
  <span class="ptitle">${esc(title)}</span><span class="cnt num" id="phCnt">${esc(cnt)}</span><span class="grow"></span>${right}</div>`;

const scaleHTML = () => `<div class="tg ph-scale" id="phScale" role="group" aria-label="時間刻度">${[["year", "年"], ["month", "月"], ["day", "日"]].map(([k, t]) => `<button data-s="${k}" class="${tl.scale === k ? "on" : ""}" aria-pressed="${tl.scale === k}">${t}</button>`).join("")}</div>`;

const countLabel = (months) => {
  const n = months.reduce((s, m) => s + m.count, 0), v = months.reduce((s, m) => s + (m.videos || 0), 0);
  return [n - v ? `${(n - v).toLocaleString()} 張` : "", v ? `${v.toLocaleString()} 部影片` : ""].filter(Boolean).join(" · ");
};

// ---- 時間軸 (and favorites, videos, a place) ----

const tlFilter = { kind: "", fav: false, person: "", personName: "" }; // the 時間軸 filter button, kept while browsing

async function renderTimeline(view, { mode, title, q, back = false }) {
  const gen = nav.gen;
  tl.mode = mode;
  tl.scale = pref("photoScale", "day");
  if (mode === "all") q = { ...q, ...(tlFilter.kind ? { kind: tlFilter.kind } : {}), ...(tlFilter.fav ? { fav: "1" } : {}), ...(tlFilter.person ? { person: tlFilter.person } : {}) };
  const filtered = mode === "all" && (tlFilter.kind || tlFilter.fav || tlFilter.person);
  view.innerHTML = pageHTML({
    head: headHTML(title, "", `${scaleHTML()}
      <button class="ib ${filtered ? "on" : ""}" id="phFilter" title="篩選" aria-haspopup="menu">${icon("filter_list")}</button>
      <button class="btn ton ph-up" id="phUp">${icon("upload")}上傳</button>`, back),
    scrub: true,
  });
  $("#phBack", view)?.addEventListener("click", () => history.back());
  $("#phUp", view).onclick = pickPhotoUpload;
  $("#phFilter", view).onclick = (e) => timelineFilterMenu(e.currentTarget);
  $$("#phScale button", view).forEach((b) => (b.onclick = () => {
    tl.scale = b.dataset.s;
    setPref("photoScale", tl.scale);
    $$("#phScale button", view).forEach((x) => { x.classList.toggle("on", x === b); x.ariaPressed = x === b; });
    tlRender(view);
  }));
  wireDropUpload(view);
  await tlStart(view, { q, memories: mode === "all" && !filtered });
  if (gen !== nav.gen) return;
  $("#phCnt", view).textContent = countLabel(tl.months);
}

async function timelineFilterMenu(at) {
  const people = (await api("GET", ApiPaths.people).catch(() => ({ people: [] }))).people.filter((p) => p.name && !p.hidden).slice(0, 8);
  const go = (patch) => { Object.assign(tlFilter, patch); dispatchEvent(new HashChangeEvent("hashchange")); };
  menu(at, [
    { icon: tlFilter.kind === "" ? "check" : "photo_library", label: "相片和影片", run: () => go({ kind: "" }) },
    { icon: tlFilter.kind === "image" ? "check" : "image", label: "只看相片", run: () => go({ kind: "image" }) },
    { icon: tlFilter.kind === "video" ? "check" : "movie", label: "只看影片", run: () => go({ kind: "video" }) },
    { icon: tlFilter.fav ? "check" : "favorite", label: "只看我的最愛", run: () => go({ fav: !tlFilter.fav }) },
    ...people.map((p) => ({ icon: tlFilter.person === p.id ? "check" : "face", label: `有 ${p.name} 的相片`, run: () => go(tlFilter.person === p.id ? { person: "", personName: "" } : { person: p.id, personName: p.name }) })),
    ...(tlFilter.kind || tlFilter.fav || tlFilter.person ? [{ icon: "filter_list_off", label: "清除篩選", danger: true, run: () => go({ kind: "", fav: false, person: "", personName: "" }) }] : []),
  ]);
}

// tlStart loads the first page (or takes a fixed list) and draws it.
async function tlStart(view, { q = {}, list = null, memories = false }) {
  const gen = nav.gen;
  Object.assign(tl, { q, list, assets: list || [], next: "", loading: false, months: [], memories: [], years: null });
  try {
    if (!list) {
      const [page, months, mem] = await Promise.all([
        api("GET", ApiPaths.photosTimeline, null, { ...q, limit: 200 }),
        api("GET", ApiPaths.photosMonths, null, q).catch(() => []),
        memories ? api("GET", ApiPaths.photosMemories).catch(() => []) : [],
      ]);
      if (gen !== nav.gen) return;
      tl.assets = page.assets || [];
      tl.next = page.next || "";
      tl.months = months || [];
      tl.memories = mem || [];
    }
  } catch (e) {
    if (gen === nav.gen) $("#phBody", view).innerHTML = `<div class="empty">${icon("error")}<h3>無法載入相片</h3><p>${esc(e.message)}</p></div>`;
    return;
  }
  tlRender(view);
  const scroll = $("#phScroll", view);
  scroll.onscroll = () => {
    if (tl.scale !== "year" && tl.next && !tl.loading && scroll.scrollTop + scroll.clientHeight > scroll.scrollHeight - 600) tlMore(view);
    syncScrub(view);
  };
}

async function tlMore(view) {
  if (!tl.next || tl.loading) return;
  const gen = nav.gen;
  tl.loading = true;
  try {
    const page = await api("GET", ApiPaths.photosTimeline, null, { ...tl.q, limit: 200, cursor: tl.next });
    if (gen !== nav.gen) return;
    tl.assets = tl.assets.concat(page.assets || []);
    tl.next = page.next || "";
    const top = $("#phScroll", view).scrollTop;
    tlRender(view);
    $("#phScroll", view).scrollTop = top;
  } catch (e) {
    toast(e.message, true);
  } finally {
    tl.loading = false;
  }
}

// Jump: start the list at a month or year (the scrubber, a year card).
async function tlJump(view, cursor) {
  const gen = nav.gen;
  const page = await api("GET", ApiPaths.photosTimeline, null, { ...tl.q, limit: 200, cursor });
  if (gen !== nav.gen) return;
  tl.assets = page.assets || [];
  tl.next = page.next || "";
  tlRender(view);
  $("#phScroll", view).scrollTop = 0;
}

const badgeHTML = (a) => a.kind === "video" ? `<span class="badge2">${icon("play_circle", "f")}${esc(fmtDur(a.durationMs))}</span>`
  : a.motion ? `<span class="badge2" title="動態相片">${icon("motion_photos_on")}</span>`
  : isRawExt(a.path) ? `<span class="badge2">RAW</span>` : "";

function tileHTML(a) {
  const r = ratioOf(a).toFixed(3);
  return `<div class="p ${state.selected.has(a.id) ? "sel" : ""}" data-id="${esc(a.id)}" style="flex:${r} 1 calc(var(--jh) * ${r})">
    <button class="pcb" data-chk aria-label="選取">${icon("check")}</button>
    ${a.thumbReady ? `<img src="${esc(thumbURL(a.id))}" alt="" loading="lazy" decoding="async">` : `<div class="ph-ph">${icon(a.kind === "video" ? "movie" : "image")}</div>`}
    ${badgeHTML(a)}${state.favs.has(a.id) ? `<span class="i f fav" aria-label="我的最愛">favorite</span>` : ""}</div>`;
}

const groupBy = (list, key) => {
  const m = new Map();
  for (const a of list) { const k = key(a); if (!m.has(k)) m.set(k, []); m.get(k).push(a); }
  return m;
};

function emptyHTML() {
  const map = {
    fav: ["favorite", "還沒有我的最愛", "在相片上按愛心，就會收在這裡。"],
    video: ["movie", "沒有影片", ""],
    album: ["photo_album", "這本相簿還沒有相片", "按「新增相片」從時間軸挑選。"],
    search: ["search_off", "找不到相符的相片", "換個說法試試，例如地點、人名或「海邊」「貓」。"],
    person: ["face", "沒有符合的相片", ""],
  };
  const [ic, h, p] = map[tl.mode] || ["photo_library", "還沒有相片", "把相片拖進來，或按「上傳」。"];
  return `<div class="empty">${icon(ic)}<h3>${h}</h3>${p ? `<p>${p}</p>` : ""}</div>`;
}

function tlRender(view) {
  const body = $("#phBody", view);
  if (!body) return;
  const scale = ["all", "fav", "video", "place"].includes(tl.mode) ? tl.scale : "day";
  if (scale === "year" && !tl.years) {
    // Year cards come from their own summary; fetched the first time the year scale is shown.
    const gen = nav.gen;
    api("GET", ApiPaths.photosMonths, null, { ...tl.q, by: "year" }).catch(() => []).then((ys) => {
      if (gen !== nav.gen) return;
      tl.years = ys || [];
      if (tl.scale === "year") tlRender(view);
    });
  }
  let html = "";
  if (!tl.assets.length && scale !== "year") html = emptyHTML();
  else if (scale === "year") html = yearHTML();
  else if (scale === "month") {
    const info = new Map(tl.months.map((m) => [m.month, m]));
    for (const [k, items] of groupBy(tl.assets, (a) => dayKey(a.takenAt).slice(0, 7))) {
      const m = info.get(k), places = m?.places?.length ? m.places : topPlaces(items);
      html += `<div class="ph-month" data-key="${esc(k)}"><button class="mhead" data-month="${esc(k)}"><b>${k ? monthHead(k) : "未知日期"}</b><small>${esc([places.join("、"), `${(m?.count ?? items.length).toLocaleString()} 項`].filter(Boolean).join(" · "))}</small></button>
        <div class="mgrid">${items.map((a) => `<button class="mt ${state.selected.has(a.id) ? "sel" : ""}" data-id="${esc(a.id)}">${a.thumbReady ? `<img src="${esc(thumbURL(a.id))}" alt="" loading="lazy">` : ""}${a.kind === "video" ? `<span class="badge2">${icon("play_circle", "f")}</span>` : ""}</button>`).join("")}</div></div>`;
    }
  } else {
    if (tl.memories.length) html += memoriesHTML();
    for (const [k, items] of groupBy(tl.assets, (a) => dayKey(a.takenAt))) {
      const all = items.every((a) => state.selected.has(a.id));
      const place = topPlaces(items, 1)[0];
      html += `<section class="ph-day" data-key="${esc(k)}"><h4><button class="dayck ${all ? "on" : ""}" data-day="${esc(k)}" aria-label="選取這一天">${icon("check")}</button>${esc(dayHead(k))}<small>${esc([place, `${items.length} 項`].filter(Boolean).join(" · "))}</small></h4>
        <div class="jrow">${items.map((a) => tileHTML(a)).join("")}</div></section>`;
    }
  }
  if (tl.next && scale !== "year") html += `<div class="ph-more"><button class="btn ton sm" id="phMore">載入更多</button></div>`;
  body.innerHTML = html;
  $("#phScroll", view).classList.toggle("ph-selecting", state.selected.size > 0);
  $("#phMore", body)?.addEventListener("click", () => tlMore(view));
  wireGrid(view, body);
  renderScrub(view);
  renderSelbar(view);
}

function memoriesHTML() {
  return `<div class="ph-mems">${tl.memories.map((m, i) => {
    const cov = m.assets?.find((a) => a.thumbReady);
    return `<button class="ph-mem" data-mem="${i}">${cov ? `<img src="${esc(thumbURL(cov.id))}" alt="" loading="lazy">` : ""}<span class="mk">${esc(m.subtitle || "")}</span><span class="mt">${esc(m.title)}</span></button>`;
  }).join("")}</div>`;
}

function yearHTML() {
  if (!tl.years) return `<div class="loading">${icon("progress_activity")}</div>`;
  if (!tl.years.length) return emptyHTML();
  return `<div class="ygrid">${tl.years.map((y) => `<button class="ycard" data-year="${esc(y.month)}" data-cursor="${esc(y.cursor)}">
    <div class="mos n${Math.min(3, y.covers.length)}">${y.covers.map((id) => `<img src="${esc(thumbURL(id))}" alt="" loading="lazy">`).join("") || icon("photo_library")}</div>
    <div class="t"><b>${esc(y.month)}</b><small>${esc([`${y.count.toLocaleString()} 張`, y.places.join("、")].filter(Boolean).join(" · "))}</small></div></button>`).join("")}</div>`;
}

// Clicks on tiles, checkboxes, day checkboxes, month heads, year cards and memories.
function wireGrid(view, body) {
  $$("[data-mem]", body).forEach((b) => (b.onclick = () => playStories(tl.memories.map(memoryStory), Number(b.dataset.mem))));
  $$("[data-day]", body).forEach((b) => (b.onclick = () => {
    const ids = tl.assets.filter((a) => dayKey(a.takenAt) === b.dataset.day).map((a) => a.id);
    const allIn = ids.every((id) => state.selected.has(id));
    ids.forEach((id) => (allIn ? state.selected.delete(id) : state.selected.add(id)));
    syncSelection(view);
  }));
  $$("[data-month]", body).forEach((b) => (b.onclick = () => {
    const m = tl.months.find((x) => x.month === b.dataset.month);
    tl.scale = "day";
    setPref("photoScale", "day");
    $$("#phScale button", view).forEach((x) => x.classList.toggle("on", x.dataset.s === "day"));
    if (m) tlJump(view, m.cursor); else tlRender(view);
  }));
  $$("[data-year]", body).forEach((b) => (b.onclick = () => {
    tl.scale = "month";
    setPref("photoScale", "month");
    $$("#phScale button", view).forEach((x) => x.classList.toggle("on", x.dataset.s === "month"));
    tlJump(view, b.dataset.cursor);
  }));
  $$("[data-id]", body).forEach((el) => {
    const id = el.dataset.id;
    el.querySelector("[data-chk]")?.addEventListener("click", (e) => {
      e.stopPropagation();
      toggleSelect(id, e.shiftKey);
      syncSelection(view);
    });
    el.onclick = (e) => {
      if (state.selected.size > 0 || e.shiftKey || e.ctrlKey || e.metaKey) {
        toggleSelect(id, e.shiftKey);
        return syncSelection(view);
      }
      const idx = tl.assets.findIndex((a) => a.id === id);
      if (idx >= 0) openViewer(tl.assets, idx, { onChange: () => (tl.mode === "deleted" ? renderDeletedGrid(view) : tlRender(view)), deleted: tl.mode === "deleted" });
    };
  });
}

// ---- right-edge date scrubber ----

function renderScrub(view) {
  const box = $("#phScrub", view);
  if (!box) return;
  const ms = tl.months;
  if (!ms.length || (tl.scale === "year" && !tl.years)) { box.innerHTML = ""; return; }
  const newest = ms[0].month.slice(0, 4);
  let marks = [];
  for (const m of ms) {
    const y = m.month.slice(0, 4);
    if (y === newest) marks.push({ key: m.month, label: `${Number(m.month.slice(5))}月`, cursor: m.cursor });
    else if (!marks.some((x) => x.key === y)) marks.push({ key: y, label: y, cursor: m.cursor });
  }
  // A long library keeps every few years so the labels stay readable; the newest and oldest always show.
  const MAX = 12;
  if (marks.length > MAX) marks = marks.filter((_, i) => i === marks.length - 1 || i % Math.ceil(marks.length / MAX) === 0);
  box.innerHTML = marks.map((x) => `<button data-k="${esc(x.key)}" data-c="${esc(x.cursor)}">${esc(x.label)}</button>`).join("");
  $$("button", box).forEach((b) => (b.onclick = () => {
    if (tl.scale === "year") return $(`[data-year="${CSS.escape(b.dataset.k.slice(0, 4))}"]`, view)?.scrollIntoView({ behavior: "smooth", block: "start" });
    const k = b.dataset.k;
    const sec = $$("[data-key]", view).find((s) => s.dataset.key.startsWith(k));
    if (sec) sec.scrollIntoView({ block: "start" }); else tlJump(view, b.dataset.c);
  }));
  syncScrub(view);
}

// Highlights the scrubber mark of the first group in view.
function syncScrub(view) {
  const box = $("#phScrub", view), scroll = $("#phScroll", view);
  if (!box?.children.length || !scroll) return;
  const top = scroll.getBoundingClientRect().top;
  const sec = $$("[data-key]", scroll).find((s) => s.getBoundingClientRect().bottom > top + 8);
  const k = sec?.dataset.key || "";
  let on = null;
  for (const b of box.children) if (k.startsWith(b.dataset.k) && (!on || b.dataset.k.length > on.dataset.k.length)) on = b;
  for (const b of box.children) b.classList.toggle("on", b === on);
}

// ---- selection ----

function toggleSelect(id, shift) {
  if (shift && state.lastClicked) {
    const i1 = tl.assets.findIndex((a) => a.id === state.lastClicked), i2 = tl.assets.findIndex((a) => a.id === id);
    if (i1 >= 0 && i2 >= 0) {
      for (let i = Math.min(i1, i2); i <= Math.max(i1, i2); i++) state.selected.add(tl.assets[i].id);
      state.lastClicked = id;
      return;
    }
  }
  if (state.selected.has(id)) state.selected.delete(id); else state.selected.add(id);
  state.lastClicked = id;
}

function syncSelection(view) {
  const scroll = $("#phScroll", view);
  if (scroll) {
    scroll.classList.toggle("ph-selecting", state.selected.size > 0);
    $$("[data-id]", scroll).forEach((el) => el.classList.toggle("sel", state.selected.has(el.dataset.id)));
    $$("[data-day]", scroll).forEach((b) => {
      const ids = tl.assets.filter((a) => dayKey(a.takenAt) === b.dataset.day);
      b.classList.toggle("on", ids.length > 0 && ids.every((a) => state.selected.has(a.id)));
    });
  }
  renderSelbar(view);
}

const clearSel = (view) => { state.selected.clear(); syncSelection(view); };

// After photos leave the list (deleted, restored, removed from the album).
function dropAssets(view, ids) {
  const gone = new Set(ids);
  tl.assets = tl.assets.filter((a) => !gone.has(a.id));
  if (tl.list) tl.list = tl.list.filter((a) => !gone.has(a.id));
  ids.forEach((id) => state.selected.delete(id));
  if (tl.mode === "deleted") renderDeletedGrid(view); else tlRender(view);
}

function downloadAssets(list) {
  const lib = list[0]?.libraryId;
  const a = document.createElement("a");
  a.download = "";
  // One photo downloads as is; several from one library come as one zip.
  if (list.length > 1 && list.every((x) => x.libraryId === lib)) a.href = apiURL(ApiPaths.fileZip, { lib, path: list.map((x) => x.path) });
  else if (list.length === 1) a.href = apiURL(ApiPaths.photoOriginal(list[0].id));
  else return list.forEach((x) => downloadAssets([x]));
  document.body.append(a);
  a.click();
  a.remove();
}

function renderSelbar(view) {
  const bar = $("#phSel", view);
  if (!bar) return;
  const n = state.selected.size;
  bar.hidden = n === 0;
  view.classList.toggle("ph-sel-on", n > 0);
  if (!n) return;
  const ids = [...state.selected];
  const items = () => tl.assets.filter((a) => state.selected.has(a.id));
  if (tl.mode === "deleted") {
    bar.innerHTML = `<button class="ib" id="selClr" title="取消選取">${icon("close")}</button><span class="cnt">已選取 ${n} 項</span>
      <button class="act hl" id="selRestore">${icon("restore")}還原</button>
      <button class="act" id="selPerm">${icon("delete_forever")}永久刪除</button><span class="sz">還原後回到原本的資料夾</span>`;
    $("#selClr", bar).onclick = () => clearSel(view);
    $("#selRestore", bar).onclick = (e) => busy(e.currentTarget, async () => {
      const done = [];
      try { for (const id of ids) { await api("POST", ApiPaths.photoRestore(id)); done.push(id); } } finally {
        if (done.length) { toast(`已還原 ${done.length} 項`); dropAssets(view, done); }
      }
    });
    $("#selPerm", bar).onclick = async (e) => {
      if (!(await dialog({ title: `永久刪除 ${n} 個項目？`, text: "檔案會從 NAS 移除，無法復原。", ok: "永久刪除", danger: true }))) return;
      busy(e.currentTarget, async () => {
        const done = [];
        try { for (const id of ids) { await api("DELETE", ApiPaths.photoDelete(id), null, { permanent: "1" }); done.push(id); } } finally {
          if (done.length) { toast(`已永久刪除 ${done.length} 項`); dropAssets(view, done); }
        }
      });
    };
    return;
  }
  const allFav = ids.every((id) => state.favs.has(id));
  bar.innerHTML = `<button class="ib" id="selClr" title="取消選取">${icon("close")}</button><span class="cnt">已選取 ${n} 項</span>
    <button class="act hl" id="selAlb">${icon("add_photo_alternate")}加到相簿</button>
    <button class="act" id="selShare">${icon("share")}分享</button>
    <button class="act" id="selDl">${icon("download")}下載</button>
    <button class="act" id="selFav">${icon("favorite", allFav ? "f" : "")}${allFav ? "取消最愛" : "我的最愛"}</button>
    ${tl.album && !tl.album.mine ? "" : `<button class="act" id="selDel">${icon("delete")}刪除</button>`}
    <button class="ib" id="selMore" title="更多" aria-haspopup="menu">${icon("more_horiz")}</button>
    <span class="sz">按住 Shift 點選可選一段</span>`;
  $("#selClr", bar).onclick = () => clearSel(view);
  $("#selAlb", bar).onclick = () => addToAlbumDialog(ids, () => clearSel(view));
  $("#selShare", bar).onclick = () => createShareDialog({ ids, title: `${n} 張相片` });
  $("#selDl", bar).onclick = () => downloadAssets(items());
  $("#selFav", bar).onclick = (e) => busy(e.currentTarget, async () => {
    for (const id of ids) {
      await api(allFav ? "DELETE" : "PUT", allFav ? ApiPaths.photoFavoriteDelete(id) : ApiPaths.photoFavoritePut(id));
      if (allFav) state.favs.delete(id); else state.favs.add(id);
    }
    toast(allFav ? "已從我的最愛移除" : `已加到我的最愛（${n} 項）`);
    state.selected.clear();
    if (tl.mode === "fav" && allFav) dropAssets(view, ids); else tlRender(view);
  });
  $("#selDel", bar)?.addEventListener("click", (e) => busy(e.currentTarget, async () => {
    const done = [];
    try { for (const id of ids) { await api("DELETE", ApiPaths.photoDelete(id)); done.push(id); } } finally {
      if (!done.length) return;
      dropAssets(view, done);
      toast(`已移到最近刪除（${done.length} 項）`, false, {
        label: "復原",
        run: async () => {
          for (const id of done) await api("POST", ApiPaths.photoRestore(id)).catch(() => {});
          dispatchEvent(new HashChangeEvent("hashchange"));
        },
      });
    }
  }));
  $("#selMore", bar).onclick = (e) => menu(e.currentTarget, [
    { icon: "select_all", label: "全選已載入的項目", run: () => { tl.assets.forEach((a) => state.selected.add(a.id)); syncSelection(view); } },
    ...(tl.album?.mine ? [{ icon: "remove_circle_outline", label: "從相簿移除", run: () => busy(null, async () => {
      for (const id of ids) await api("DELETE", ApiPaths.albumRemoveAsset(tl.album.id, id));
      toast(`已從「${tl.album.name}」移除 ${n} 項`);
      dropAssets(view, ids);
    }) }] : []),
    { icon: "photo_album", label: "用這些建立相簿", run: () => createAlbumWith(ids) },
  ]);
}

// ---- 加到相簿 ----

// overlay opens a modal layer of its own (the shared <dialog> is a plain form sheet). Esc and the scrim close it.
function overlay(html, cls = "") {
  const o = document.createElement("div");
  o.className = "ph-overlay " + cls;
  o.innerHTML = html;
  const prev = document.activeElement;
  const onKey = (e) => {
    if (e.key !== "Escape" || $("#dlg").open || o !== $$(".ph-overlay").pop()) return;
    e.stopPropagation();
    e.preventDefault(); // else this same Escape cancels the confirmation dialog it opens
    (o._mayClose?.() ?? Promise.resolve(true)).then((ok) => ok && o._close());
  };
  o._close = () => { removeEventListener("keydown", onKey, true); o.remove(); o.onclose?.(); prev?.focus?.(); };
  addEventListener("keydown", onKey, true);
  document.body.append(o);
  return o;
}

async function createAlbumWith(ids, name) {
  if (!name) {
    const r = await dialog({ title: "新相簿", fields: [{ label: "相簿名稱", name: "name" }], ok: ids.length ? `建立並加入 ${ids.length} 項` : "建立" });
    if (!r) return null;
    name = r.name;
  }
  const created = await api("POST", ApiPaths.albumCreate, { name });
  if (ids.length) await api("POST", ApiPaths.albumAddAssets(created.id), { ids });
  toast(`已建立「${name}」`, false, { label: "查看", run: () => (location.hash = "#/photos/album/" + encodeURIComponent(created.id)) });
  return created;
}

async function addToAlbumDialog(ids, done = () => {}) {
  const list = await api("GET", ApiPaths.albums).catch(() => []);
  let pick = null;
  const o = overlay(`<div class="ph-scrim"><div class="ph-dialog glass" role="dialog" aria-modal="true" aria-labelledby="aaT" style="width:600px">
    <h2 id="aaT">加到相簿</h2><p class="lead">已選取 ${ids.length} 項</p>
    <label class="ph-field">${icon("search")}<input id="aaQ" placeholder="搜尋相簿" autocomplete="off"></label>
    <div class="albl" id="aaList"></div>
    <div class="foot"><span class="dim" style="font-size:13px">已在相簿裡的會略過</span><span class="grow"></span>
      <button class="btn out" id="aaNo">取消</button><button class="btn pri" id="aaGo" disabled>加到相簿</button></div></div></div>`);
  const draw = () => {
    const q = $("#aaQ", o).value.trim().toLowerCase();
    $("#aaList", o).innerHTML = `<button class="nwt" id="aaNew"><span class="nw">${icon("add")}</span><b>新相簿</b><small>用這 ${ids.length} 項建立</small></button>
      ${list.filter((a) => !q || a.name.toLowerCase().includes(q)).map((a) => `<button data-a="${esc(a.id)}" class="${pick === a.id ? "on" : ""}">
        ${a.coverId ? `<img src="${esc(thumbURL(a.coverId))}" alt="">` : `<span class="nw">${icon("photo_album")}</span>`}
        <b>${esc(a.name)}</b><small>${a.count} 個項目${a.members?.length ? ` · 與 ${esc((a.mine ? a.members : [a.owner]).join("、"))} 共用` : ""}</small></button>`).join("")}`;
    $("#aaNew", o).onclick = async () => {
      const created = await createAlbumWith(ids).catch((e) => toast(e.message, true));
      if (created) { o._close(); done(); }
    };
    $$("[data-a]", o).forEach((b) => (b.onclick = () => { pick = b.dataset.a; draw(); }));
    $$("[data-a]", o).forEach((b) => (b.ondblclick = () => $("#aaGo", o).click()));
    const al = list.find((a) => a.id === pick);
    $("#aaGo", o).disabled = !al;
    $("#aaGo", o).textContent = al ? `加到「${al.name}」` : "加到相簿";
  };
  draw();
  $("#aaQ", o).oninput = draw;
  $("#aaQ", o).focus();
  $("#aaNo", o).onclick = () => o._close();
  $(".ph-scrim", o).onclick = (e) => { if (e.target === e.currentTarget) o._close(); };
  $("#aaGo", o).onclick = (e) => busy(e.currentTarget, async () => {
    const al = list.find((a) => a.id === pick);
    await api("POST", ApiPaths.albumAddAssets(al.id), { ids });
    toast(`已加到「${al.name}」`, false, { label: "查看", run: () => (location.hash = "#/photos/album/" + encodeURIComponent(al.id)) });
    o._close();
    done();
  });
}

// pickPhotos lets you choose photos from the timeline; resolves with their ids, or null.
function pickPhotos(title, ok = "加入") {
  return new Promise((resolve) => {
    const chosen = new Set();
    let assets = [], next = "", loading = false;
    const o = overlay(`<div class="ph-scrim"><div class="ph-dialog glass ph-picker" role="dialog" aria-modal="true" aria-labelledby="pkT">
      <h2 id="pkT">${esc(title)}</h2><p class="lead" id="pkN">點選要加入的相片</p>
      <div class="ph-pick" id="pkGrid"><div class="loading">${icon("progress_activity")}</div></div>
      <div class="foot"><span class="grow"></span><button class="btn out" id="pkNo">取消</button><button class="btn pri" id="pkGo" disabled>${esc(ok)}</button></div></div></div>`);
    o.onclose = () => resolve(null);
    const grid = $("#pkGrid", o);
    const draw = () => {
      grid.innerHTML = assets.map((a) => `<button class="pk ${chosen.has(a.id) ? "sel" : ""}" data-id="${esc(a.id)}">${a.thumbReady ? `<img src="${esc(thumbURL(a.id))}" alt="" loading="lazy">` : ""}<span class="pcb">${icon("check")}</span></button>`).join("");
      $$("[data-id]", grid).forEach((b) => (b.onclick = () => {
        chosen.has(b.dataset.id) ? chosen.delete(b.dataset.id) : chosen.add(b.dataset.id);
        b.classList.toggle("sel");
        $("#pkN", o).textContent = chosen.size ? `已選取 ${chosen.size} 項` : "點選要加入的相片";
        $("#pkGo", o).disabled = !chosen.size;
      }));
    };
    const more = async () => {
      if (loading || (assets.length && !next)) return;
      loading = true;
      const page = await api("GET", ApiPaths.photosTimeline, null, { limit: 200, ...(next ? { cursor: next } : {}) }).catch(() => ({ assets: [] }));
      assets = assets.concat(page.assets || []);
      next = page.next || "";
      loading = false;
      const top = grid.scrollTop;
      draw();
      grid.scrollTop = top;
    };
    grid.onscroll = () => { if (grid.scrollTop + grid.clientHeight > grid.scrollHeight - 300) more(); };
    more();
    $("#pkNo", o).onclick = () => o._close();
    $("#pkGo", o).onclick = () => { o.onclose = null; o._close(); resolve([...chosen]); };
  });
}

// ---- 相簿 ----

async function renderAlbums(view) {
  const gen = nav.gen;
  view.innerHTML = pageHTML({ head: headHTML("相簿", "", `<button class="btn ton" id="newAlb">${icon("add")}新相簿</button>`) });
  const newAlbum = async () => {
    const created = await createAlbumWith([]).catch((e) => toast(e.message, true));
    if (!created) return;
    location.hash = "#/photos/album/" + encodeURIComponent(created.id);
  };
  $("#newAlb", view).onclick = newAlbum;
  const [list, col] = await Promise.all([api("GET", ApiPaths.albums), api("GET", ApiPaths.photosCollections).catch(() => null)]);
  if (gen !== nav.gen) return;
  const sort = pref("albumSort", "updated");
  const sorted = [...list].sort((a, b) => sort === "name" ? a.name.localeCompare(b.name, "zh-Hant") : sort === "count" ? b.count - a.count : new Date(b.updatedAt) - new Date(a.updatedAt));
  const recent = list.filter((a) => a.coverId).slice(0, 3); // the server lists the most recently changed first
  const shareWith = (a) => (a.mine ? a.members : [a.owner]);
  const span = (a) => (a.from ? spanLabel([{ takenAt: a.from }, { takenAt: a.to }]) : "");
  const spots = col?.places?.spots || [];
  const dots = () => {
    if (!spots.length) return "";
    const lats = spots.map((s) => s[0]), lons = spots.map((s) => s[1]);
    const [la0, la1, lo0, lo1] = [Math.min(...lats), Math.max(...lats), Math.min(...lons), Math.max(...lons)];
    const max = Math.max(...spots.map((s) => s[2]));
    return spots.slice(0, 40).map(([la, lo, n]) => `<i style="left:${12 + 76 * ((lo - lo0) / (lo1 - lo0 || 1))}%;top:${14 + 62 * (1 - (la - la0) / (la1 - la0 || 1))}%;--s:${6 + Math.round(12 * Math.sqrt(n / max))}px"></i>`).join("");
  };
  const tile = (href, bg, blob, color, label, n, extra = "") => `<a class="stile ${bg ? "" : "plain"}" href="${href}">${bg ? `<img class="bg" src="${esc(thumbURL(bg))}" alt="">` : ""}${extra}
    <span class="lbl2"><span class="blob" style="background:${color}">${icon(blob, "f")}</span><b>${label}</b><small class="num">${(n ?? 0).toLocaleString()}</small></span></a>`;
  $("#phBody", view).innerHTML = `
    ${recent.length ? `<div class="hero" id="albHero">${recent.map((a, i) => `<a class="slide ${i ? "" : "on"}" href="#/photos/album/${encodeURIComponent(a.id)}">
      <img src="${esc(thumbURL(a.coverId))}" alt=""><span class="cap"><span><p>最近更新</p><h2>${esc(a.name)}</h2>
      <p>${esc([`${a.count} 個項目`, span(a), shareWith(a).length ? `與 ${shareWith(a).join("、")} 共用` : ""].filter(Boolean).join(" · "))}</p></span></span></a>`).join("")}
      ${recent.length > 1 ? `<div class="dots">${recent.map((_, i) => `<button class="${i ? "" : "on"}" data-dot="${i}" aria-label="第 ${i + 1} 本"></button>`).join("")}</div>` : ""}</div>` : ""}
    <div class="smart">
      ${tile("#/photos/favorites", col?.favorites?.coverId, "favorite", "#E8A33A", "我的最愛", col?.favorites?.count)}
      ${tile("#/photos/videos", col?.videos?.coverId, "play_circle", "#8E6CEF", "影片", col?.videos?.count)}
      ${tile("#/photos/people", null, "face", "#3C8DD9", "人物和寵物", col?.people?.count, `<span class="faces">${(col?.people?.faces || []).map((id) => `<img src="${esc(faceURL(id))}" alt="">`).join("")}</span>`)}
      ${tile("#/photos/places", null, "location_on", "#34A36B", "地點", col?.places?.count, `<span class="dmap">${dots()}</span>`)}
    </div>
    <div class="tools"><a class="chip" href="#/photos/shares">${icon("link")}分享連結</a><a class="chip" href="#/photos/duplicates">${icon("content_copy")}重複項目</a><a class="chip" href="#/photos/deleted">${icon("delete")}最近刪除</a></div>
    <div class="secrow"><h3>我的相簿</h3><button class="chip" id="albSort" aria-haspopup="menu">${{ updated: "最近更新", name: "名稱", count: "項目數" }[sort]}${icon("arrow_drop_down")}</button></div>
    <div class="agrid"><button class="alb add" id="albAdd"><span class="cv">${icon("add")}</span><b>新相簿</b><small>從相片挑選</small></button>
      ${sorted.map((a) => `<a class="alb" href="#/photos/album/${encodeURIComponent(a.id)}"><span class="cv">${a.coverId ? `<img src="${esc(thumbURL(a.coverId))}" alt="" loading="lazy">` : icon("photo_album")}</span>
        <b>${esc(a.name)}</b><small>${a.count.toLocaleString()} 個項目${shareWith(a).length ? ` · ${a.mine ? "共用" : `${esc(a.owner)} 的相簿`}` : ""}</small></a>`).join("")}</div>`;
  $("#albAdd", view).onclick = async () => {
    const ids = await pickPhotos("新相簿：挑選相片", "下一步");
    if (!ids) return;
    const created = await createAlbumWith(ids).catch((e) => toast(e.message, true));
    if (created) location.hash = "#/photos/album/" + encodeURIComponent(created.id);
  };
  $("#albSort", view).onclick = (e) => menu(e.currentTarget, [["updated", "最近更新"], ["name", "名稱"], ["count", "項目數"]].map(([k, l]) => ({
    icon: sort === k ? "check" : "sort", label: l, run: () => { setPref("albumSort", k); renderAlbums(view); },
  })));
  // The hero rotates through the recently updated albums.
  const hero = $("#albHero", view);
  if (hero && recent.length > 1) {
    let at = 0;
    const show = (i) => {
      at = i;
      $$(".slide", hero).forEach((s, k) => s.classList.toggle("on", k === i));
      $$("[data-dot]", hero).forEach((d, k) => d.classList.toggle("on", k === i));
    };
    $$("[data-dot]", hero).forEach((d) => (d.onclick = () => show(Number(d.dataset.dot))));
    const g = nav.gen;
    const h = setInterval(() => (g !== nav.gen || !hero.isConnected ? clearInterval(h) : !hero.matches(":hover") && show((at + 1) % recent.length)), 6000);
  }
}

async function renderAlbum(view, id) {
  const gen = nav.gen;
  view.innerHTML = pageHTML({ top: `<div id="albTop"></div>` });
  const al = await api("GET", ApiPaths.album(id));
  if (gen !== nav.gen) return;
  tl.mode = "album";
  tl.album = al;
  const me = session.me?.username;
  const people = [al.owner, ...al.members];
  const others = people.filter((u) => u !== me);
  const sortAsc = pref("albumOrder", "desc") === "asc";
  let filter = "all";
  const cover = al.assets.find((a) => a.thumbReady);
  const byWho = new Map();
  for (const a of al.assets) { const w = al.addedBy?.[a.id]; if (w && w !== me) byWho.set(w, (byWho.get(w) || 0) + 1); }
  const videos = al.assets.filter((a) => a.kind === "video").length;
  const draw = () => {
    $("#albTop", view).innerHTML = `<div class="ahero">${cover ? `<img src="${esc(thumbURL(cover.id))}" alt="">` : ""}
      <button class="ib ph-glassib" id="albMore" title="更多" aria-haspopup="menu">${icon("more_vert")}</button>
      <div class="cap"><div style="flex:1;min-width:0"><p>相簿${al.mine ? "" : ` · ${esc(al.owner)} 的相簿`}</p><h1>${esc(al.name)}</h1>
        <p>${esc([spanLabel(al.assets), `${al.assets.length} 個項目`, topPlaces(al.assets, 2).join("、")].filter(Boolean).join(" · "))}</p></div>
        <span class="avs">${people.map((u) => avatar(u === me ? "我" : u)).join("")}</span>
        ${al.mine ? `<button class="btn" id="albShare">${icon("person_add")}${others.length ? `與 ${esc(others.join("、"))} 共用` : "共用"}</button>` : ""}
        <button class="btn" id="albPlay" ${al.assets.length ? "" : "disabled"}>${icon("slideshow")}播放</button>
        <button class="btn pri" id="albAdd">${icon("add")}新增相片</button></div></div>
      <div class="chips"><button class="chip ${filter === "all" ? "on" : ""}" data-f="all">全部 ${al.assets.length}</button>
        ${[...byWho].map(([u, n]) => `<button class="chip ${filter === "u:" + u ? "on" : ""}" data-f="u:${esc(u)}">${esc(u)} 加入的 ${n}</button>`).join("")}
        ${videos ? `<button class="chip ${filter === "video" ? "on" : ""}" data-f="video">影片 ${videos}</button>` : ""}
        <button class="chip" id="albOrder" aria-haspopup="menu">${sortAsc ? "依拍攝時間（舊到新）" : "依拍攝時間"}${icon("arrow_drop_down")}</button></div>`;
    $("#albShare", view)?.addEventListener("click", () => openAlbumMembers(al, () => renderAlbum(view, id)));
    $("#albPlay", view).onclick = () => playStories([{ kicker: "相簿", title: al.name, sub: spanLabel(al.assets), place: topPlaces(al.assets, 1)[0] || "", people: [], assets: al.assets }], 0);
    $("#albAdd", view).onclick = async () => {
      const ids = await pickPhotos(`新增到「${al.name}」`);
      if (!ids?.length) return;
      await busy(null, async () => {
        await api("POST", ApiPaths.albumAddAssets(al.id), { ids });
        toast(`已新增 ${ids.length} 項（已在相簿裡的會略過）`);
        renderAlbum(view, id);
      });
    };
    $("#albMore", view).onclick = (e) => menu(e.currentTarget, [
      { icon: "link", label: "建立分享連結", run: () => createShareDialog({ albumId: al.id, title: al.name }) },
      ...(al.mine ? [
        { icon: "edit", label: "重新命名", run: async () => {
          const r = await dialog({ title: "重新命名相簿", fields: [{ label: "相簿名稱", name: "name", value: al.name }], ok: "儲存" });
          if (r) busy(null, async () => { await api("PUT", ApiPaths.albumRename(al.id), { name: r.name }); al.name = r.name; draw(); toast("已更新名稱"); });
        } },
        { icon: "group_add", label: "共用成員", run: () => openAlbumMembers(al, () => renderAlbum(view, id)) },
      ] : []),
      { icon: al.mine ? "delete" : "logout", label: al.mine ? "刪除相簿" : "離開共用相簿", danger: true, run: async () => {
        const ok = await dialog({ title: al.mine ? `刪除「${al.name}」？` : `離開「${al.name}」？`, text: al.mine ? "相片本身會留在 NAS 上。" : "", ok: al.mine ? "刪除" : "離開", danger: true });
        if (ok) busy(null, async () => { await api("DELETE", ApiPaths.albumDelete(al.id)); toast(al.mine ? "已刪除相簿" : "已離開相簿"); location.hash = "#/photos/albums"; });
      } },
    ]);
    $$("[data-f]", view).forEach((b) => (b.onclick = () => { filter = b.dataset.f; draw(); }));
    $("#albOrder", view).onclick = (e) => menu(e.currentTarget, [["desc", "依拍攝時間（新到舊）"], ["asc", "依拍攝時間（舊到新）"]].map(([k, l]) => ({
      icon: (sortAsc ? "asc" : "desc") === k ? "check" : "sort", label: l, run: () => { setPref("albumOrder", k); renderAlbum(view, id); },
    })));
    let list = al.assets.filter((a) => filter === "all" || (filter === "video" ? a.kind === "video" : al.addedBy?.[a.id] === filter.slice(2)));
    if (sortAsc) list = [...list].reverse();
    tl.list = tl.assets = list;
    tlRender(view);
  };
  Object.assign(tl, { q: {}, next: "", months: [], memories: [], years: null });
  draw();
}

async function openAlbumMembers(al, onChange) {
  const users = await api("GET", ApiPaths.users).catch(() => []);
  await sheet(`<h3>共用「${esc(al.name)}」</h3><p>成員可以看這本相簿，也能加入相片。</p>
    <div class="ph-members">${al.members.length
      ? al.members.map((u) => `<span class="ph-mchip">${esc(u)}<button type="button" data-rm="${esc(u)}" aria-label="移除 ${esc(u)}">${icon("close")}</button></span>`).join("")
      : `<span class="dim">還沒有共用給任何人</span>`}</div>
    <div class="new-link">
      <select id="memPick">${users.filter((u) => !al.members.includes(u)).map((u) => `<option value="${esc(u)}">${esc(u)}</option>`).join("") || `<option value="">沒有可加入的使用者</option>`}</select>
      <button type="button" class="btn pri" id="memAdd">加入</button>
    </div>
    <div class="row"><button type="button" class="btn txt" data-close>完成</button></div>`, (form, close) => {
    $$("[data-rm]", form).forEach((b) => (b.onclick = () => busy(b, async () => {
      await api("DELETE", ApiPaths.albumRemoveMember(al.id, b.dataset.rm));
      close();
      onChange();
    })));
    $("#memAdd", form).onclick = () => {
      const u = $("#memPick", form).value;
      if (!u) return;
      busy($("#memAdd", form), async () => {
        await api("POST", ApiPaths.albumAddMember(al.id), { username: u });
        toast(`已和 ${u} 共用`);
        close();
        onChange();
      });
    };
  });
}

// ---- 人物 ----

async function renderPeople(view) {
  const gen = nav.gen;
  const showHidden = pref("showHiddenPeople", "0") === "1";
  view.innerHTML = pageHTML({ head: headHTML("人物和寵物", "", `<button class="btn txt" id="pplHid">${icon(showHidden ? "visibility" : "visibility_off")}${showHidden ? "不顯示隱藏的人物" : "顯示隱藏的人物"}</button>`) });
  $("#pplHid", view).onclick = () => { setPref("showHiddenPeople", showHidden ? "0" : "1"); renderPeople(view); };
  const res = await api("GET", ApiPaths.people);
  if (gen !== nav.gen) return;
  const all = res.people || [];
  const visible = all.filter((p) => showHidden || !p.hidden);
  const named = visible.filter((p) => p.name), unnamed = visible.filter((p) => !p.name);
  $("#phCnt", view).textContent = `${all.filter((p) => p.name && !p.hidden).length} 位已命名 · ${all.filter((p) => !p.name && !p.hidden).length} 位未命名`;
  const body = $("#phBody", view);
  if (!visible.length) {
    body.innerHTML = `<div class="empty">${icon("face")}<h3>${res.enabled ? "還沒有辨識出人物" : "尚未啟用人臉辨識"}</h3><p>${res.enabled ? "相片的人臉分析完成後，出現兩次以上的人會列在這裡。" : "伺服器設定 NEKO_ML_URL 後就會開始辨識。"}</p></div>`;
    return;
  }
  const card = (p) => `<div class="person ${p.name ? "" : "noname"} ${p.hidden ? "hid" : ""}" data-pid="${esc(p.id)}" draggable="true">
    <a href="#/photos/person/${encodeURIComponent(p.id)}" draggable="false"><img src="${esc(faceURL(p.id))}" alt="" draggable="false" loading="lazy"></a>
    <button class="ib pmore" data-more="${esc(p.id)}" title="更多" aria-haspopup="menu">${icon("more_horiz")}</button>
    ${p.name ? `<b>${esc(p.name)}${p.hidden ? ` ${icon("visibility_off")}` : ""}</b>` : `<button class="pname" data-name="${esc(p.id)}">加上名字</button>`}<small class="num">${p.count.toLocaleString()} 張</small></div>`;
  body.innerHTML = `${named.length ? `<div class="sec">已命名</div><div class="pgrid">${named.map(card).join("")}</div>` : ""}
    ${unnamed.length ? `<div class="sec" style="margin-top:var(--pad)">還沒命名</div><div class="pgrid">${unnamed.map(card).join("")}</div>` : ""}
    ${visible.length > 1 ? `<div class="ph-note">${icon("merge", "dim")}<div class="t">同一個人被分成兩組？把一組拖到另一組上就能合併。</div></div>` : ""}`;
  const byId = new Map(all.map((p) => [p.id, p]));
  const rename = async (p) => {
    const r = await dialog({ title: p.name ? "重新命名" : "加上名字", fields: [{ label: "名字", name: "name", value: p.name }], ok: "儲存" });
    if (r) busy(null, async () => { await api("PUT", ApiPaths.personUpdate(p.id), { name: r.name }); renderPeople(view); });
  };
  $$("[data-name]", body).forEach((b) => (b.onclick = () => rename(byId.get(b.dataset.name))));
  $$("[data-more]", body).forEach((b) => (b.onclick = () => {
    const p = byId.get(b.dataset.more);
    menu(b, [
      { icon: "edit", label: p.name ? "重新命名" : "加上名字", run: () => rename(p) },
      { icon: p.hidden ? "visibility" : "visibility_off", label: p.hidden ? "取消隱藏" : "隱藏這個人", run: () => busy(null, async () => { await api("PUT", ApiPaths.personUpdate(p.id), { hidden: !p.hidden }); renderPeople(view); }) },
    ]);
  }));
  // Drag one person onto another to merge them.
  let dragging = null;
  $$("[data-pid]", body).forEach((el) => {
    el.ondragstart = (e) => { dragging = el.dataset.pid; e.dataTransfer.effectAllowed = "move"; e.dataTransfer.setData("text/plain", dragging); el.classList.add("drag"); };
    el.ondragend = () => { dragging = null; el.classList.remove("drag"); $$(".person.over", body).forEach((x) => x.classList.remove("over")); };
    el.ondragover = (e) => { if (dragging && dragging !== el.dataset.pid) { e.preventDefault(); el.classList.add("over"); } };
    el.ondragleave = () => el.classList.remove("over");
    el.ondrop = async (e) => {
      e.preventDefault();
      el.classList.remove("over");
      const from = byId.get(dragging), into = byId.get(el.dataset.pid);
      if (!from || !into || from === into) return;
      const ok = await dialog({ title: "合併成同一個人？", text: `「${from.name || "未命名"}」的 ${from.count} 張會併入「${into.name || "未命名"}」。`, ok: "合併" });
      if (ok) busy(null, async () => { await api("POST", ApiPaths.personMerge(from.id), { into: into.id }); toast("已合併"); renderPeople(view); });
    };
  });
}

async function renderPerson(view, id) {
  const gen = nav.gen;
  view.innerHTML = pageHTML({
    head: `<div class="head ph-head" id="phHead"><button class="ib" id="phBack" title="返回">${icon("arrow_back")}</button><span class="grow"></span>
      <button class="btn ton" id="pPlay">${icon("slideshow")}播放回憶</button><button class="btn out" id="pAlb">${icon("add_photo_alternate")}建立相簿</button>
      <button class="ib" id="pMore" title="更多" aria-haspopup="menu">${icon("more_vert")}</button></div>`,
    top: `<div id="pHero"></div>`, scrub: true,
  });
  $("#phBack", view).onclick = () => (history.length > 1 ? history.back() : (location.hash = "#/photos/people"));
  const p = await api("GET", ApiPaths.person(id));
  if (gen !== nav.gen) return;
  tl.mode = "person";
  tl.album = null;
  const friend = p.with?.find((x) => x.name) || p.with?.[0];
  const label = p.name || "未命名";
  let chip = "all";
  const rename = async () => {
    const r = await dialog({ title: p.name ? "重新命名" : "加上名字", fields: [{ label: "名字", name: "name", value: p.name }], ok: "儲存" });
    if (r) busy(null, async () => { await api("PUT", ApiPaths.personUpdate(p.id), { name: r.name }); renderPerson(view, id); });
  };
  const draw = () => {
    $("#pHero", view).innerHTML = `<div class="phero"><img src="${esc(faceURL(p.id))}" alt=""><div>
      <h1>${esc(label)}<button class="ib" id="pRen" title="重新命名">${icon("edit")}</button></h1>
      <p>${esc([`${p.count.toLocaleString()} 張`, p.since ? `${new Date(p.since).getFullYear()} 年至今` : "", friend ? `最常一起出現：${friend.name || "未命名的人"}` : ""].filter(Boolean).join(" · "))}</p>
      <div class="chips"><button class="chip ${chip === "all" ? "on" : ""}" data-c="all">全部</button>
        ${friend ? `<button class="chip ${chip === "with" ? "on" : ""}" data-c="with"><img src="${esc(faceURL(friend.id))}" alt="">和${esc(friend.name || "未命名的人")}</button>` : ""}
        <button class="chip ${chip === "only" ? "on" : ""}" data-c="only">只有${esc(p.name || "這個人")}</button></div></div></div>`;
    $("#pRen", view).onclick = rename;
    $$("[data-c]", view).forEach((b) => (b.onclick = () => { chip = b.dataset.c; draw(); load(); }));
  };
  const query = () => ({ person: p.id, ...(chip === "with" ? { with: friend.id } : chip === "only" ? { only: "1" } : {}) });
  const load = () => tlStart(view, { q: query() });
  draw();
  load();
  $("#pPlay", view).onclick = async () => {
    const page = await api("GET", ApiPaths.photosTimeline, null, { ...query(), limit: 60 }).catch(() => ({ assets: [] }));
    if (page.assets?.length) playStories([{ kicker: "人物", title: label, sub: spanLabel(page.assets), place: topPlaces(page.assets, 1)[0] || "", people: [], assets: page.assets }], 0);
  };
  $("#pAlb", view).onclick = async () => {
    // Every photo in the current chip, a page at a time.
    let ids = [], cursor = "";
    do {
      const page = await api("GET", ApiPaths.photosTimeline, null, { ...query(), limit: 500, ...(cursor ? { cursor } : {}) });
      ids = ids.concat((page.assets || []).map((a) => a.id));
      cursor = page.next;
    } while (cursor && ids.length < 5000);
    const created = await createAlbumWith(ids).catch((e) => toast(e.message, true));
    if (created) location.hash = "#/photos/album/" + encodeURIComponent(created.id);
  };
  $("#pMore", view).onclick = (e) => menu(e.currentTarget, [
    { icon: "edit", label: p.name ? "重新命名" : "加上名字", run: rename },
    { icon: p.hidden ? "visibility" : "visibility_off", label: p.hidden ? "取消隱藏" : "隱藏這個人", run: () => busy(null, async () => {
      await api("PUT", ApiPaths.personUpdate(p.id), { hidden: !p.hidden });
      toast(p.hidden ? "已取消隱藏" : "已隱藏，在人物頁按「顯示隱藏的人物」可以找回");
      location.hash = "#/photos/people";
    }) },
  ]);
}

// ---- 搜尋 ----

async function renderSearch(view, query) {
  const gen = nav.gen;
  view.innerHTML = pageHTML({ top: `<div id="sTop"><div class="qhead"><h2>「${esc(query)}」</h2><p id="sSum">搜尋中…</p></div></div>` });
  const res = await api("GET", ApiPaths.photosSearch, null, { q: query }).catch((e) => ({ error: e.message, assets: [] }));
  if (gen !== nav.gen) return;
  tl.mode = "search";
  tl.album = null;
  Object.assign(tl, { q: {}, next: "", months: [], memories: [] });
  const all = res.assets || [];
  const f = { kind: "", place: "", year: "", person: "", personName: "", personIds: null };
  const people = (await api("GET", ApiPaths.people).catch(() => ({ people: [] }))).people.filter((p) => p.name && !p.hidden);
  const years = [...new Set(all.map((a) => dayKey(a.takenAt).slice(0, 4)).filter(Boolean))].sort().reverse();
  const places = topPlaces(all, 12);
  const related = places.filter((p) => p !== query).slice(0, 3); // where these photos were taken
  const draw = () => {
    const list = all.filter((a) => (!f.kind || a.kind === f.kind) && (!f.place || a.place === f.place) && (!f.year || dayKey(a.takenAt).startsWith(f.year)) && (!f.personIds || f.personIds.has(a.id)));
    $("#sTop", view).innerHTML = `<div class="qhead"><h2>「${esc(query)}」</h2><p>${res.error ? esc(res.error) : res.smart ? `依相片內容找到 ${list.length} 張 · 也搜尋了檔名和地點` : `依檔名、地點和人名找到 ${list.length} 張`}</p></div>
      <div class="chips">
        <button class="chip ${f.person ? "on" : ""}" id="fPer" aria-haspopup="menu">${icon("face")}${esc(f.personName || "人物")}${icon("arrow_drop_down")}</button>
        <button class="chip ${f.place ? "on" : ""}" id="fPla" aria-haspopup="menu">${icon("location_on")}${esc(f.place || "地點")}${icon("arrow_drop_down")}</button>
        <button class="chip ${f.year ? "on" : ""}" id="fDat" aria-haspopup="menu">${icon("event")}${esc(f.year ? f.year + " 年" : "日期")}${icon("arrow_drop_down")}</button>
        <button class="chip ${f.kind === "image" ? "on" : ""}" id="fImg">${f.kind === "image" ? icon("check") : ""}只看相片</button>
        <button class="chip ${f.kind === "video" ? "on" : ""}" id="fVid">${f.kind === "video" ? icon("check") : ""}影片</button></div>
      ${related.length ? `<div class="related">相近的搜尋${related.map((r) => `<a class="chip" href="#/photos/search/${encodeURIComponent(r)}">${esc(r)}</a>`).join("")}</div>` : ""}`;
    $("#fImg", view).onclick = () => { f.kind = f.kind === "image" ? "" : "image"; draw(); };
    $("#fVid", view).onclick = () => { f.kind = f.kind === "video" ? "" : "video"; draw(); };
    const pickMenu = (el, opts, cur, set) => menu(el, [{ icon: cur ? "close" : "check", label: "全部", run: () => { set(""); draw(); } },
      ...opts.map(([v, l]) => ({ icon: v === cur ? "check" : "", label: l, run: () => { set(v); draw(); } }))]);
    $("#fPla", view).onclick = (e) => pickMenu(e.currentTarget, places.map((p) => [p, p]), f.place, (v) => (f.place = v));
    $("#fDat", view).onclick = (e) => pickMenu(e.currentTarget, years.map((y) => [y, y + " 年"]), f.year, (v) => (f.year = v));
    $("#fPer", view).onclick = (e) => menu(e.currentTarget, [{ icon: f.person ? "close" : "check", label: "全部", run: () => { Object.assign(f, { person: "", personName: "", personIds: null }); draw(); } },
      ...people.map((p) => ({ icon: p.id === f.person ? "check" : "face", label: p.name, run: async () => {
        const page = await api("GET", ApiPaths.photosTimeline, null, { person: p.id, limit: 500 }).catch(() => ({ assets: [] }));
        Object.assign(f, { person: p.id, personName: p.name, personIds: new Set((page.assets || []).map((a) => a.id)) });
        draw();
      } }))]);
    tl.list = tl.assets = list;
    tlRender(view);
  };
  draw();
}

// ---- 地點 ----

// MapLibre with OpenFreeMap's vector styles, as on Android: no API key, and only the map area shown is
// fetched from the internet; photos stay on the NAS. MapLibre itself is served by nekod (vendor/, still
// integrity-checked); without internet the map falls back to a bundled Natural Earth world outline.
const MAPLIBRE = "vendor/maplibre-gl";
const MAPLIBRE_SRI = {
  js: "sha384-GfxBM9x46BaAFxtCq39Fxir8fNZ4VDnwgfi6Kzi5/F1tAFsm0amuuV8kd+Pxzuf/",
  css: "sha384-Nq6PQ+9vJPvw7U/VfDELyrWoGQMsy0gi6QShhaSrGzkpF5KkM40csg2leky+YMTd",
};
let maplibreLoad = null;
function loadMapLibre() {
  maplibreLoad ??= new Promise((ok, fail) => {
    const css = Object.assign(document.createElement("link"), { rel: "stylesheet", href: MAPLIBRE + ".css", integrity: MAPLIBRE_SRI.css, crossOrigin: "anonymous" });
    const js = Object.assign(document.createElement("script"), { src: MAPLIBRE + ".js", integrity: MAPLIBRE_SRI.js, crossOrigin: "anonymous" });
    js.onload = () => ok(window.maplibregl);
    js.onerror = () => { maplibreLoad = null; fail(new Error("maplibre")); }; // retry on the next visit
    document.head.append(css, js);
  });
  return maplibreLoad;
}
const TILES = "https://tiles.openfreemap.org/styles/";
let tilesOnline = null; // probed once per page load
async function mapStyle() {
  const dark = (document.documentElement.dataset.theme || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light")) === "dark";
  tilesOnline ??= fetch(TILES + "liberty", { signal: AbortSignal.timeout(3000) }).then((r) => r.ok, () => false);
  if (await tilesOnline) return TILES + (dark ? "dark" : "liberty");
  const [water, land, line] = dark ? ["#1c2023", "#2e2c2a", "#45423e"] : ["#cddfe8", "#f1eee8", "#c8c1b6"];
  return {
    version: 8,
    sources: { world: { type: "geojson", data: new URL("vendor/world.geojson", location.href).href, attribution: "Natural Earth" } },
    layers: [
      { id: "water", type: "background", paint: { "background-color": water } },
      { id: "land", type: "fill", source: "world", paint: { "fill-color": land } },
      { id: "borders", type: "line", source: "world", paint: { "line-color": line, "line-width": 0.6 } },
    ],
  };
}
// A map pin: the place's photo in a white frame, with how many photos it stands for.
function pinEl(a, n, small) {
  const el = document.createElement("button");
  el.type = "button";
  el.className = "mpin" + (small ? " small" : "");
  el.innerHTML = `<span class="ph">${a?.thumbReady ? `<img src="${esc(thumbURL(a.id))}" alt="">` : icon("location_on")}</span>${n > 1 ? `<span class="n num">${n.toLocaleString()}</span>` : ""}`;
  return el;
}

let placesMap = null; // one live places map at a time: browsers cap WebGL contexts
let themeWatch = null;

async function renderPlaces(view) {
  const gen = nav.gen;
  view.innerHTML = `${headHTML("地點", "", `<button class="ib" id="plcFilter" title="篩選" aria-haspopup="menu">${icon("filter_list")}</button>`)}
    <div class="mapwrap"><div class="ph-map" id="plcMap" role="region" aria-label="相片地圖"></div>
      <div class="mapchips"><button class="chip glass" id="plcYear" aria-haspopup="menu">全部年份${icon("arrow_drop_down")}</button><button class="chip glass" id="plcHeat" aria-pressed="false">${icon("layers")}熱度</button></div>
      <div class="mapctl glass"><button class="ib" id="zIn" title="放大">${icon("add")}</button><button class="ib" id="zOut" title="縮小">${icon("remove")}</button><button class="ib" id="zMe" title="我的位置">${icon("my_location")}</button></div>
      <div class="plist glass"><div class="lbl">畫面中的地點</div><div class="rows" id="plcList"><div class="loading">${icon("progress_activity")}</div></div></div></div>`;
  const res = await api("GET", ApiPaths.photosPlaces);
  if (gen !== nav.gen) return;
  const all = (res.assets || []).filter((a) => a.lat != null && a.lon != null);
  const f = { year: "", kind: "", fav: false };
  let heat = pref("placesHeat", "0") === "1";
  let focus = "";
  const years = [...new Set(all.map((a) => dayKey(a.takenAt).slice(0, 4)).filter(Boolean))].sort().reverse();
  const pts = () => all.filter((a) => (!f.year || dayKey(a.takenAt).startsWith(f.year)) && (!f.kind || a.kind === f.kind) && (!f.fav || state.favs.has(a.id)));
  // Places by name (or by ~1 km cell when unnamed), most photos first.
  const group = (list) => {
    const m = new Map();
    for (const a of list) {
      const k = a.place || `${a.lat.toFixed(2)}, ${a.lon.toFixed(2)}`;
      if (!m.has(k)) m.set(k, { name: k, items: [], lat: 0, lon: 0 });
      m.get(k).items.push(a);
    }
    for (const g of m.values()) {
      g.lat = g.items.reduce((s, a) => s + a.lat, 0) / g.items.length;
      g.lon = g.items.reduce((s, a) => s + a.lon, 0) / g.items.length;
      g.cover = g.items.find((a) => a.thumbReady) || g.items[0];
    }
    return [...m.values()].sort((a, b) => b.items.length - a.items.length);
  };
  let places = group(pts());
  const setCount = () => ($("#phCnt", view).textContent = `${places.length} 個地點 · ${pts().length.toLocaleString()} 張有位置`);
  setCount();
  const listBox = $("#plcList", view);
  const drawList = (inView) => {
    listBox.innerHTML = inView.length ? inView.map((p) => `<button class="row ${p.name === focus ? "on" : ""}" data-p="${esc(p.name)}">${p.cover?.thumbReady ? `<img src="${esc(thumbURL(p.cover.id))}" alt="">` : `<span class="noimg">${icon("location_on")}</span>`}
      <span><b>${esc(p.name)}</b><small class="num">${p.items.length.toLocaleString()} 張</small></span></button>`).join("")
      : `<p class="dim" style="padding:var(--stack)">${all.length ? "這個範圍裡沒有相片，移動或縮小地圖看看。" : "還沒有帶位置資訊的相片。手機拍照時開啟定位，相片就會出現在地圖上。"}</p>`;
    $$("[data-p]", listBox).forEach((b) => {
      const p = places.find((x) => x.name === b.dataset.p);
      b.onclick = () => {
        if (focus === p.name) return (location.hash = "#/photos/place/" + encodeURIComponent(p.name));
        focus = p.name;
        $$(".row", listBox).forEach((r) => r.classList.toggle("on", r === b));
        fly?.(p);
      };
      b.ondblclick = () => (location.hash = "#/photos/place/" + encodeURIComponent(p.name));
      b.title = "再按一次查看相片";
    });
  };
  drawList(places);
  $("#plcFilter", view).onclick = (e) => menu(e.currentTarget, [
    { icon: !f.kind ? "check" : "photo_library", label: "相片和影片", run: () => { f.kind = ""; refresh(); } },
    { icon: f.kind === "image" ? "check" : "image", label: "只看相片", run: () => { f.kind = "image"; refresh(); } },
    { icon: f.kind === "video" ? "check" : "movie", label: "只看影片", run: () => { f.kind = "video"; refresh(); } },
    { icon: f.fav ? "check" : "favorite", label: "只看我的最愛", run: () => { f.fav = !f.fav; refresh(); } },
  ]);
  $("#plcYear", view).onclick = (e) => menu(e.currentTarget, [{ icon: !f.year ? "check" : "", label: "全部年份", run: () => { f.year = ""; refresh(); } },
    ...years.map((y) => ({ icon: f.year === y ? "check" : "", label: y, run: () => { f.year = y; refresh(); } }))]);
  let fly = null, redraw = () => drawList(places), setHeat = () => {};
  const refresh = () => {
    places = group(pts());
    setCount();
    $("#plcYear", view).innerHTML = `${f.year || "全部年份"}${icon("arrow_drop_down")}`;
    $("#plcYear", view).classList.toggle("on", !!f.year);
    $("#plcFilter", view).classList.toggle("on", !!(f.kind || f.fav));
    redraw(true);
  };
  const heatBtn = $("#plcHeat", view);
  const syncHeat = () => { heatBtn.classList.toggle("on", heat); heatBtn.ariaPressed = heat; setHeat(); };
  heatBtn.onclick = () => { heat = !heat; setPref("placesHeat", heat ? "1" : "0"); syncHeat(); };
  syncHeat();

  placesMap?.remove(); placesMap = null; themeWatch?.disconnect();
  const box = $("#plcMap", view);
  let gl;
  try { gl = await loadMapLibre(); } catch {
    if (gen === nav.gen) box.innerHTML = `<div class="ph-map-off">${icon("cloud_off")}地圖載入失敗，右側仍可依地點瀏覽</div>`;
    return;
  }
  const style = await mapStyle();
  if (gen !== nav.gen || !box.isConnected) return;
  const map = (placesMap = new gl.Map({ container: box, style, attributionControl: { compact: true }, dragRotate: false, pitchWithRotate: false }));
  map.touchZoomRotate.disableRotation(); // keep north up, like Android
  themeWatch = new MutationObserver(() => mapStyle().then((s) => map.setStyle(s)));
  themeWatch.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });
  $("#zIn", view).onclick = () => map.zoomIn();
  $("#zOut", view).onclick = () => map.zoomOut();
  $("#zMe", view).onclick = () => {
    if (!navigator.geolocation) return toast("這個瀏覽器無法取得位置", true);
    navigator.geolocation.getCurrentPosition((p) => map.flyTo({ center: [p.coords.longitude, p.coords.latitude], zoom: 11 }), () => toast("無法取得你的位置（需要允許定位，且網址要是 https）", true), { timeout: 10000 });
  };
  const fitAll = (animate) => {
    const list = pts();
    if (!list.length) return;
    const b = new gl.LngLatBounds();
    for (const a of list) b.extend([a.lon, a.lat]);
    // Leave room for the place list on the right.
    const right = Math.min(340, box.clientWidth / 2);
    if (b.getNorth() - b.getSouth() < 0.01 && b.getEast() - b.getWest() < 0.01) map.jumpTo({ center: b.getCenter(), zoom: 12 });
    else map.fitBounds(b, { padding: { top: 72, bottom: 48, left: 72, right }, duration: animate ? 600 : 0, maxZoom: 14 });
  };
  fitAll(false);
  fly = (p) => {
    const b = new gl.LngLatBounds();
    for (const a of p.items) b.extend([a.lon, a.lat]);
    const right = Math.min(340, box.clientWidth / 2);
    if (b.getNorth() - b.getSouth() < 0.005 && b.getEast() - b.getWest() < 0.005) map.flyTo({ center: [p.lon, p.lat], zoom: Math.max(map.getZoom(), 13), padding: { right } });
    else map.fitBounds(b, { padding: { top: 72, bottom: 48, left: 72, right }, maxZoom: 15 });
  };
  // Heat layer: every photo as a point, drawn under the pins.
  const heatData = () => ({ type: "FeatureCollection", features: pts().map((a) => ({ type: "Feature", geometry: { type: "Point", coordinates: [a.lon, a.lat] } })) });
  const addHeat = () => {
    if (map.getSource("ph-heat")) return map.getSource("ph-heat").setData(heatData());
    map.addSource("ph-heat", { type: "geojson", data: heatData() });
    map.addLayer({ id: "ph-heat", type: "heatmap", source: "ph-heat", layout: { visibility: heat ? "visible" : "none" },
      paint: { "heatmap-radius": ["interpolate", ["linear"], ["zoom"], 2, 14, 12, 34], "heatmap-opacity": 0.75, "heatmap-intensity": ["interpolate", ["linear"], ["zoom"], 2, 0.8, 12, 2],
        "heatmap-color": ["interpolate", ["linear"], ["heatmap-density"], 0, "rgba(0,0,0,0)", 0.2, "#3E6A45", 0.45, "#A9C7A4", 0.7, "#E3A857", 1, "#EE8D7E"] } });
  };
  setHeat = () => { if (map.getLayer("ph-heat")) map.setLayoutProperty("ph-heat", "visibility", heat ? "visible" : "none"); };
  map.on("style.load", addHeat);

  // Pins closer than 64px on screen merge into one, regrouped whenever the view settles; the list shows
  // the places whose centre is in view.
  let markers = [];
  const regroup = (refit) => {
    if (gen !== nav.gen || !box.isConnected) { map.remove(); themeWatch.disconnect(); if (placesMap === map) placesMap = null; return; }
    if (refit === true) { fitAll(true); if (map.getSource("ph-heat")) map.getSource("ph-heat").setData(heatData()); }
    markers.forEach((m) => m.remove());
    const bounds = map.getBounds();
    drawList(places.filter((p) => bounds.contains([p.lon, p.lat])));
    const groups = [];
    for (const p of places) {
      const xy = map.project([p.lon, p.lat]);
      const g = groups.find((g) => Math.abs(g.x - xy.x) < 64 && Math.abs(g.y - xy.y) < 64);
      if (g) g.places.push(p); else groups.push({ x: xy.x, y: xy.y, places: [p] });
    }
    const max = Math.max(1, ...groups.map((g) => g.places.reduce((s, p) => s + p.items.length, 0)));
    markers = groups.map((g) => {
      const n = g.places.reduce((s, p) => s + p.items.length, 0);
      const el = pinEl(g.places[0].cover, n, n < max / 3);
      el.classList.toggle("on", g.places.some((p) => p.name === focus));
      el.title = g.places.slice(0, 3).map((p) => p.name).join("、");
      el.setAttribute("aria-label", `${el.title}，${n} 張`);
      el.onclick = () => {
        if (g.places.length === 1) {
          const p = g.places[0];
          if (focus === p.name) return (location.hash = "#/photos/place/" + encodeURIComponent(p.name));
          focus = p.name;
          return fly(p);
        }
        const b = new gl.LngLatBounds();
        for (const p of g.places) for (const a of p.items) b.extend([a.lon, a.lat]);
        map.fitBounds(b, { padding: { top: 72, bottom: 48, left: 72, right: Math.min(340, box.clientWidth / 2) }, maxZoom: 15 });
      };
      return new gl.Marker({ element: el, anchor: "bottom" }).setLngLat(map.unproject([g.x, g.y])).addTo(map);
    });
  };
  redraw = regroup;
  map.on("load", regroup);
  map.on("moveend", regroup);
}

// ---- 重複項目 ----

const DUP_LEVELS = [["0.97", "嚴格：幾乎一模一樣才算"], ["0.95", "標準：連拍和重存的檔案"], ["0.92", "寬鬆：構圖相近也算"]];

async function renderDuplicates(view) {
  const gen = nav.gen;
  const threshold = pref("dupThreshold", "0.95");
  view.innerHTML = pageHTML({ head: headHTML("重複項目", "", `<button class="btn txt" id="dupCfg" aria-haspopup="menu">${icon("tune")}比對設定</button>`, true) });
  $("#phBack", view).onclick = () => (location.hash = "#/photos/albums");
  $("#dupCfg", view).onclick = (e) => menu(e.currentTarget, DUP_LEVELS.map(([v, l]) => ({ icon: v === threshold ? "check" : "", label: l, run: () => { setPref("dupThreshold", v); renderDuplicates(view); } })));
  const res = await api("GET", ApiPaths.photosDuplicates, null, { threshold });
  if (gen !== nav.gen) return;
  const groups = (res.groups || []).map((g, i) => ({ assets: g, kind: res.kinds?.[i] || "same" }));
  // Everything but each group's first (the best) starts checked.
  const del = new Set(groups.flatMap((g) => g.assets.slice(1).map((a) => a.id)));
  const body = $("#phBody", view);
  const sizeOf = (ids) => groups.flatMap((g) => g.assets).filter((a) => ids.has(a.id)).reduce((s, a) => s + a.size, 0);
  const draw = () => {
    if (!groups.length) {
      body.innerHTML = `<div class="empty">${icon("check_circle")}<h3>沒有重複的相片</h3><p>相同的檔案，以及同一小時內拍下、內容幾乎一樣的相片，會出現在這裡。</p></div>`;
      return;
    }
    body.innerHTML = `<div class="sbar">${icon("auto_awesome")}<div class="t"><b>找到 ${groups.length} 組相似的相片，可省下 ${fmtBytes(sizeOf(del))}</b>每組已幫你留下畫質最好的一張，其餘預先勾選。</div>
      <button class="btn ton" id="dupAll">${icon("delete_sweep")}清理全部</button>
      <button class="btn pri" id="dupGo" ${del.size ? "" : "disabled"}>${icon("delete")}刪除 ${del.size} 張重複</button></div>
      ${groups.map((g, gi) => {
        const k = g.assets[0], place = topPlaces(g.assets, 1)[0];
        return `<div class="dgrp"><div class="h2"><b>${esc([place, dayHead(dayKey(k.takenAt)).replace(/ 週.$/, "")].filter(Boolean).join(" · "))}</b>
          <span class="dim">${g.assets.length} 張 · ${g.kind === "same" ? "檔案完全相同" : "很像"}</span><button class="btn txt" data-nd="${gi}">不是重複</button></div>
          <div class="cmp">${g.assets.map((a, ai) => {
            const px = (x) => (x.width || 0) * (x.height || 0);
            const tag = ai === 0 ? "原始檔" : g.kind === "same" || (a.size === k.size && px(a) === px(k)) ? "完全相同" : px(a) < px(k) || a.size < k.size ? "壓縮過" : "相似";
            return `<div class="dup ${del.has(a.id) ? "del" : ""}"><button class="pcb ${del.has(a.id) ? "on" : ""}" data-t="${esc(a.id)}" aria-label="刪除這張" aria-pressed="${del.has(a.id)}">${icon("check")}</button>
              ${ai === 0 ? `<span class="keep">保留</span>` : ""}<button class="im" data-v="${gi}:${ai}">${a.thumbReady ? `<img src="${esc(thumbURL(a.id))}" alt="" loading="lazy">` : ""}</button>
              <b title="${esc(a.path)}">${esc(baseName(a.path))}</b><small class="num">${esc([a.width ? `${a.width}×${a.height}` : "", fmtBytes(a.size), tag].filter(Boolean).join(" · "))}</small></div>`;
          }).join("")}</div></div>`;
      }).join("")}`;
    $$("[data-t]", body).forEach((b) => (b.onclick = () => { del.has(b.dataset.t) ? del.delete(b.dataset.t) : del.add(b.dataset.t); draw(); }));
    $$("[data-v]", body).forEach((b) => (b.onclick = () => { const [gi, ai] = b.dataset.v.split(":").map(Number); openViewer(groups[gi].assets, ai, { onChange: () => renderDuplicates(view) }); }));
    $$("[data-nd]", body).forEach((b) => (b.onclick = () => busy(b, async () => {
      const g = groups[Number(b.dataset.nd)];
      await api("POST", ApiPaths.photosDuplicatesDismiss, { ids: g.assets.map((a) => a.id) });
      g.assets.forEach((a) => del.delete(a.id));
      groups.splice(groups.indexOf(g), 1);
      toast("已記住，這組不會再出現");
      draw();
    })));
    const remove = async (ids) => {
      const done = [];
      try { for (const id of ids) { await api("DELETE", ApiPaths.photoDelete(id)); done.push(id); } } finally {
        if (done.length) toast(`已把 ${done.length} 張移到最近刪除`, false, { label: "查看", run: () => (location.hash = "#/photos/deleted") });
        renderDuplicates(view);
      }
    };
    $("#dupGo", body).onclick = (e) => busy(e.currentTarget, () => remove([...del]));
    $("#dupAll", body).onclick = (e) => busy(e.currentTarget, async () => {
      const ids = groups.flatMap((g) => g.assets.slice(1).map((a) => a.id));
      if (await dialog({ title: `要移除 ${ids.length} 份重複項目嗎？`, text: "每組保留畫質最好的一張，其餘移到「最近刪除」，之後可以還原。", ok: "移除", danger: true })) await remove(ids);
    });
  };
  draw();
}

// ---- 分享連結 ----

async function renderPhotoShares(view) {
  const gen = nav.gen;
  view.innerHTML = pageHTML({ head: headHTML("分享連結", "", "", true) });
  $("#phBack", view).onclick = () => (location.hash = "#/photos/albums");
  const all = await api("GET", ApiPaths.shares);
  if (gen !== nav.gen) return;
  const list = (all || []).filter((s) => !s.lib && s.file == null);
  $("#phCnt", view).textContent = list.length ? `${list.length} 個連結` : "";
  const body = $("#phBody", view);
  if (!list.length) {
    body.innerHTML = `<div class="empty">${icon("link_off")}<h3>還沒有分享連結</h3><p>選取相片或打開相簿，按「分享」就能建立不用登入也能看的連結。</p></div>`;
    return;
  }
  body.innerHTML = `<div class="ph-links">${list.map((s) => {
    const url = s.url || location.origin + s.path;
    return `<div class="ph-link"><span class="ft">${icon(s.albumId ? "photo_album" : "photo_library", "f")}</span><div class="t"><b>${esc(s.title)}</b><small>${esc(s.albumId ? "相簿" : `${s.count} 張相片`)} · ${s.expiresAt ? `${fmtTime(s.expiresAt)} 到期` : "不會過期"}</small></div>
      <input class="url sr" readonly value="${esc(url)}" tabindex="-1" aria-hidden="true"><button class="ib" data-cp="${esc(url)}" title="複製連結">${icon("content_copy")}</button>
      <button class="ib" data-rev="${esc(s.token)}" title="停止分享">${icon("link_off")}</button></div>`;
  }).join("")}</div>`;
  $$("[data-cp]", body).forEach((b) => (b.onclick = () => navigator.clipboard.writeText(b.dataset.cp).then(() => toast("已複製連結"), () => toast(b.dataset.cp))));
  $$("[data-rev]", body).forEach((b) => (b.onclick = () => busy(b, async () => {
    await api("DELETE", ApiPaths.shareDelete(b.dataset.rev));
    toast("已停止分享");
    renderPhotoShares(view);
  })));
}

async function createShareDialog({ albumId = "", ids = [], title = "" }) {
  await sheet(`<h3>建立分享連結</h3><p>拿到連結的人不用登入就能看${albumId ? "這本相簿" : `這 ${ids.length} 張相片`}。</p>
    <label>標題<input type="text" name="title" value="${esc(title)}"></label>
    <label>有效期限<select name="days"><option value="0">不會過期</option><option value="7" selected>7 天</option><option value="30">30 天</option></select></label>
    <div id="shOut" hidden class="link-row"><input type="text" readonly id="shUrl"><button type="button" class="btn ton sm" id="shCopy">複製</button></div>
    <div class="row"><button type="button" class="btn txt" data-close>關閉</button><button type="submit" class="btn pri" id="shGo">建立連結</button></div>`, (form) => {
    form.onsubmit = (e) => {
      e.preventDefault();
      const fd = Object.fromEntries(new FormData(form));
      busy($("#shGo", form), async () => {
        const r = await api("POST", ApiPaths.shareCreate, { title: fd.title, days: Number(fd.days), ...(albumId ? { albumId } : { ids }) });
        const url = r.url || location.origin + r.path;
        $("#shOut", form).hidden = false;
        $("#shUrl", form).value = url;
        $("#shGo", form).hidden = true;
        $("#shCopy", form).onclick = () => navigator.clipboard.writeText(url).then(() => toast("已複製連結"), () => $("#shUrl", form).select());
        navigator.clipboard.writeText(url).then(() => toast("已建立連結並複製"), () => toast("已建立連結"));
      });
    };
  });
}

// ---- 最近刪除 ----

async function renderDeleted(view) {
  const gen = nav.gen;
  view.innerHTML = pageHTML({ head: headHTML("最近刪除", "", `<button class="btn txt bad-t" id="delAll" hidden>${icon("delete_forever")}全部永久刪除</button>`) });
  const res = await api("GET", ApiPaths.photosDeleted);
  if (gen !== nav.gen) return;
  Object.assign(tl, { mode: "deleted", album: null, q: {}, list: null, assets: res.assets || [], next: "", months: [], memories: [] });
  renderDeletedGrid(view);
  $("#delAll", view).onclick = async (e) => {
    const n = tl.assets.length;
    if (!(await dialog({ title: `永久刪除全部 ${n} 個項目？`, text: "檔案會從 NAS 的 .neko-trash 移除，無法復原。", ok: "全部永久刪除", danger: true }))) return;
    busy(e.currentTarget, async () => {
      const done = [];
      try { for (const a of [...tl.assets]) { await api("DELETE", ApiPaths.photoDelete(a.id), null, { permanent: "1" }); done.push(a.id); } } finally {
        toast(`已永久刪除 ${done.length} 項`);
        dropAssets(view, done);
      }
    });
  };
}

function renderDeletedGrid(view) {
  const list = tl.assets;
  $("#phCnt", view).textContent = list.length ? `${list.length} 項 · ${fmtBytes(list.reduce((s, a) => s + a.size, 0))}` : "";
  $("#delAll", view).hidden = !list.length;
  const today = new Date().toDateString();
  const when = (iso) => {
    const d = new Date(iso);
    if (d.toDateString() === today) return "今天";
    const days = Math.round((new Date(today) - new Date(d.toDateString())) / 864e5);
    return days < 7 ? `${days} 天前` : `${d.getMonth() + 1}月${d.getDate()}日`;
  };
  $("#phBody", view).innerHTML = `<div class="ph-note">${icon("info", "dim")}<div class="t">刪除的相片會放在 <span class="url">${esc(NekoRules.trashDir)}</span>，永久刪除之前都能還原，手機和電腦上的刪除也會出現在這裡。</div></div>
    ${list.length ? `<div class="dgrid">${list.map((a) => `<div class="c ${state.selected.has(a.id) ? "sel" : ""}" data-id="${esc(a.id)}"><button class="pcb" data-chk aria-label="選取">${icon("check")}</button>
      ${a.thumbReady ? `<img src="${esc(thumbURL(a.id))}" alt="" loading="lazy">` : `<div class="ph-ph">${icon(a.kind === "video" ? "movie" : "image")}</div>`}<span class="when">${when(a.deletedAt)}</span></div>`).join("")}</div>`
      : `<div class="empty">${icon("delete")}<h3>最近刪除是空的</h3></div>`}`;
  $("#phScroll", view).classList.toggle("ph-selecting", state.selected.size > 0);
  wireGrid(view, $("#phBody", view));
  renderSelbar(view);
}

// ---- 回憶播放 ----

const memoryStory = (m) => ({ kicker: m.title, title: m.kind === "trip" ? m.title : m.place || m.title, sub: m.subtitle, place: m.place, people: m.people || [], assets: m.assets || [] });

// playStories shows stories (memories, an album, a person) one photo at a time, advancing on its own.
function playStories(stories, start) {
  let si = start, i = 0, paused = false, muted = true, timer = null, t0 = 0, left = 0;
  const STEP = 5000;
  const shown = (s) => {
    const list = s.assets.filter((a) => a.thumbReady);
    if (list.length <= 20) return list;
    return Array.from({ length: 20 }, (_, k) => list[Math.floor((k * list.length) / 20)]); // spread over the whole story
  };
  const o = overlay(`<div class="mem2" role="dialog" aria-modal="true" aria-label="回憶"><img class="bgblur" id="mBg" alt="">
    <button class="side2" id="mPrevS" hidden><img alt=""><span></span></button><button class="side2 r" id="mNextS" hidden><img alt=""><span></span></button>
    <button class="nav glass" id="mPrev" aria-label="上一張">${icon("chevron_left")}</button><button class="nav glass r" id="mNext" aria-label="下一張">${icon("chevron_right")}</button>
    <div class="frame"><div class="media" id="mMedia"></div><div class="bars" id="mBars"></div>
      <div class="top"><span class="k" id="mKick"></span><span class="grow"></span><button class="ib" id="mPause" title="暫停">${icon("pause", "f")}</button>
        <button class="ib" id="mMute" title="開啟聲音" hidden>${icon("volume_off")}</button><button class="ib" id="mShare" title="分享">${icon("share")}</button><button class="ib" id="mClose" title="關閉">${icon("close")}</button></div>
      <div class="cap"><small id="mSub"></small><h2 id="mTitle"></h2><small id="mWho"></small></div></div></div>`, "ph-mem-ov");
  const story = () => stories[si];
  const items = () => shown(story());
  const close = () => { clearTimeout(timer); removeEventListener("keydown", onKey); o._close(); };
  const side = (el, s) => {
    el.hidden = !s;
    if (!s) return;
    const c = s.assets.find((a) => a.thumbReady);
    el.querySelector("img").src = c ? thumbURL(c.id) : "";
    el.querySelector("span").textContent = s.title;
  };
  const tick = () => {
    clearTimeout(timer);
    if (paused) return;
    t0 = performance.now();
    const bar = $$("#mBars b", o)[i];
    if (bar) { bar.style.transition = "none"; bar.style.width = `${100 * (1 - left / STEP)}%`; void bar.offsetWidth; bar.style.transition = `width ${left}ms linear`; bar.style.width = "100%"; }
    timer = setTimeout(() => next(), left);
  };
  const show = () => {
    const s = story(), list = items();
    if (!list.length) return close();
    i = Math.max(0, Math.min(i, list.length - 1));
    const a = list[i];
    $("#mBg", o).src = thumbURL(a.id);
    $("#mMedia", o).innerHTML = a.kind === "video"
      ? `<video src="${esc(apiURL(ApiPaths.photoOriginal(a.id)))}" autoplay playsinline ${muted ? "muted" : ""}></video>`
      : `<img src="${esc(thumbURL(a.id))}" alt="">`;
    if (a.kind !== "video") {
      // The thumbnail shows at once; the original swaps in when it has fully loaded (RAW/HEIC keep the thumbnail).
      const full = new Image();
      full.onload = () => { const img = $("#mMedia img", o); if (img && items()[i] === a) img.src = full.src; };
      full.src = apiURL(ApiPaths.photoOriginal(a.id));
    }
    $("#mMute", o).hidden = a.kind !== "video"; // only videos have sound; there's no background music
    $("#mBars", o).innerHTML = list.map((_, k) => `<i><b style="width:${k < i ? 100 : 0}%"></b></i>`).join("");
    $("#mKick", o).textContent = s.kicker || "";
    $("#mSub", o).textContent = s.sub || "";
    $("#mTitle", o).textContent = s.title;
    $("#mWho", o).textContent = [s.place !== s.title ? s.place : "", s.people?.length ? `和 ${s.people.join("、")}` : ""].filter(Boolean).join(" · ");
    side($("#mPrevS", o), stories[si - 1]);
    side($("#mNextS", o), stories[si + 1]);
    left = a.kind === "video" && a.durationMs ? Math.min(30000, Math.max(STEP, a.durationMs)) : STEP;
    tick();
  };
  const next = () => { if (i < items().length - 1) i++; else if (si < stories.length - 1) { si++; i = 0; } else return close(); show(); };
  const prev = () => { if (i > 0) i--; else if (si > 0) { si--; i = items().length - 1; } show(); };
  const pause = (v) => {
    paused = v;
    $("#mPause", o).innerHTML = icon(paused ? "play_arrow" : "pause", "f");
    $("#mPause", o).title = paused ? "播放" : "暫停";
    const vid = $("#mMedia video", o);
    if (paused) {
      left = Math.max(0, left - (performance.now() - t0));
      clearTimeout(timer);
      const bar = $$("#mBars b", o)[i];
      if (bar) { bar.style.width = getComputedStyle(bar).width; bar.style.transition = "none"; }
      vid?.pause();
    } else { vid?.play().catch(() => {}); tick(); }
  };
  const onKey = (e) => {
    if (e.key === "ArrowRight") next();
    else if (e.key === "ArrowLeft") prev();
    else if (e.key === " ") { e.preventDefault(); pause(!paused); }
  };
  addEventListener("keydown", onKey);
  o.onclose = () => { clearTimeout(timer); removeEventListener("keydown", onKey); };
  $("#mClose", o).onclick = close;
  $("#mNext", o).onclick = next;
  $("#mPrev", o).onclick = prev;
  $("#mPrevS", o).onclick = () => { si--; i = 0; show(); };
  $("#mNextS", o).onclick = () => { si++; i = 0; show(); };
  $("#mPause", o).onclick = () => pause(!paused);
  $("#mMute", o).onclick = () => {
    muted = !muted;
    const vid = $("#mMedia video", o);
    if (vid) vid.muted = muted;
    $("#mMute", o).innerHTML = icon(muted ? "volume_off" : "volume_up");
    $("#mMute", o).title = muted ? "開啟聲音" : "靜音";
  };
  $("#mShare", o).onclick = () => { pause(true); createShareDialog({ ids: story().assets.map((a) => a.id), title: story().title }); };
  $("#mMedia", o).onclick = (e) => (e.offsetX < e.currentTarget.clientWidth / 3 ? prev() : next());
  show();
}

// ---- 檢視器 ----

const infoCache = new Map();
let miniMap = null;

// ---- photo editor (the same recipe as the Apple editor, Editor.swift) ----

const ED_PRESETS = ["原始", "鮮豔", "黑白", "復古", "冷調", "暖調", "褪色"];
const ED_RATIOS = [["自由", null], ["原始", -1], ["1:1", 1], ["4:3", 4 / 3], ["3:2", 3 / 2], ["16:9", 16 / 9]];
const ED_TOOLS = [["bright", "亮度"], ["contrast", "對比"], ["sat", "飽和度"], ["warmth", "色溫"]];
// Sliders run -100…100, 0 leaves the photo as it is; crop is 0…1 of the turned photo, origin top-left.
const freshEdit = () => ({ rot: 0, flipH: false, bright: 0, contrast: 0, sat: 0, warmth: 0, preset: 0, ratio: 0, crop: { x: 0, y: 0, w: 1, h: 1 } });
const editIsEmpty = ({ crop: c, ...e }) => ED_TOOLS.every(([k]) => !e[k]) && !e.rot && !e.flipH && !e.preset && c.x < 1e-3 && c.y < 1e-3 && c.w > 0.999 && c.h > 0.999;
const signed = (v) => (v > 0 ? "+" : "") + v;

// colorMatrix turns the edit's colour into one 3×4 matrix (rows r, g, b; the last column an offset in 0…255).
function colorMatrix(ed) {
  let m = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]];
  const then = (n) => (m = n.map((row) => [0, 1, 2, 3].map((j) => row[0] * m[0][j] + row[1] * m[1][j] + row[2] * m[2][j] + (j === 3 ? row[3] : 0))));
  const L = [0.2126, 0.7152, 0.0722];
  const sat = (s) => then([0, 1, 2].map((i) => [0, 1, 2].map((j) => (1 - s) * L[j] + (i === j ? s : 0)).concat(0)));
  const lift = (v) => then([[1, 0, 0, v], [0, 1, 0, v], [0, 0, 1, v]]);
  const contrast = (k) => then([[k, 0, 0, 128 * (1 - k)], [0, k, 0, 128 * (1 - k)], [0, 0, k, 128 * (1 - k)]]);
  // Positive towards amber, negative towards blue; 1 is about +2000 K on the Apple editor's scale.
  const warm = (w) => then([[1 + 0.1 * w, 0, 0, 0], [0, 1 + 0.02 * w, 0, 0], [0, 0, 1 - 0.14 * w, 0]]);
  sat(1 + ed.sat / 100);
  lift((ed.bright / 100) * 64);
  contrast(1 + ed.contrast / 200);
  if (ed.warmth) warm(ed.warmth / 100);
  switch (ED_PRESETS[ed.preset]) {
    case "鮮豔": sat(1.45); contrast(1.05); break;
    case "黑白": sat(0); contrast(1.08); break;
    case "復古": then([[0.393, 0.769, 0.189], [0.349, 0.686, 0.168], [0.272, 0.534, 0.131]].map((row, i) => row.map((v, j) => 0.7 * v + (i === j ? 0.3 : 0)).concat(0))); break;
    case "冷調": warm(-0.8); break;
    case "暖調": warm(0.8); break;
    case "褪色": sat(0.7); contrast(0.85); lift(12); break;
  }
  return m;
}

function colorize(c, ed) {
  const m = colorMatrix(ed);
  if (m.every((row, i) => row.every((v, j) => Math.abs(v - (i === j ? 1 : 0)) < 1e-6))) return;
  const img = c.getImageData(0, 0, c.canvas.width, c.canvas.height), p = img.data;
  const [[a, b, cc, d], [e, f, g, h], [i, j, k, l]] = m;
  for (let n = 0; n < p.length; n += 4) {
    const r = p[n], gr = p[n + 1], bl = p[n + 2];
    p[n] = a * r + b * gr + cc * bl + d; // Uint8ClampedArray clamps and rounds
    p[n + 1] = e * r + f * gr + g * bl + h;
    p[n + 2] = i * r + j * gr + k * bl + l;
  }
  c.putImageData(img, 0, 0);
}

// orientedCanvas draws img turned and flipped (as seen on screen), scaled so its long side is at most max.
function orientedCanvas(img, ed, max = Infinity) {
  const s = Math.min(1, max / Math.max(img.naturalWidth, img.naturalHeight));
  const w = Math.round(img.naturalWidth * s), h = Math.round(img.naturalHeight * s), swap = ed.rot % 180 !== 0;
  const cv = document.createElement("canvas");
  cv.width = swap ? h : w;
  cv.height = swap ? w : h;
  const c = cv.getContext("2d");
  c.translate(cv.width / 2, cv.height / 2);
  if (ed.flipH) c.scale(-1, 1);
  c.rotate((ed.rot * Math.PI) / 180);
  c.drawImage(img, -w / 2, -h / 2, w, h);
  return cv;
}

// resizeCrop moves one corner of s by (dx, dy); the opposite corner stays put. ratio (width / height) keeps its shape.
function resizeCrop(s, corner, dx, dy, aspect, ratio) {
  const left = corner % 2 === 0, top = corner < 2;
  const fx = left ? s.x + s.w : s.x, fy = top ? s.y + s.h : s.y;
  const x = Math.min(Math.max((left ? s.x : s.x + s.w) + dx, 0), 1), y = Math.min(Math.max((top ? s.y : s.y + s.h) + dy, 0), 1);
  let w = Math.max(Math.abs(x - fx), 0.08), h = Math.max(Math.abs(y - fy), 0.08);
  if (ratio) {
    h = (w * aspect) / ratio;
    const maxH = top ? fy : 1 - fy, maxW = left ? fx : 1 - fx;
    if (h > maxH) { h = maxH; w = (h * ratio) / aspect; }
    if (w > maxW) { w = maxW; h = (w * aspect) / ratio; }
  }
  return { x: left ? fx - w : fx, y: top ? fy - h : fy, w, h };
}

function openViewer(list, startIndex, { onChange = () => {}, deleted = false } = {}) {
  let idx = startIndex;
  let side = pref("viewerSide", "info") === "info" ? "info" : null; // null | "info" | "edit"
  let playMotion = false;
  let ed = freshEdit();
  const o = overlay(`<div class="vw" role="dialog" aria-modal="true" aria-label="相片檢視器"><div class="stg">
      <div class="media" id="vMedia"></div>
      <div class="bar"><button class="ib" id="vBack" title="返回">${icon("arrow_back")}</button><div class="t"><b id="vWhen"></b><small id="vWhere"></small></div><span class="grow"></span>
        <button class="ib" id="vMotion" title="播放動態相片" hidden>${icon("motion_photos_on")}</button>
        ${deleted ? `<button class="ib" id="vRestore" title="還原">${icon("restore")}</button>` : `<button class="ib" id="vShare" title="分享">${icon("share")}</button>
        <button class="ib" id="vFav" title="我的最愛">${icon("favorite")}</button><button class="ib" id="vAlb" title="加到相簿">${icon("add_photo_alternate")}</button>
        <button class="ib" id="vEdit" title="編輯">${icon("tune")}</button>`}
        <a class="ib" id="vDl" title="下載" download>${icon("download")}</a><button class="ib" id="vInfo" title="資訊">${icon("info")}</button>
        <button class="ib" id="vDel" title="${deleted ? "永久刪除" : "刪除"}">${icon(deleted ? "delete_forever" : "delete")}</button></div>
      <button class="nav glass" id="vPrev" aria-label="上一張">${icon("chevron_left")}</button><button class="nav glass r" id="vNext" aria-label="下一張">${icon("chevron_right")}</button>
      <div class="film glass" id="vFilm"></div></div>
    <aside class="side" id="vSide"></aside></div>`, "ph-vw-ov");
  const cur = () => list[idx];
  // Leaving the editor with changes asks first, as the Apple editor does.
  const mayLeave = async () => side !== "edit" || editIsEmpty(ed) || !!(await dialog({ title: "要捨棄編輯嗎？", text: "尚未儲存的變更將會遺失。", ok: "捨棄", danger: true }));
  // Browser back: this capture listener runs before the router; it holds the route until the edit is settled.
  const onHash = async (e) => {
    if (side !== "edit" || editIsEmpty(ed)) return;
    e.stopImmediatePropagation();
    const back = e.oldURL;
    if (await mayLeave()) { resetEd(); close(); dispatchEvent(new HashChangeEvent("hashchange")); }
    else history.pushState(null, "", back);
  };
  addEventListener("hashchange", onHash, true);
  const off = () => { removeEventListener("keydown", onKey); removeEventListener("hashchange", onHash, true); miniMap?.remove(); miniMap = null; };
  const close = () => { off(); o._close(); };
  o.onclose = off;
  o._mayClose = mayLeave;
  const go = async (i, force) => { if (i < 0 || i >= list.length || (!force && !(await mayLeave()))) return; idx = i; playMotion = false; resetEd(); render(); };
  const resetEd = () => (ed = freshEdit());

  function render() {
    const a = cur();
    if (!a) return close();
    const k = dayKey(a.takenAt);
    $("#vWhen", o).textContent = a.takenAt ? `${dayHead(k)} ${hm(a.takenAt)}` : baseName(a.path);
    $("#vWhere", o).textContent = a.place || baseName(a.path);
    $("#vPrev", o).hidden = idx <= 0;
    $("#vNext", o).hidden = idx >= list.length - 1;
    $("#vMotion", o).hidden = !a.motion || a.kind === "video";
    $("#vMotion", o).classList.toggle("on", playMotion);
    $("#vDl", o).href = apiURL(ApiPaths.photoOriginal(a.id));
    if ($("#vEdit", o)) $("#vEdit", o).hidden = a.kind === "video";
    if ($("#vFav", o)) {
      const fav = state.favs.has(a.id);
      $("#vFav", o).innerHTML = icon("favorite", fav ? "f" : "");
      $("#vFav", o).classList.toggle("fav-on", fav);
      $("#vFav", o).title = fav ? "從我的最愛移除" : "加到我的最愛";
    }
    const media = $("#vMedia", o);
    if (a.kind === "video") media.innerHTML = `<video src="${esc(apiURL(ApiPaths.photoOriginal(a.id)))}" controls autoplay playsinline></video>`;
    else if (playMotion) media.innerHTML = `<video src="${esc(apiURL(ApiPaths.photoMotion(a.id)))}" autoplay loop muted playsinline></video>`;
    else {
      // The thumbnail shows at once; the original replaces it when loaded (RAW/HEIC the browser can't draw keep the thumbnail).
      media.innerHTML = `<img id="vImg" src="${esc(thumbURL(a.id))}" alt="${esc(baseName(a.path))}">`;
      const full = new Image();
      full.onload = () => { const img = $("#vImg", o); if (img && cur() === a) img.src = full.src; };
      full.src = apiURL(ApiPaths.photoOriginal(a.id));
    }
    const lo = Math.max(0, Math.min(idx - 6, list.length - 13)), hi = Math.min(list.length, lo + 13);
    $("#vFilm", o).innerHTML = list.slice(lo, hi).map((x, j) => `<button class="${lo + j === idx ? "on" : ""}" data-i="${lo + j}" aria-label="第 ${lo + j + 1} 張">${x.thumbReady ? `<img src="${esc(thumbURL(x.id))}" alt="">` : ""}</button>`).join("");
    $$("#vFilm [data-i]", o).forEach((b) => (b.onclick = () => go(Number(b.dataset.i))));
    $("#vFilm", o).hidden = list.length < 2;
    renderSide();
  }

  async function renderSide() {
    const a = cur(), box = $("#vSide", o);
    o.firstElementChild.classList.toggle("open", !!side);
    $("#vInfo", o).classList.toggle("on", side === "info");
    $("#vInfo", o).innerHTML = icon("info", side === "info" ? "f" : "");
    $("#vEdit", o)?.classList.toggle("on", side === "edit");
    if (!side) { miniMap?.remove(); miniMap = null; return; }
    if (side === "edit") return renderEditor(a, box);
    const d = a.takenAt ? new Date(a.takenAt) : null;
    const tz = d ? `GMT${d.getTimezoneOffset() <= 0 ? "+" : "-"}${Math.abs(d.getTimezoneOffset()) / 60}` : "";
    const chips = (info) => {
      const c = info?.camera || {};
      return [c.f, c.shutter, c.iso, c.focal, a.kind === "video" ? fmtDur(a.durationMs) : "", a.width ? `${a.width}×${a.height}` : ""].filter(Boolean);
    };
    const html = (info) => {
      const folder = (info?.folder || "").split("/").join(" / ");
      return `<div class="big">${esc(d ? dayHead(dayKey(a.takenAt)) : "未知日期")}</div><div class="dim">${esc(d ? `${d.getFullYear()} · ${hm(a.takenAt)} · ${tz}` : "")}</div>
        ${info?.camera?.camera || chips(info).length ? `<div class="sideh">${icon(a.kind === "video" ? "videocam" : "photo_camera")}${esc(info?.camera?.camera || (a.kind === "video" ? "影片" : "相片"))}</div>
          <div class="exif">${chips(info).map((x) => `<span>${esc(x)}</span>`).join("")}</div>` : ""}
        ${a.lat != null ? `<div class="sideh">${icon("location_on")}${esc(a.place || `${a.lat.toFixed(4)}, ${a.lon.toFixed(4)}`)}</div><div class="minimap" id="vMap"></div>` : ""}
        ${info?.faces?.length || !deleted ? `<div class="sideh">${icon("face")}人物</div><div class="faces2">${(info?.faces || []).filter((f) => f.person).map((f) => `<a href="#/photos/person/${encodeURIComponent(f.person)}" data-close-viewer><img src="${esc(faceURL(f.person))}" alt="">${esc(f.name || "未命名")}</a>`).join("")}
          ${info?.faces?.length ? `<button id="vTag"><span class="add">${icon("add")}</span>標記</button>` : `<span class="dim" style="font-size:13px">${info ? "沒有偵測到人臉" : "…"}</span>`}</div>` : ""}
        ${!deleted ? `<div class="sideh">${icon("photo_album")}相簿</div><div class="albs">${(info?.albums || []).map((al) => `<a class="chip" href="#/photos/album/${encodeURIComponent(al.id)}" data-close-viewer>${esc(al.name)}</a>`).join("")}<button class="chip" id="vAlb2">${icon("add")}${info?.albums?.length ? "" : "加到相簿"}</button></div>` : ""}
        <div class="sideh">${icon("description")}檔案</div>
        <dl class="kv"><dt>名稱</dt><dd>${esc(baseName(a.path))}</dd><dt>大小</dt><dd>${fmtBytes(a.size)}</dd><dt>位置</dt><dd>${esc(folder || a.path)}</dd></dl>`;
    };
    box.innerHTML = html(infoCache.get(a.id));
    let info = infoCache.get(a.id);
    if (!info) {
      info = await api("GET", ApiPaths.photoInfo(a.id)).catch(() => null);
      if (info) infoCache.set(a.id, info);
      if (cur() !== a || side !== "info") return;
      box.innerHTML = html(info);
    }
    $$("[data-close-viewer]", box).forEach((l) => l.addEventListener("click", () => close()));
    $("#vAlb2", box)?.addEventListener("click", () => addToAlbumDialog([a.id], () => { infoCache.delete(a.id); renderSide(); }));
    $("#vTag", box)?.addEventListener("click", () => tagFaces(a, info, () => { infoCache.delete(a.id); renderSide(); }));
    if (a.lat != null) drawMiniMap($("#vMap", box), a);
  }

  // The photo shows whole on a canvas with the crop frame on top; the side panel holds crop, adjust and filters.
  function renderEditor(a, box) {
    miniMap?.remove(); miniMap = null;
    const media = $("#vMedia", o);
    media.innerHTML = `<div class="ph-ed-stage" id="edStage"><canvas id="edCv"></canvas><div class="ph-crop" id="edCrop">${[0, 1, 2, 3].map((c) => `<i data-c="${c}"></i>`).join("")}</div></div>`;
    const stage = $("#edStage", media), cv = $("#edCv", media), frame = $("#edCrop", media);
    const src = new Image();
    let base = null; // the turned photo, at most 1600 px, for the preview
    const aspect = () => base.width / base.height;
    // Fixed ratios follow the photo: a portrait photo gets 3:4 rather than 4:3.
    const ratioOf = (i) => { const r = ED_RATIOS[i][1]; return r == null ? null : r < 0 ? aspect() : aspect() < 1 && r !== 1 ? 1 / r : r; };
    const ratioLabel = ([l, r]) => (base && r > 0 && r !== 1 && aspect() < 1 ? l.split(":").reverse().join(":") : l);
    const applyRatio = () => {
      const r = base && ratioOf(ed.ratio);
      if (!r) return;
      let w = 1, h = aspect() / r;
      if (h > 1) { w = r / aspect(); h = 1; }
      ed.crop = { x: (1 - w) / 2, y: (1 - h) / 2, w, h };
    };
    const fit = () => {
      if (!base) return;
      const s = Math.min(media.clientWidth / base.width, media.clientHeight / base.height);
      stage.style.width = base.width * s + "px";
      stage.style.height = base.height * s + "px";
    };
    const placeCrop = () => Object.assign(frame.style, { left: ed.crop.x * 100 + "%", top: ed.crop.y * 100 + "%", width: ed.crop.w * 100 + "%", height: ed.crop.h * 100 + "%" });
    let queued = false;
    const paint = () => {
      if (queued || !base) return;
      queued = true;
      requestAnimationFrame(() => {
        queued = false;
        const c = cv.getContext("2d", { willReadFrequently: true });
        c.drawImage(base, 0, 0);
        colorize(c, ed);
        placeCrop();
        $("#edSave", box).disabled = editIsEmpty(ed);
      });
    };
    const reorient = () => { base = orientedCanvas(src, ed, 1600); cv.width = base.width; cv.height = base.height; fit(); paint(); };
    const ro = new ResizeObserver(() => (stage.isConnected ? fit() : ro.disconnect()));
    ro.observe(media);

    const draw = () => {
      box.innerHTML = `<div class="big">編輯相片</div><p class="dim" style="margin:4px 0 0">另存成新檔案，原檔不會被改動。</p>
        <div class="sideh">${icon("transform")}裁切與旋轉</div>
        <div class="ph-ed-chips">${ED_RATIOS.map((r, i) => `<button class="chip ${ed.ratio === i ? "on" : ""}" data-ratio="${i}" aria-pressed="${ed.ratio === i}">${ratioLabel(r)}</button>`).join("")}</div>
        <div class="ph-ed-btns"><button id="edRotL">${icon("rotate_left")}左轉</button><button id="edRotR">${icon("rotate_right")}右轉</button><button id="edFlip">${icon("flip")}翻轉</button></div>
        <div class="sideh">${icon("tune")}調整</div>
        ${ED_TOOLS.map(([f, l]) => `<div class="ph-ed-row"><label for="ed-${f}"><span>${l}</span><span class="mono" id="edv-${f}">${signed(ed[f])}</span></label><input type="range" min="-100" max="100" value="${ed[f]}" id="ed-${f}" data-f="${f}"></div>`).join("")}
        <div class="sideh">${icon("filter")}濾鏡</div>
        <div class="ph-ed-looks">${ED_PRESETS.map((p, i) => `<button class="${ed.preset === i ? "on" : ""}" data-look="${i}" aria-pressed="${ed.preset === i}"><canvas width="64" height="64"></canvas><span>${p}</span></button>`).join("")}</div>
        <div style="display:flex;gap:8px;margin-top:var(--pad)"><button class="btn ton" style="flex:1" id="edReset">重設</button><button class="btn pri" style="flex:1.4" id="edSave" ${editIsEmpty(ed) ? "disabled" : ""}>另存副本</button></div>`;
      $$("[data-ratio]", box).forEach((b) => (b.onclick = () => { ed.ratio = Number(b.dataset.ratio); applyRatio(); draw(); paint(); }));
      const turn = (deg) => { ed.rot = (ed.rot + deg) % 360; ed.crop = { x: 0, y: 0, w: 1, h: 1 }; reorient(); applyRatio(); draw(); };
      $("#edRotL", box).onclick = () => turn(270);
      $("#edRotR", box).onclick = () => turn(90);
      $("#edFlip", box).onclick = () => { ed.flipH = !ed.flipH; ed.crop.x = 1 - ed.crop.x - ed.crop.w; reorient(); };
      $$("input[type=range]", box).forEach((r) => (r.oninput = () => { ed[r.dataset.f] = Number(r.value); $("#edv-" + r.dataset.f, box).textContent = signed(ed[r.dataset.f]); paint(); }));
      $$("[data-look]", box).forEach((b) => (b.onclick = () => { ed.preset = Number(b.dataset.look); $$("[data-look]", box).forEach((x) => { x.classList.toggle("on", x === b); x.ariaPressed = x === b; }); paint(); }));
      $("#edReset", box).onclick = () => { resetEd(); reorient(); draw(); };
      $("#edSave", box).onclick = (e) => busy(e.currentTarget, save);
      drawLooks();
    };
    // Each look on a small square of the photo.
    const drawLooks = () => {
      if (!base) return;
      const s = Math.min(base.width, base.height);
      $$("[data-look] canvas", box).forEach((c, i) => {
        const x = c.getContext("2d", { willReadFrequently: true });
        x.drawImage(base, (base.width - s) / 2, (base.height - s) / 2, s, s, 0, 0, 64, 64);
        colorize(x, { ...freshEdit(), preset: i });
      });
    };

    frame.onpointerdown = (e) => {
      if (!base) return;
      e.preventDefault();
      frame.setPointerCapture(e.pointerId);
      const s = { ...ed.crop }, corner = e.target.dataset.c, x0 = e.clientX, y0 = e.clientY, W = stage.clientWidth, H = stage.clientHeight;
      frame.onpointermove = (m) => {
        const dx = (m.clientX - x0) / W, dy = (m.clientY - y0) / H;
        ed.crop = corner == null
          ? { ...s, x: Math.min(Math.max(s.x + dx, 0), 1 - s.w), y: Math.min(Math.max(s.y + dy, 0), 1 - s.h) }
          : resizeCrop(s, Number(corner), dx, dy, aspect(), ratioOf(ed.ratio));
        placeCrop();
        $("#edSave", box).disabled = editIsEmpty(ed);
      };
      frame.onpointerup = frame.onpointercancel = () => (frame.onpointermove = null);
    };

    async function save() {
      if (!src.naturalWidth) throw new Error("相片還在載入");
      const full = orientedCanvas(src, ed);
      const r = { x: Math.round(ed.crop.x * full.width), y: Math.round(ed.crop.y * full.height), w: Math.max(1, Math.round(ed.crop.w * full.width)), h: Math.max(1, Math.round(ed.crop.h * full.height)) };
      const out = document.createElement("canvas");
      out.width = r.w; out.height = r.h;
      const c = out.getContext("2d", { willReadFrequently: true });
      c.drawImage(full, r.x, r.y, r.w, r.h, 0, 0, r.w, r.h);
      colorize(c, ed);
      let blob = await new Promise((res) => out.toBlob(res, "image/jpeg", 0.92));
      if (!blob) throw new Error("無法產生編輯後的相片，相片可能太大");
      // A JPEG original lends the copy its EXIF (date, GPS, camera); the browser has it cached from the preview.
      if (/\.jpe?g$/i.test(a.path)) {
        const orig = await fetch(src.src).then((r) => (r.ok ? r.arrayBuffer() : null)).catch(() => null);
        if (orig) blob = new Blob([copyExif(new Uint8Array(orig), new Uint8Array(await blob.arrayBuffer()))], { type: "image/jpeg" });
      }
      const stem = baseName(a.path).replace(/\.[^.]+$/, "");
      const dir = a.path.includes("/") ? a.path.slice(0, a.path.lastIndexOf("/") + 1) : "";
      // rename: a second edit becomes "-edited (1).jpg" instead of failing; X-Mtime keeps the capture date for the timeline.
      const res = await fetch(apiURL(ApiPaths.fileUpload, { lib: a.libraryId, path: `${dir}${stem}-edited.jpg`, rename: "1" }), {
        method: "PUT",
        headers: { ...(session.token ? { Authorization: "Bearer " + session.token } : {}), "Content-Type": "image/jpeg", ...(a.takenAt ? { "X-Mtime": String(Date.parse(a.takenAt)) } : {}) },
        body: blob,
      });
      if (!res.ok) throw new Error((await res.json().catch(() => null))?.error || `儲存失敗 (${res.status})`);
      const saved = await res.json().catch(() => null);
      toast(`已另存為 ${saved?.name || `${stem}-edited.jpg`}`);
      side = "info";
      resetEd();
      render();
    }

    draw();
    src.onload = () => { if (cur() !== a || side !== "edit") return; reorient(); applyRatio(); placeCrop(); drawLooks(); };
    src.onerror = () => { media.innerHTML = `<div class="ph-map-off">${icon("error")}瀏覽器無法開啟這種相片格式</div>`; };
    src.src = apiURL(ApiPaths.photoOriginal(a.id));
  }

  $("#vBack", o).onclick = async () => (await mayLeave()) && close();
  $("#vPrev", o).onclick = () => go(idx - 1);
  $("#vNext", o).onclick = () => go(idx + 1);
  $("#vMotion", o).onclick = () => { playMotion = !playMotion; render(); };
  $("#vInfo", o).onclick = async () => {
    if (!(await mayLeave())) return;
    const editing = side === "edit";
    side = side === "info" ? null : "info";
    setPref("viewerSide", side || "none");
    if (editing) { resetEd(); render(); } else renderSide();
  };
  $("#vEdit", o)?.addEventListener("click", async () => { if (!(await mayLeave())) return; side = side === "edit" ? "info" : "edit"; resetEd(); render(); });
  $("#vShare", o)?.addEventListener("click", () => createShareDialog({ ids: [cur().id], title: baseName(cur().path) }));
  $("#vAlb", o)?.addEventListener("click", () => addToAlbumDialog([cur().id], () => { infoCache.delete(cur().id); renderSide(); }));
  $("#vFav", o)?.addEventListener("click", (e) => busy(e.currentTarget, async () => {
    const a = cur(), fav = state.favs.has(a.id);
    await api(fav ? "DELETE" : "PUT", fav ? ApiPaths.photoFavoriteDelete(a.id) : ApiPaths.photoFavoritePut(a.id));
    if (fav) state.favs.delete(a.id); else state.favs.add(a.id);
    render();
    onChange();
  }));
  const removeCur = () => {
    list.splice(idx, 1);
    onChange();
    if (!list.length) close(); else go(Math.min(idx, list.length - 1), true);
  };
  $("#vRestore", o)?.addEventListener("click", (e) => busy(e.currentTarget, async () => {
    await api("POST", ApiPaths.photoRestore(cur().id));
    toast("已還原到原本的資料夾");
    removeCur();
  }));
  $("#vDel", o).onclick = (e) => busy(e.currentTarget, async () => {
    const a = cur();
    if (deleted) {
      if (!(await dialog({ title: "永久刪除這個項目？", text: "檔案會從 NAS 移除，無法復原。", ok: "永久刪除", danger: true }))) return;
      await api("DELETE", ApiPaths.photoDelete(a.id), null, { permanent: "1" });
      toast("已永久刪除");
    } else {
      await api("DELETE", ApiPaths.photoDelete(a.id));
      toast("已移到最近刪除", false, { label: "復原", run: () => api("POST", ApiPaths.photoRestore(a.id)).then(() => dispatchEvent(new HashChangeEvent("hashchange"))) });
    }
    removeCur();
  });
  const onKey = (e) => {
    if ($("#dlg")?.open || e.target.closest("input,textarea,select") || o !== $$(".ph-overlay").pop()) return;
    if (e.key === "ArrowLeft") go(idx - 1);
    else if (e.key === "ArrowRight") go(idx + 1);
    else if (e.key === "i") $("#vInfo", o).click();
    else if (e.key === "f" && !deleted) $("#vFav", o)?.click();
  };
  addEventListener("keydown", onKey);
  render();
}

// The info panel's small map: one pin, not interactive (the 地點 page is the map to explore).
async function drawMiniMap(box, a) {
  let gl;
  try { gl = await loadMapLibre(); } catch {
    box.innerHTML = `<div class="ph-map-off">${icon("cloud_off")}地圖載入失敗</div>`;
    return;
  }
  const style = await mapStyle();
  if (!box.isConnected) return;
  miniMap?.remove();
  miniMap = new gl.Map({ container: box, style, center: [a.lon, a.lat], zoom: 11, interactive: false, attributionControl: false });
  new gl.Marker({ element: pinEl(a, 1, true), anchor: "bottom" }).setLngLat([a.lon, a.lat]).addTo(miniMap);
  box.onclick = () => window.open(`https://www.openstreetmap.org/?mlat=${a.lat}&mlon=${a.lon}#map=15/${a.lat}/${a.lon}`, "_blank", "noopener");
  box.title = "在 OpenStreetMap 開啟";
}

// 標記: say who each face in the photo is — someone already named, or a new name.
async function tagFaces(a, info, done) {
  const people = (await api("GET", ApiPaths.people).catch(() => ({ people: [] }))).people.filter((p) => p.name);
  await sheet(`<h3>這張相片裡是誰？</h3><p>選一個已命名的人，或輸入新名字。</p>
    <datalist id="tagNames">${people.map((p) => `<option value="${esc(p.name)}">`).join("")}</datalist>
    ${info.faces.map((f, i) => `<label class="ph-tag">${f.person ? `<img src="${esc(faceURL(f.person))}" alt="">` : `<span class="noimg">${icon("face")}</span>`}
      <input name="f${i}" list="tagNames" value="${esc(f.name)}" placeholder="未命名" autocomplete="off"></label>`).join("")}
    <div class="row"><button type="button" class="btn txt" data-close>取消</button><button type="submit" class="btn pri">儲存</button></div>`, (form, close) => {
    form.onsubmit = (e) => {
      e.preventDefault();
      busy(form.querySelector("[type=submit]"), async () => {
        for (const [i, f] of info.faces.entries()) {
          const name = form.elements["f" + i].value.trim();
          if (!name || name === f.name) continue;
          const known = people.find((p) => p.name === name);
          // An unnamed group of faces just gets the name; a named one keeps its name and this face moves.
          if (known) await api("PUT", ApiPaths.faceAssign(f.id), { person: known.id });
          else if (f.person && !f.name) await api("PUT", ApiPaths.personUpdate(f.person), { name });
          else await api("PUT", ApiPaths.faceAssign(f.id), { name });
        }
        toast("已更新人物");
        close();
        done();
      });
    };
  });
}
