// 管理: overview, storage, remote access, users and the job queue (admins only).
import { $, $$, esc, api, toast, busy, dialog, fmtBytes, fmtTime, since, session, nav, every } from "./core.js";
import { connectPage } from "./connect.js";
import { mountUpdates } from "./updates.js";

function meter(used, total) {
  const pct = total ? used / total : 0;
  const on = Math.round(pct * 24);
  const cls = pct > 0.95 ? "full" : pct > 0.85 ? "hot" : "";
  return `<div class="meter ${cls}" role="meter" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${Math.round(pct * 100)}" aria-label="已使用 ${Math.round(pct * 100)}%">${"<i class=on></i>".repeat(on)}${"<i></i>".repeat(24 - on)}</div>`;
}

let entered = false; // bays slide in once per page load, not on every refresh
function bay(s, i, activeLibs, withDelete) {
  const used = s.total - s.free;
  const scanning = activeLibs.has(s.id);
  const led = !s.available ? "bad" : scanning ? "busy" : "ok";
  return `<div class="bay ${s.available ? "" : "offline"} ${entered ? "" : "enter"}" style="--i:${i}">
    <div class="latch"><span class="led ${led}" title="${!s.available ? "資料夾無法存取" : scanning ? "正在掃描" : "正常"}"></span></div>
    <div class="name">${esc(s.name)}<small title="${esc(s.path)}">${esc(s.path)}</small></div>
    ${s.available ? meter(used, s.total) : `<div class="dim offmsg">資料夾無法存取，請確認磁碟已掛載</div>`}
    <div class="cap">${s.available ? `<b>${fmtBytes(used)}</b> / ${fmtBytes(s.total)}<br><span class="dim">${s.assets.toLocaleString("zh-TW")} 張相片與影片</span>` : ""}</div>
    <div class="bay-actions">
      <button class="btn out sm" data-scan="${esc(s.id)}" ${s.available ? "" : "disabled"}>${scanning ? "掃描中…" : "重新掃描"}</button>
      ${withDelete ? `<button class="btn out sm bad-t" data-del="${esc(s.id)}" data-name="${esc(s.name)}">移除</button>` : ""}
    </div>
  </div>`;
}

function activeScans(jobs) {
  return new Set(jobs.filter((j) => j.kind === "scan_library" && (j.status === "queued" || j.status === "running"))
    .map((j) => { try { return JSON.parse(j.payload).library; } catch { return ""; } }));
}

function wireBays(view, refresh) {
  entered = true;
  view.querySelectorAll("[data-scan]").forEach((b) => (b.onclick = () => busy(b, async () => {
    await api("POST", `/admin/libraries/${b.dataset.scan}/scan`);
    toast("已排入掃描");
    await refresh();
  })));
  view.querySelectorAll("[data-del]").forEach((b) => (b.onclick = async () => {
    const ok = await dialog({ title: `移除「${b.dataset.name}」？`, text: "只會移除 Neko Cloud 的索引、縮圖與相簿裡的這些相片。硬碟上的檔案不會被刪除。", ok: "移除儲存空間", danger: true });
    if (ok) busy(b, async () => { await api("DELETE", `/admin/libraries/${b.dataset.del}`); toast("已移除"); await refresh(); });
  }));
}

const page = (view, title, sub, body) => {
  view.innerHTML = `<div class="head"><div class="ptitle">${esc(title)}</div>${sub ? `<span class="psub">${sub}</span>` : ""}</div><div class="scroll admin">${body}</div>`;
  return $(".scroll", view);
};

