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
async function folderStep(path = "") {
  const wz = $("#wz");
  const picked = new Map(); // path -> folder name
  let f;
  try {
    f = await api("GET", "/admin/folders" + (path ? "?path=" + encodeURIComponent(path) : ""));
  } catch (e) {
    toast(e.message, true);
    if (path) return folderStep(); // a typed path that doesn't open: back to the start
    f = { path: "", parent: "", root: "/media", dirs: [] };
  }
  const haveLibs = (await api("GET", ApiPaths.libraries).catch(() => [])).length > 0;
  const empty = !f.dirs.length;
  const here = f.path.split(/[\\/]/).filter(Boolean).pop() || f.path;
  const hereAddable = f.path && !f.library && f.path !== f.root; // the media root itself is a mount, not a library
  wz.innerHTML = `${head(0, "選擇要加入的資料夾","Neko Cloud 會為這些資料夾裡的檔案和相片建立索引。檔案會留在原來的位置，不會被移動或複製。")}
    <div class="wz-path">
      <button type="button" class="ib" id="wzUp" ${f.parent ? "" : "disabled"} aria-label="上一層" title="上一層">${icon("arrow_upward")}</button>
      <span class="mono" title="${esc(f.path)}">${esc(shortPath(f.path))}</span>
      ${f.library ? `<span class="tag">${icon("check", "f")}已加入</span>` : ""}
    </div>
    ${empty ? emptyHTML(f) : `<ul class="wz-list" role="list">${f.dirs.map((d, i) => `<li>
        <label class="check ${d.library ? "off" : ""}"><input type="checkbox" data-i="${i}" ${d.library ? "checked disabled" : ""}>
          ${icon("folder", "f")}<span class="n">${esc(d.name)}</span>${d.library ? `<span class="tag" title="儲存空間「${esc(d.library)}」">已加入</span>` : ""}</label>
        <button type="button" class="ib" data-open="${i}" aria-label="開啟 ${esc(d.name)}" title="開啟">${icon("chevron_right")}</button></li>`).join("")}</ul>`}
    <details class="wz-manual"><summary>${icon("chevron_right")}輸入完整路徑</summary>
      <form id="wzGo"><input type="text" class="mono" name="p" placeholder="/volume1/photo" aria-label="伺服器上的資料夾路徑" required><button class="btn ton">開啟</button></form></details>
    <label class="check"><input type="checkbox" id="wzPhotos" checked>把相片和影片顯示在「相片」</label>
    <button class="btn pri" id="wzAdd"></button>
    <button type="button" class="btn txt" id="wzSkip">稍後再設定</button>`;

  const addBtn = $("#wzAdd");
  // Nothing ticked: add the folder you're in, or move on if a library already exists.
  const sync = () => {
    addBtn.textContent = picked.size ? `加入 ${picked.size} 個資料夾` : hereAddable ? `加入「${here}」` : haveLibs ? "下一步" : "勾選至少一個資料夾";
    addBtn.disabled = !picked.size && !hereAddable && !haveLibs;
  };
  sync();
  $$("[data-i]", wz).forEach((c) => (c.onchange = () => {
    const d = f.dirs[c.dataset.i];
    c.checked ? picked.set(d.path, d.name) : picked.delete(d.path);
    sync();
  }));
  $$("[data-open]", wz).forEach((b) => (b.onclick = () => folderStep(f.dirs[b.dataset.open].path)));
  $("#wzUp").onclick = () => folderStep(f.parent);
  $("#wzRefresh")?.addEventListener("click", (ev) => busy(ev.currentTarget, () => folderStep(path)));
  $("#wzGo").onsubmit = (ev) => { ev.preventDefault(); folderStep(ev.target.elements.p.value.trim()); };
  $("#wzSkip").onclick = finish;
  addBtn.onclick = () => {
    if (!picked.size && hereAddable) picked.set(f.path, here);
    picked.size ? addAll() : deviceStep();
  };

  function addAll() {
    busy(addBtn, async () => {
      const photos = $("#wzPhotos").checked, failed = [];
      for (const [p, name] of picked) {
        // A name already taken by another library gets the parent folder in front.
        try { await api("POST", "/admin/libraries", { name, path: p, photos }); }
        catch { try { await api("POST", "/admin/libraries", { name: `${name}（${p}）`.slice(0, 100), path: p, photos }); } catch (e) { failed.push(`${name}：${e.message}`); } }
      }
      dispatchEvent(new Event("neko:libraries"));
      if (failed.length) return toast("無法加入 " + failed.join("、"), true);
      deviceStep(); // the ticked step 1 says it worked
    });
  }
}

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
  const addr = location.origin;
  wz.innerHTML = `${head(1, "連接你的裝置", "在手機和電腦安裝 Neko Cloud App，就能備份相片、瀏覽檔案。")}
    <ul class="wz-dev" role="list">
      <li>${icon("smartphone")}<div class="t"><b>手機與平板</b><span>在 App 選「掃描 QR Code」，不必輸入位址和密碼。</span></div>
        <button type="button" class="btn ton sm" id="wzPair">顯示 QR Code</button></li>
      <li>${icon("laptop_mac")}<div class="t"><b>電腦與瀏覽器</b><span>輸入這個位址：</span><span class="mono">${esc(addr)}</span></div>
        <button type="button" class="btn ton sm" id="wzCopy">複製位址</button></li>
      <li>${icon("public")}<div class="t"><b>在外面也能連線</b><span>用 Tailscale 或自己的網域，離開家裡也能備份和分享。</span></div>
        <a class="btn ton sm" href="#/admin/connect">設定</a></li>
    </ul>
    <button class="btn pri" id="wzDone">完成，開始使用</button>
    <button type="button" class="btn txt" id="wzBack">${icon("arrow_back")}回到資料夾</button>`;
  $("#wzPair").onclick = () => openPairDialog();
  $("#wzCopy").onclick = () => navigator.clipboard?.writeText(addr).then(() => toast("已複製位址"), () => toast(addr)) ?? toast(addr);
  $("#wzBack").onclick = () => folderStep();
  $("#wzDone").onclick = finish;
}

async function finish() {
  const libs = await api("GET", ApiPaths.libraries).catch(() => []);
  location.hash = libs.some((l) => l.photos) ? "#/photos" : "#/";
}
