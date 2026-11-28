// First-run setup, right after the admin account exists: pick the folders to serve, then connect devices.
// Shown full-screen in #gate at #/welcome; admins can reopen it from 總覽 any time.
import { $, $$, esc, icon, api, busy, toast } from "./core.js";
import { ApiPaths } from "./contract.js";
import { openPairDialog } from "./connect.js";

const steps = ["選擇資料夾", "連接裝置"];

export async function renderWelcome() {
  $("#app").hidden = true;
  const gate = $("#gate");
  gate.hidden = false;
  gate.innerHTML = `<div class="login welcome"><div class="orb o1"></div><div class="orb o2"></div><div class="orb o3"></div><div class="card2 glass" id="wz"></div></div>`;
  await folderStep();
}

const head = (n, title, sub) => `<ol class="wz-steps" aria-label="設定步驟">${steps.map((s, i) =>
  `<li class="${i < n ? "done" : i === n ? "on" : ""}" ${i === n ? 'aria-current="step"' : ""}><span class="dot">${i < n ? icon("check") : i + 1}</span>${esc(s)}</li>`).join("")}</ol>
  <h1>${esc(title)}</h1><p>${sub}</p>`;

// ---- step 1: folders ----
// Ticked folders survive moving between folders, so one pass can pick from several places.
const picked = new Map(); // path -> folder name
const baseName = (p) => p.split(/[\\/]/).filter(Boolean).pop() || p;
const within = (child, parent) => child !== parent && child.startsWith(parent.replace(/[\\/]$/, "") + (parent.includes("\\") ? "\\" : "/"));