async function overview(view) {
  const draw = async () => {
    const g = nav.gen;
    const [sys, jobs] = await Promise.all([api("GET", "/admin/system"), api("GET", "/admin/jobs")]);
    if (g !== nav.gen) return;
    const active = activeScans(jobs);
    const online = sys.workers.filter((w) => w.online);
    const failed = jobs.filter((j) => j.status === "failed");
    const anyOffline = sys.storage.some((s) => !s.available);
    $("#sysLed").className = "led " + (failed.length || anyOffline ? "warn" : online.length ? "ok" : "bad");
    page(view, "總覽", `${esc(sys.database)} · ${esc(sys.os)} · 已運作 ${since(sys.startedAt)}`, `
      <div class="bays">${sys.storage.length ? sys.storage.map((s, i) => bay(s, i, active, false)).join("")
        : `<div class="bay empty">還沒有儲存空間。<a href="#/welcome">選擇 NAS 上的資料夾</a>，Neko Cloud 會開始索引裡面的檔案和相片。</div>`}</div>
      <h2>狀態</h2>
      <div class="readouts">
        <div><div class="label">相片與影片</div><div class="value">${sys.counts.assets.toLocaleString("zh-TW")}</div></div>
        <div><div class="label">排隊中</div><div class="value">${(sys.jobs.queued + sys.jobs.running).toLocaleString("zh-TW")}</div></div>
        <div><div class="label">失敗的工作</div><div class="value" style="color:${sys.jobs.failed ? "var(--bad)" : "inherit"}">${sys.jobs.failed}</div></div>
        <div><div class="label">使用者</div><div class="value">${sys.counts.users}</div></div>
      </div>
      <h2>背景程式</h2>
      <div class="lights">${sys.workers.length ? sys.workers.map((w) => `<span><i class="led ${w.online ? "ok" : "bad"}"></i>${esc(w.name)}${w.version ? ` <span class="dim">v${esc(w.version)}</span>` : ""} <span class="dim">${w.online ? "運作中" : "最後回報 " + fmtTime(w.lastSeen)}</span></span>`).join("")
        : `<span><i class="led bad"></i>沒有背景程式在運作，縮圖與掃描不會進行。請啟動 NEKO_ROLE=worker 或 all。</span>`}</div>
      ${failed.length ? `<h2>需要處理</h2>${jobsTable(failed.slice(0, 5))}<p><a href="#/admin/jobs">查看全部工作</a></p>` : ""}`);
    wireBays(view, draw);
  };
  every(draw, 5000);
  await draw();
}

async function storage(view) {
  const body = page(view, "儲存空間", "每個儲存空間對應伺服器上的一個資料夾，Neko Cloud 不會搬動或改寫裡面的檔案。", `
    <form class="form-row" id="addLib" novalidate>
      <label>名稱<input type="text" name="name" required placeholder="家庭相片"></label>
      <label>伺服器上的資料夾<input type="text" class="mono" name="path" required placeholder="/volume1/photo"></label>
      <label>擁有者<select name="owner"><option value="">只有管理員</option></select></label>
      <label class="check"><input type="checkbox" name="photos" checked>索引相片與影片</label>
      <button class="btn pri">新增儲存空間</button>
    </form>
    <p class="field-err" id="libErr"></p>
    <div class="bays" id="bayList"></div>`);
  const draw = async () => {
    const g = nav.gen;
    const [sys, jobs] = await Promise.all([api("GET", "/admin/system"), api("GET", "/admin/jobs")]);
    if (g !== nav.gen) return;
    const active = activeScans(jobs);
    $("#bayList").innerHTML = sys.storage.length ? sys.storage.map((s, i) => bay(s, i, active, true)).join("")
      : `<div class="bay empty">還沒有儲存空間。</div>`;
    wireBays(body, draw);
  };
  const form = $("#addLib");
  // Only the owner (and admins) see a library; the owner can let others in from 檔案 → 共用.
  api("GET", "/admin/users").then((us) => form.owner.insertAdjacentHTML("beforeend",
    us.filter((u) => !u.isAdmin).map((u) => `<option value="${esc(u.id)}">${esc(u.username)}</option>`).join(""))).catch(() => {});
  form.onsubmit = (ev) => {
    ev.preventDefault();
    const fd = new FormData(form);
    $("#libErr").textContent = "";
    busy(form.querySelector("button"), async () => {
      try {
        await api("POST", "/admin/libraries", { name: fd.get("name"), path: fd.get("path"), photos: fd.get("photos") === "on", owner: fd.get("owner") });
        form.reset();
        toast("已新增，開始掃描");
        dispatchEvent(new Event("neko:libraries"));
        await draw();
      } catch (e) { $("#libErr").textContent = e.message; }
    });
  };
  every(draw, 5000);
  await draw();
}

