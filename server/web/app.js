"use strict";
// Neko Cloud Web Admin — vanilla JS, no build step. Talks to the same-origin /api.

const $ = (s, el = document) => el.querySelector(s);
const view = $("#view");
const esc = (v) => String(v ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

let token = null;
try { token = localStorage.getItem("neko.token"); } catch {}
let me = null;
let routeGen = 0; // bumps on every navigation; stale draws and polls check it
const every = (fn, ms) => { const g = routeGen; const h = setInterval(() => (g !== routeGen ? clearInterval(h) : document.visibilityState === "visible" && fn().catch(() => {})), ms); };

async function api(method, path, body) {
  const res = await fetch("/api" + path, {
    method,
    headers: { ...(token ? { Authorization: "Bearer " + token } : {}), ...(body ? { "Content-Type": "application/json" } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (res.status === 401 && token) { setToken(null); route(); throw new Error("登入已過期，請重新登入"); }
  const data = res.status === 204 ? null : await res.json().catch(() => null);
  if (!res.ok) throw new Error(data?.error || `伺服器回應 ${res.status}`);
  return data;
}

function setToken(t) {
  token = t;
  try { t ? localStorage.setItem("neko.token", t) : localStorage.removeItem("neko.token"); } catch {}
}

function toast(msg, bad = false) {
  const t = $("#toast");
  t.textContent = msg;
  t.className = "show" + (bad ? " bad" : "");
  clearTimeout(t._h);
  t._h = setTimeout(() => (t.className = bad ? "bad" : ""), bad ? 5000 : 2600);
}

// Run an async action with the button showing it is working; errors become a toast.
async function busy(btn, fn) {
  btn.setAttribute("aria-busy", "true");
  btn.disabled = true;
  try { await fn(); } catch (e) { toast(e.message, true); } finally { btn.removeAttribute("aria-busy"); btn.disabled = false; }
}

const fmtBytes = (n) => {
  if (!n) return "0 B";
  const u = ["B", "KB", "MB", "GB", "TB", "PB"];
  const i = Math.min(u.length - 1, Math.floor(Math.log(n) / Math.log(1024)));
  return (n / 1024 ** i).toFixed(i >= 3 ? 2 : 0) + " " + u[i];
};
const fmtTime = (s) => {
  if (!s) return "—";
  const d = new Date(s), now = new Date();
  const sec = (now - d) / 1000;
  if (sec < 60) return "剛剛";
  if (sec < 3600) return Math.floor(sec / 60) + " 分鐘前";
  const hm = d.toLocaleTimeString("zh-TW", { hour: "2-digit", minute: "2-digit", hour12: false });
  if (d.toDateString() === now.toDateString()) return "今天 " + hm;
  return d.toLocaleDateString("zh-TW", { month: "numeric", day: "numeric" }) + " " + hm;
};
const since = (s) => {
  const m = Math.floor((Date.now() - new Date(s)) / 60000);
  if (m < 60) return m + " 分鐘";
  if (m < 1440) return Math.floor(m / 60) + " 小時";
  return Math.floor(m / 1440) + " 天";
};

// ---- confirm / prompt dialog ----
function dialog({ title, text, fields = [], ok, danger = false }) {
  const dlg = $("#dlg"), form = $("#dlgForm");
  form.innerHTML = `<h3>${esc(title)}</h3>${text ? `<p>${esc(text)}</p>` : ""}
    ${fields.map((f) => `<label>${esc(f.label)}<input type="${f.type || "text"}" name="${f.name}" autocomplete="new-password" required minlength="${f.min || 1}"></label>`).join("")}
    <div class="row"><button type="button" class="ghost" value="cancel">取消</button>
    <button value="ok" class="${danger ? "danger solid" : ""}">${esc(ok)}</button></div>`;
  return new Promise((resolve) => {
    form.querySelector('[value="cancel"]').onclick = () => dlg.close("cancel");
    dlg.onclose = () => resolve(dlg.returnValue === "ok" ? Object.fromEntries(new FormData(form)) : null);
    dlg.returnValue = "";
    dlg.showModal();
    form.querySelector("input")?.focus();
  });
}

// ---- gate: first-run setup and sign-in ----
async function renderGate() {
  $(".faceplate").hidden = true;
  let needsSetup = false, version = "";
  try { ({ needsSetup, version } = await api("GET", "/setup")); } catch (e) {
    view.innerHTML = `<div class="gate"><form><div class="model"><span class="led bad"></span><b>NEKO CLOUD</b></div><p>連不上伺服器：${esc(e.message)}</p></form></div>`;
    return;
  }
  view.innerHTML = `<div class="gate"><form id="gate" novalidate>
    <div class="model"><span class="led ${needsSetup ? "warn" : "ok"}"></span><b>NEKO CLOUD</b><span class="mono dim">${esc(version)}</span></div>
    ${needsSetup
      ? `<h1>建立管理員帳號</h1><p>這台伺服器還沒有任何帳號。第一個帳號會成為管理員。</p>`
      : `<h1>登入管理介面</h1>`}
    <label>帳號<input type="text" name="username" autocomplete="username" required autofocus></label>
    <label>密碼${needsSetup ? `<span class="hint">8 到 72 個字元</span>` : ""}<input type="password" name="password" autocomplete="${needsSetup ? "new-password" : "current-password"}" required></label>
    <p class="field-err" id="gateErr"></p>
    <button>${needsSetup ? "建立帳號並登入" : "登入"}</button>
  </form></div>`;
  const form = $("#gate");
  form.onsubmit = (ev) => {
    ev.preventDefault();
    const body = Object.fromEntries(new FormData(form));
    $("#gateErr").textContent = "";
    busy(form.querySelector("button"), async () => {
      try {
        const r = await api("POST", needsSetup ? "/setup" : "/login", body);
        setToken(r.token);
        location.hash = "#/";
        route();
      } catch (e) { $("#gateErr").textContent = e.message; }
    });
  };
}

// ---- shared pieces ----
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
      <button class="ghost small" data-scan="${esc(s.id)}" ${s.available ? "" : "disabled"}>${scanning ? "掃描中…" : "重新掃描"}</button>
      ${withDelete ? `<button class="danger small" data-del="${esc(s.id)}" data-name="${esc(s.name)}">移除</button>` : ""}
    </div>
  </div>`;
}

function activeScans(jobs) {
  return new Set(jobs.filter((j) => j.kind === "scan_library" && (j.status === "queued" || j.status === "running"))
    .map((j) => { try { return JSON.parse(j.payload).library; } catch { return ""; } }));
}

function wireBays(refresh) {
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

// ---- pages ----
async function pageOverview() {
  const draw = async () => {
    const g = routeGen;
    const [sys, jobs] = await Promise.all([api("GET", "/admin/system"), api("GET", "/admin/jobs")]);
    if (g !== routeGen) return;
    const active = activeScans(jobs);
    const online = sys.workers.filter((w) => w.online);
    const failed = jobs.filter((j) => j.status === "failed");
    const anyOffline = sys.storage.some((s) => !s.available);
    $("#sysLed").className = "led " + (failed.length || anyOffline ? "warn" : online.length ? "ok" : "bad");
    view.innerHTML = `
      <div class="head"><h1>總覽</h1><span class="dim">${esc(sys.database)} · ${esc(sys.os)} · 已運作 ${since(sys.startedAt)}</span></div>
      <div class="bays">${sys.storage.length ? sys.storage.map((s, i) => bay(s, i, active, false)).join("")
        : `<div class="bay empty">還沒有儲存空間。<a href="#/storage">新增第一個資料夾</a>，Neko Cloud 會開始索引裡面的相片。</div>`}</div>
      <h2>狀態</h2>
      <div class="readouts">
        <div><div class="label">相片與影片</div><div class="value">${sys.counts.assets.toLocaleString("zh-TW")}</div></div>
        <div><div class="label">排隊中</div><div class="value">${(sys.jobs.queued + sys.jobs.running).toLocaleString("zh-TW")}</div></div>
        <div><div class="label">失敗的工作</div><div class="value" style="color:${sys.jobs.failed ? "var(--bad)" : "inherit"}">${sys.jobs.failed}</div></div>
        <div><div class="label">使用者</div><div class="value">${sys.counts.users}</div></div>
      </div>
      <h2>背景程式</h2>
      <div class="lights">${sys.workers.length ? sys.workers.map((w) => `<span><i class="led ${w.online ? "ok" : "bad"}"></i>${esc(w.name)} <span class="dim">${w.online ? "運作中" : "最後回報 " + fmtTime(w.lastSeen)}</span></span>`).join("")
        : `<span><i class="led bad"></i>沒有背景程式在運作，縮圖與掃描不會進行。請啟動 NEKO_ROLE=worker 或 all。</span>`}</div>
      ${failed.length ? `<h2>需要處理</h2>${jobsTable(failed.slice(0, 5))}<p><a href="#/jobs">查看全部工作</a></p>` : ""}`;
    wireBays(draw);
  };
  every(draw, 5000);
  await draw();
}

async function pageStorage() {
  const draw = async () => {
    const g = routeGen;
    const [sys, jobs] = await Promise.all([api("GET", "/admin/system"), api("GET", "/admin/jobs")]);
    if (g !== routeGen) return;
    const active = activeScans(jobs);
    $("#bayList").innerHTML = sys.storage.length ? sys.storage.map((s, i) => bay(s, i, active, true)).join("")
      : `<div class="bay empty">還沒有儲存空間。</div>`;
    wireBays(draw);
  };
  view.innerHTML = `
    <div class="head"><h1>儲存空間</h1><span class="dim">每個儲存空間對應伺服器上的一個資料夾，Neko Cloud 不會搬動或改寫裡面的檔案。</span></div>
    <form class="form-row" id="addLib" novalidate>
      <label>名稱<input type="text" name="name" required placeholder="家庭相片"></label>
      <label>伺服器上的資料夾<input type="text" class="mono" name="path" required placeholder="/volume1/photo"></label>
      <label class="check"><input type="checkbox" name="photos" checked>索引相片與影片</label>
      <button>新增儲存空間</button>
    </form>
    <p class="field-err" id="libErr"></p>
    <div class="bays" id="bayList"></div>`;
  const form = $("#addLib");
  form.onsubmit = (ev) => {
    ev.preventDefault();
    const fd = new FormData(form);
    $("#libErr").textContent = "";
    busy(form.querySelector("button"), async () => {
      try {
        await api("POST", "/admin/libraries", { name: fd.get("name"), path: fd.get("path"), photos: fd.get("photos") === "on" });
        form.reset();
        toast("已新增，開始掃描");
        await draw();
      } catch (e) { $("#libErr").textContent = e.message; }
    });
  };
  every(draw, 5000);
  await draw();
}

async function pageUsers() {
  const draw = async () => {
    const g = routeGen;
    const users = await api("GET", "/admin/users");
    if (g !== routeGen) return;
    $("#userRows").innerHTML = users.map((u) => `<tr>
      <td><b>${esc(u.username)}</b>${u.id === me.id ? ' <span class="dim">（你）</span>' : ""}</td>
      <td>${u.isAdmin ? "管理員" : "一般使用者"}</td>
      <td class="num dim">${fmtTime(u.createdAt)}</td>
      <td class="num dim">${u.lastLogin ? fmtTime(u.lastLogin) : "從未登入"}</td>
      <td class="actions"><button class="ghost small" data-pw="${esc(u.id)}" data-name="${esc(u.username)}">重設密碼</button>
        ${u.id === me.id ? "" : `<button class="danger small" data-rm="${esc(u.id)}" data-name="${esc(u.username)}">刪除</button>`}</td></tr>`).join("");
    view.querySelectorAll("[data-pw]").forEach((b) => (b.onclick = async () => {
      const r = await dialog({ title: `重設 ${b.dataset.name} 的密碼`, text: "這個帳號在其他裝置上的登入會被登出。", fields: [{ label: "新密碼（8 到 72 個字元）", name: "password", type: "password", min: 8 }], ok: "重設密碼" });
      if (r) busy(b, async () => { await api("POST", `/admin/users/${b.dataset.pw}/password`, r); toast("密碼已重設"); });
    }));
    view.querySelectorAll("[data-rm]").forEach((b) => (b.onclick = async () => {
      const ok = await dialog({ title: `刪除 ${b.dataset.name}？`, text: "這個帳號的相簿也會一起刪除，無法復原。儲存空間裡的檔案不受影響。", ok: "刪除帳號", danger: true });
      if (ok) busy(b, async () => { await api("DELETE", `/admin/users/${b.dataset.rm}`); toast("已刪除"); await draw(); });
    }));
  };
  view.innerHTML = `
    <div class="head"><h1>使用者</h1></div>
    <form class="form-row users" id="addUser" novalidate>
      <label>帳號<input type="text" name="username" required autocomplete="off"></label>
      <label>初始密碼<input type="password" name="password" required autocomplete="new-password"></label>
      <label class="check"><input type="checkbox" name="isAdmin">管理員</label>
      <button>新增使用者</button>
    </form>
    <p class="field-err" id="userErr"></p>
    <table><thead><tr><th>帳號</th><th>角色</th><th>建立於</th><th>最近登入</th><th></th></tr></thead><tbody id="userRows"></tbody></table>`;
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

const jobNames = { scan_library: "掃描儲存空間", index_asset: "建立縮圖與索引" };
const statusNames = { queued: ["warn", "排隊中"], running: ["busy", "執行中"], done: ["ok", "完成"], failed: ["bad", "失敗"] };
function jobsTable(jobs) {
  if (!jobs.length) return `<table><tbody><tr><td class="dim">最近一小時沒有工作。</td></tr></tbody></table>`;
  return `<table><thead><tr><th>工作</th><th>狀態</th><th>嘗試</th><th>更新</th></tr></thead><tbody>${jobs.map((j) => {
    const [led, label] = statusNames[j.status] || ["", j.status];
    return `<tr><td>${esc(jobNames[j.kind] || j.kind)} <span class="mono dim">#${j.id}</span>${j.error ? `<span class="err">${esc(j.error)}</span>` : ""}</td>
      <td><span class="status"><i class="led ${led}"></i>${label}</span></td><td class="num">${j.attempts}</td><td class="num dim">${fmtTime(j.updatedAt)}</td></tr>`;
  }).join("")}</tbody></table>`;
}

async function pageJobs() {
  const draw = async () => {
    const g = routeGen;
    const jobs = await api("GET", "/admin/jobs");
    if (g !== routeGen) return;
    const failed = jobs.filter((j) => j.status === "failed").length;
    view.innerHTML = `<div class="head"><h1>工作佇列</h1><span class="dim">掃描與縮圖在背景執行，失敗的工作會自動重試 3 次。</span>
      ${failed ? `<div class="actions"><button class="ghost" id="retry">重試 ${failed} 個失敗的工作</button></div>` : ""}</div>
      ${jobsTable(jobs)}`;
    if (failed) $("#retry").onclick = (e) => busy(e.currentTarget, async () => { const r = await api("POST", "/admin/jobs/retry"); toast(`已重新排入 ${r.retried} 個工作`); await draw(); });
  };
  every(draw, 4000);
  await draw();
}

// ---- routing ----
const pages = { "#/": pageOverview, "#/storage": pageStorage, "#/users": pageUsers, "#/jobs": pageJobs };

function moveTabPlate() {
  const cur = document.querySelector(".tabs a[aria-current=page]"), plate = $(".tab-plate");
  if (!cur) return;
  plate.style.left = cur.offsetLeft + 8 + "px";
  plate.style.width = cur.offsetWidth - 16 + "px";
}

async function route() {
  ++routeGen;
  if (!token) return renderGate();
  if (!me) {
    try { me = await api("GET", "/me"); } catch { return; }
  }
  if (!me.isAdmin) {
    $(".faceplate").hidden = true;
    view.innerHTML = `<div class="gate"><form><div class="model"><span class="led warn"></span><b>NEKO CLOUD</b></div>
      <h1>這個帳號不是管理員</h1><p>${esc(me.username)}，檔案與相片請使用 Neko Cloud 應用程式開啟。管理設定需要管理員帳號。</p>
      <button type="button" id="out2">換個帳號登入</button></form></div>`;
    $("#out2").onclick = logout;
    return;
  }
  $(".faceplate").hidden = false;
  $("#whoami").textContent = me.username;
  const hash = pages[location.hash] ? location.hash : "#/";
  document.querySelectorAll(".tabs a").forEach((a) => (a.getAttribute("href") === hash ? a.setAttribute("aria-current", "page") : a.removeAttribute("aria-current")));
  moveTabPlate();
  try { await pages[hash](); } catch (e) { view.innerHTML = `<p class="field-err">${esc(e.message)}</p>`; }
}

async function logout() {
  try { await api("POST", "/logout"); } catch {}
  setToken(null);
  me = null;
  route();
}

$("#logout").onclick = logout;
window.addEventListener("hashchange", route);
new ResizeObserver(moveTabPlate).observe($(".tabs"));
document.fonts?.ready.then(moveTabPlate);
api("GET", "/health").then((h) => ($("#ver").textContent = "v" + h.version)).catch(() => {});
route();