async function folderStep(path = "") {
  const wz = $("#wz");
  let f;
  try {
    f = await api("GET", "/admin/folders" + (path ? "?path=" + encodeURIComponent(path) : ""));
  } catch (e) {
    toast(e.message, true);
    if (path) return folderStep(); // a folder that no longer opens: back to the start
    f = { path: "", parent: "", root: "/media", dirs: [] };
  }
  const libs = await api("GET", "/admin/libraries").catch(() => []);
  const haveLibs = libs.length > 0;
  // Why a folder can't be picked: it nests with an existing library (the server refuses that too).
  const blocked = (p) => {
    const l = libs.find((l) => within(p, l.path) || within(l.path, p));
    return l && (within(p, l.path) ? `在「${l.name}」裡` : "包含已加入的資料夾");
  };
  const empty = !f.dirs.length;
  const hereAddable = f.path && !f.library && f.path !== f.root && !blocked(f.path); // the media root itself is a mount, not a library
  wz.innerHTML = `${head(0, "選擇要加入的資料夾", "可以從不同位置勾選多個資料夾。Neko Cloud 會為裡面的檔案和相片建立索引，檔案會留在原來的位置，不會被移動或複製。")}
    <div class="wz-path">
      <button type="button" class="ib" id="wzUp" ${f.parent ? "" : "disabled"} aria-label="上一層" title="上一層">${icon("arrow_upward")}</button>
      <nav class="wz-crumbs" aria-label="目前位置" title="${esc(f.path)}">${crumbs(f.path).map(([p, n], i, all) => i === all.length - 1
        ? `<span aria-current="location">${esc(n)}</span>` : `<button type="button" data-go="${esc(p)}">${esc(n)}</button><span class="sep" aria-hidden="true">›</span>`).join("")}</nav>
      ${f.library ? `<span class="tag">已加入</span>` : hereAddable ? `<label class="check here"><input type="checkbox" id="wzHere" ${picked.has(f.path) ? "checked" : ""}>選取這個資料夾</label>` : ""}
    </div>
    ${empty ? emptyHTML(f) : `<ul class="wz-list" role="list">${f.dirs.map((d, i) => { const why = !d.library && blocked(d.path); return `<li class="${d.library || why ? "off" : ""}">
        <label class="pick"><input type="checkbox" data-i="${i}" aria-label="選取 ${esc(d.name)}" ${d.library || picked.has(d.path) ? "checked" : ""} ${d.library || why ? "disabled" : ""}></label>
        <button type="button" class="go" data-open="${i}" title="開啟 ${esc(d.name)}">${icon("folder", "f")}<span class="n">${esc(d.name)}</span>${d.library ? `<span class="tag" title="儲存空間「${esc(d.library)}」">已加入</span>` : why ? `<span class="tag">${esc(why)}</span>` : ""}${icon("chevron_right", "c")}</button></li>`; }).join("")}</ul>`}
    <div class="wz-picked" id="wzPicked" aria-live="polite"></div>
    <label class="check"><input type="checkbox" id="wzPhotos" checked>把相片和影片顯示在「相片」</label>
    <button class="btn pri" id="wzAdd"></button>
    <button type="button" class="btn txt" id="wzSkip">稍後再設定</button>`;

  const addBtn = $("#wzAdd");
  const sync = () => {
    addBtn.textContent = picked.size ? `加入 ${picked.size} 個資料夾` : haveLibs ? "下一步" : "勾選至少一個資料夾";
    addBtn.disabled = !picked.size && !haveLibs;
    $("#wzPicked").innerHTML = picked.size ? `<b>已選取 ${picked.size} 個</b><ul role="list">${[...picked].map(([p, name]) =>
      `<li title="${esc(p)}"><span class="n">${esc(name)}</span><span class="mono">${esc(shortPath(p))}</span>
        <button type="button" class="ib" data-rm="${esc(p)}" aria-label="取消選取 ${esc(name)}" title="取消選取">${icon("close")}</button></li>`).join("")}</ul>` : "";
    $$("[data-rm]", wz).forEach((b) => (b.onclick = () => {
      picked.delete(b.dataset.rm);
      const box = f.dirs.findIndex((d) => d.path === b.dataset.rm);
      if (box >= 0) $(`[data-i="${box}"]`, wz).checked = false;
      if (b.dataset.rm === f.path && $("#wzHere")) $("#wzHere").checked = false;
      sync();
    }));
  };
  sync();
  // false when it nests with a folder already picked: the same files would be indexed twice.
  const pick = (p, name) => {
    const clash = [...picked.keys()].find((q) => within(p, q) || within(q, p));
    if (clash) return toast(`「${name}」和已選取的「${picked.get(clash)}」是上下層，只能選其中一個`, true), false;
    picked.set(p, name);
    return true;
  };
  const toggle = (box, p, name) => { if (!box.checked) picked.delete(p); else if (!pick(p, name)) box.checked = false; sync(); };
  $$("[data-i]", wz).forEach((c) => (c.onchange = () => toggle(c, f.dirs[c.dataset.i].path, f.dirs[c.dataset.i].name)));
  $("#wzHere")?.addEventListener("change", (ev) => toggle(ev.target, f.path, baseName(f.path)));
  $$("[data-open]", wz).forEach((b) => (b.onclick = () => folderStep(f.dirs[b.dataset.open].path)));
  $("#wzUp").onclick = () => folderStep(f.parent);
  $$("[data-go]", wz).forEach((b) => (b.onclick = () => folderStep(b.dataset.go)));
  const nav = $(".wz-crumbs", wz);
  nav.scrollLeft = nav.scrollWidth; // deep paths: keep the current folder in view
  $("#wzRefresh")?.addEventListener("click", (ev) => busy(ev.currentTarget, () => folderStep(path)));
  $("#wzSkip").onclick = finish;
  addBtn.onclick = () => (picked.size ? addAll() : deviceStep());

  function addAll() {
    busy(addBtn, async () => {
      const photos = $("#wzPhotos").checked, failed = [];
      for (const [p, name] of [...picked]) {
        // A name already taken by another library gets the path after it.
        try { await api("POST", "/admin/libraries", { name, path: p, photos }); picked.delete(p); }
        catch {
          try { await api("POST", "/admin/libraries", { name: `${name}（${p}）`.slice(0, 100), path: p, photos }); picked.delete(p); }
          catch (e) { failed.push(`${name}：${e.message}`); }
        }
      }
      dispatchEvent(new Event("neko:libraries"));
      if (failed.length) { sync(); return toast("無法加入 " + failed.join("、"), true); } // the added ones are off the list; retry keeps the rest
      deviceStep(); // the ticked step 1 says it worked
    });
  }
}