async function users(view) {
  const body = page(view, "使用者", "", `
    <form class="form-row users" id="addUser" novalidate>
      <label>帳號<input type="text" name="username" required autocomplete="off"></label>
      <label>初始密碼<input type="password" name="password" required autocomplete="new-password"></label>
      <label class="check"><input type="checkbox" name="isAdmin">管理員</label>
      <button class="btn pri">新增使用者</button>
    </form>
    <p class="field-err" id="userErr"></p>
    <table class="grid-t"><thead><tr><th>帳號</th><th>角色</th><th>建立於</th><th>最近登入</th><th></th></tr></thead><tbody id="userRows"></tbody></table>`);
  const draw = async () => {
    const g = nav.gen;
    const list = await api("GET", "/admin/users");
    if (g !== nav.gen) return;
    $("#userRows").innerHTML = list.map((u) => `<tr>
      <td><b>${esc(u.username)}</b>${u.id === session.me.id ? ' <span class="dim">（你）</span>' : ""}</td>
      <td>${u.isAdmin ? "管理員" : "一般使用者"}</td>
      <td class="num dim">${fmtTime(u.createdAt)}</td>
      <td class="num dim">${u.lastLogin ? fmtTime(u.lastLogin) : "從未登入"}</td>
      <td class="actions"><button class="btn out sm" data-pw="${esc(u.id)}" data-name="${esc(u.username)}">重設密碼</button>
        ${u.id === session.me.id ? "" : `<button class="btn out sm bad-t" data-rm="${esc(u.id)}" data-name="${esc(u.username)}">刪除</button>`}</td></tr>`).join("");
    body.querySelectorAll("[data-pw]").forEach((b) => (b.onclick = async () => {
      const r = await dialog({ title: `重設 ${b.dataset.name} 的密碼`, text: "這個帳號在其他裝置上的登入會被登出。", fields: [{ label: "新密碼（8 到 72 個字元）", name: "password", type: "password", min: 8 }], ok: "重設密碼" });
      if (r) busy(b, async () => { await api("POST", `/admin/users/${b.dataset.pw}/password`, r); toast("密碼已重設"); });
    }));
    body.querySelectorAll("[data-rm]").forEach((b) => (b.onclick = async () => {
      const ok = await dialog({ title: `刪除 ${b.dataset.name}？`, text: "這個帳號的相簿也會一起刪除，無法復原。儲存空間裡的檔案不受影響。", ok: "刪除帳號", danger: true });
      if (ok) busy(b, async () => { await api("DELETE", `/admin/users/${b.dataset.rm}`); toast("已刪除"); await draw(); });
    }));
  };
  const form = $("#addUser");
  form.onsubmit = (ev) => {
    ev.preventDefault();
    const fd = new FormData(form);
    $("#userErr").textContent = "";
    busy(form.querySelector("button"), async () => {
      try {
        await api("POST", "/admin/users", { username: fd.get("username"), password: fd.get("password"), isAdmin: fd.get("isAdmin") === "on" });
        form.reset();
        toast("已新增使用者");
        await draw();
      } catch (e) { $("#userErr").textContent = e.message; }
    });
  };
  await draw();
}