// Each step from the top of the disk to p, as [path, label]: "/media/photos" -> "/", "media", "photos".
const crumbs = (p) => {
  if (!p) return [["", "—"]];
  const win = /^[A-Za-z]:/.test(p);
  const seg = p.split(/[\\/]/).filter(Boolean);
  const out = win ? [] : [["/", "/"]];
  seg.forEach((s, i) => out.push([win ? seg.slice(0, i + 1).join("\\") + (i ? "" : "\\") : "/" + seg.slice(0, i + 1).join("/"), s]));
  return out;
};

// The end of a path is the part that tells folders apart: keep the last two segments.
const shortPath = (p) => {
  const seg = p.split(/[\\/]/).filter(Boolean);
  return seg.length > 3 ? "…/" + seg.slice(-2).join("/") : p || "—";
};

function emptyHTML(f) {
  const atRoot = f.path === f.root;
  return `<div class="wz-empty">${icon("folder_off")}
    <b>${atRoot ? `${esc(f.root)} 裡還沒有資料夾` : "這裡沒有子資料夾"}</b>
    ${atRoot ? `<span>用 Docker 安裝時，把 NAS 上的資料夾掛載到容器的 <code>${esc(f.root)}</code>。在 <code>.env</code> 設定 <code>NEKO_MEDIA=/你的/資料夾</code>，再執行 <code>docker compose up -d</code>。</span>
      <button type="button" class="btn ton sm" id="wzRefresh">${icon("refresh")}重新整理</button>` : ""}
  </div>`;
}

// ---- step 2: devices ----
function deviceStep() {
  const wz = $("#wz");
  $("#toast").className = ""; // a warning from the folder step doesn't belong on this one
  const addr = location.origin;
  wz.innerHTML = `${head(1, "連接你的裝置", "在手機和電腦安裝 Neko Cloud App，就能備份相片、瀏覽檔案。")}
    <ul class="wz-dev" role="list">
      <li>${icon("smartphone")}<div class="t"><b>手機與平板</b><span>在 App 選「掃描 QR Code」，不必輸入位址和密碼。</span></div>
        <button type="button" class="btn ton sm" id="wzPair">顯示 QR Code</button></li>
      <li>${icon("laptop_mac")}<div class="t"><b>電腦與瀏覽器</b><span>輸入這個位址：</span><span class="mono">${esc(addr)}</span></div>
        <button type="button" class="btn ton sm" id="wzCopy">複製位址</button></li>
      <li>${icon("public")}<div class="t"><b>在外面也能連線</b><span>${location.protocol === "https:"
        ? `你目前正透過 <span class="mono">${esc(addr)}</span> 連線；若要讓手機掃碼也帶入外網登入，請先在此儲存外網網址。`
        : "用 Tailscale 或自己的網域，離開家裡也能備份和分享。"}</span></div>
        <a class="btn ton sm" href="#/admin/connect">設定</a></li>
    </ul>
    <button class="btn pri" id="wzDone">完成，開始使用</button>
    <button type="button" class="btn txt" id="wzBack">${icon("arrow_back")}回到資料夾</button>`;
  $("#wzPair").onclick = () => openPairDialog();
  $("#wzCopy").onclick = () => navigator.clipboard?.writeText(addr).then(() => toast("已複製位址"), () => toast(addr)) ?? toast(addr);
  $("#wzBack").onclick = () => { $("#toast").className = ""; folderStep(); };
  $("#wzDone").onclick = finish;
}

async function finish() {
  const libs = await api("GET", ApiPaths.libraries).catch(() => []);
  location.hash = libs.some((l) => l.photos) ? "#/photos" : "#/";
}