const jobNames = { scan_library: "掃描儲存空間", index_asset: "建立縮圖與索引", index_track: "讀取音樂資訊" };
const statusNames = { queued: ["warn", "排隊中"], running: ["busy", "執行中"], done: ["ok", "完成"], failed: ["bad", "失敗"] };
function jobsTable(list) {
  if (!list.length) return `<table class="grid-t"><tbody><tr><td class="dim">最近一小時沒有工作。</td></tr></tbody></table>`;
  return `<table class="grid-t"><thead><tr><th>工作</th><th>狀態</th><th>嘗試</th><th>更新</th></tr></thead><tbody>${list.map((j) => {
    const [led, label] = statusNames[j.status] || ["", j.status];
    return `<tr><td>${esc(jobNames[j.kind] || j.kind)} <span class="mono dim">#${j.id}</span>${j.error ? `<span class="err">${esc(j.error)}</span>` : ""}</td>
      <td><span class="status"><i class="led ${led}"></i>${label}</span></td><td class="num">${j.attempts}</td><td class="num dim">${fmtTime(j.updatedAt)}</td></tr>`;
  }).join("")}</tbody></table>`;
}

const jobFilters = [["all", "全部", () => true], ["failed", "失敗", (j) => j.status === "failed"],
  ["active", "進行中", (j) => j.status === "queued" || j.status === "running"], ["done", "完成", (j) => j.status === "done"]];
let jobFilter = "all";

async function jobs(view) {
  const draw = async () => {
    const g = nav.gen;
    const list = await api("GET", "/admin/jobs");
    if (g !== nav.gen) return;
    const failed = list.filter((j) => j.status === "failed").length;
    const shown = list.filter(jobFilters.find(([k]) => k === jobFilter)[2]);
    page(view, "工作佇列", "掃描與縮圖在背景執行，失敗的工作會自動重試 3 次。",
      `<div class="chips jobf" role="group" aria-label="篩選">${jobFilters.map(([k, label, ok]) => `<button class="chip ${k === jobFilter ? "on" : ""}" data-jf="${k}" aria-pressed="${k === jobFilter}">${label}<span class="num dim">${list.filter(ok).length}</span></button>`).join("")}</div>
      ${failed ? `<p><button class="btn out" id="retry">重試 ${failed} 個失敗的工作</button></p>` : ""}
      ${shown.length || !list.length ? jobsTable(shown) : `<table class="grid-t"><tbody><tr><td class="dim">沒有符合這個篩選條件的工作。</td></tr></tbody></table>`}`);
    $$("[data-jf]", view).forEach((b) => (b.onclick = () => { jobFilter = b.dataset.jf; draw(); }));
    if (failed) $("#retry").onclick = (e) => busy(e.currentTarget, async () => { const r = await api("POST", "/admin/jobs/retry"); toast(`已重新排入 ${r.retried} 個工作`); await draw(); });
  };
  every(draw, 4000);
  await draw();
}

function updates(view) {
  const body = page(view, "版本更新", "", `
    <p>目前伺服器版本 <strong id="updateVersion">讀取中…</strong></p>
    <p>最新穩定版 <strong id="updateLatest">—</strong></p>
    <p id="updateBackgroundRow" hidden>背景工作版本 <strong id="updateBackground"></strong></p>
    <p><button class="btn out" type="button" id="checkUpdate">檢查更新</button>
      <button class="btn pri" type="button" id="applyUpdate" hidden>更新伺服器</button>
      <button class="btn out" type="button" id="applyApi" hidden>只更新 API 與網頁</button>
      <button class="btn out" type="button" id="applyBackground" hidden>更新背景工作</button></p>
    <p id="updateStatus" role="status"></p>
    <p><a href="https://github.com/KoukeNeko/neko-cloud/releases" target="_blank" rel="noopener noreferrer">查看 GitHub Releases</a></p>`);
  mountUpdates(body);
}

export const adminPages = { "": overview, storage, connect: connectPage, users, jobs, updates };
export const adminNav = [["", "monitoring", "總覽"], ["storage", "hard_drive", "儲存空間"], ["connect", "lan", "連線與裝置"], ["users", "group", "使用者"], ["jobs", "pending_actions", "工作佇列"], ["updates", "system_update", "版本更新"]];
