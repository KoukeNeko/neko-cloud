// Neko Cloud web: sign-in, the app shell (rail, sidebar, search) and the router.
// Vanilla ES modules, no build step; talks to the same-origin /api.
import { $, $$, esc, icon, api, setToken, session, nav, toast, busy, dialog, fmtBytes } from "./core.js";
import { ApiPaths } from "./contract.js";
import { drive, showDrive, showShares, newFolder, pickUpload, menu, folderHash } from "./drive.js";
import { adminPages, adminNav } from "./admin.js";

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

// ---- gate: first-run setup and sign-in ----
async function renderGate() {
  $("#app").hidden = true;
  const gate = $("#gate");
  gate.hidden = false;
  let needsSetup = false, version = "";
  try { ({ needsSetup, version } = await api("GET", ApiPaths.setupStatus)); } catch (e) {
    gate.innerHTML = `<div class="gate"><form><div class="model"><span class="led bad"></span><b>Neko Cloud</b></div><p>連不上伺服器：${esc(e.message)}</p></form></div>`;
    return;
  }
  gate.innerHTML = `<div class="gate"><form id="gateForm" novalidate>
    <div class="model"><span class="mark">${icon("pets", "f")}</span><b>Neko Cloud</b><span class="dim">${esc(version)}</span></div>
    ${needsSetup ? `<h1>建立管理員帳號</h1><p>這台伺服器還沒有任何帳號。第一個帳號會成為管理員。</p>` : `<h1>登入</h1>`}
    <label>帳號<input type="text" name="username" autocomplete="username" required autofocus></label>
    <label>密碼${needsSetup ? `<span class="hint">8 到 72 個字元</span>` : ""}<input type="password" name="password" autocomplete="${needsSetup ? "new-password" : "current-password"}" required></label>
    <p class="field-err" id="gateErr"></p>
    <button class="btn pri">${needsSetup ? "建立帳號並登入" : "登入"}</button>
  </form></div>`;
  const form = $("#gateForm");
  form.onsubmit = (ev) => {
    ev.preventDefault();
    const body = Object.fromEntries(new FormData(form));
    $("#gateErr").textContent = "";
    busy(form.querySelector("button"), async () => {
      try {
        const r = await api("POST", needsSetup ? ApiPaths.setup : ApiPaths.login, body);
        setToken(r.token);
        route(); // keep the hash, so a deep link survives signing in
      } catch (e) { $("#gateErr").textContent = e.message; }
    });
  };
}

// ---- sidebar ----
function storageFooter() {
  const libs = drive.libs.filter((l) => l.total);
  if (!libs.length) return "";
  const total = libs.reduce((n, l) => n + l.total, 0), free = libs.reduce((n, l) => n + l.free, 0);
  const hot = libs.filter((l) => l.free / l.total < 0.15);
  return `<div class="store" title="${esc(libs.map((l) => `${l.name}：剩 ${fmtBytes(l.free)} / ${fmtBytes(l.total)}`).join("\n"))}">
    <div class="top"><span class="led ${hot.length ? "warn" : "ok"}"></span><b>儲存空間</b><span class="num">剩 ${fmtBytes(free)}</span></div>
    <div class="stackbar" role="img" aria-label="已使用 ${Math.round((1 - free / total) * 100)}%">${libs.map((l) => `<span style="flex:${l.total / total}"><i class="${l.free / l.total < 0.15 ? "hot" : ""}" style="width:${Math.round((1 - l.free / l.total) * 100)}%"></i></span>`).join("")}</div>
    ${hot.map((l) => `<div class="warnline">${icon("warning", "f")}${esc(l.name)}只剩 ${fmtBytes(l.free)}</div>`).join("")}</div>`;
}

function renderAside(space, current) {
  const a = (href, k, ic, label) => `<a href="${href}" class="${k === current ? "on" : ""}" ${k === current ? 'aria-current="page"' : ""}>${icon(ic, k === current ? "f" : "")}<span>${esc(label)}</span></a>`;
  $("#spaceTitle").textContent = space === "admin" ? "管理" : "檔案";
  $("#aside").innerHTML = space === "admin"
    ? `<nav aria-label="管理">${adminNav.map(([p, ic, label]) => a("#/admin" + (p ? "/" + p : ""), "admin:" + p, ic, label)).join("")}</nav>`
    : `<button class="new" id="newBtn" aria-haspopup="menu">${icon("add")}新增</button>
      <nav aria-label="檔案">${drive.libs.map((l) => a(folderHash(l.id), "lib:" + l.id, "hard_drive", l.name)).join("")}
        <div class="nav-gap"></div>
        ${a("#/recent", "recent", "schedule", "最近")}${a("#/starred", "starred", "star", "已加星號")}${a("#/shared", "shared", "link", "我分享的")}${a("#/trash", "trash", "delete", "垃圾桶")}</nav>
      ${storageFooter()}`;
  $$(".rail .ri").forEach((r) => r.classList.toggle("on", r.dataset.space === space));
  $("#newBtn")?.addEventListener("click", (e) => menu(e.currentTarget, [
    { icon: "create_new_folder", label: "新資料夾", run: newFolder },
    { icon: "upload_file", label: "上傳檔案", run: () => pickUpload(false) },
    { icon: "drive_folder_upload", label: "上傳資料夾", run: () => pickUpload(true) },
  ]));
}

// ---- header ----
$("#find").onsubmit = (e) => {
  e.preventDefault();
  const q = $("#q").value.trim();
  if (q) location.hash = "#/search/" + encodeURIComponent(q);
};
addEventListener("keydown", (e) => {
  if (e.key === "/" && !e.target.closest("input,textarea,select") && !$("#dlg").open) { e.preventDefault(); $("#q").focus(); $("#q").select(); }
});
$("#me").onclick = (e) => menu(e.currentTarget, [
  { icon: "key", label: "變更密碼", run: changePassword },
  { icon: "logout", label: `登出 ${session.me?.username ?? ""}`, run: logout },
]);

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
// #/files/<lib>/<path…>, #/recent, #/starred, #/search/<q>, #/trash, #/shared, #/admin[/<page>]
async function route() {
  const gen = ++nav.gen;
  $("#menu")?.remove();
  if (!session.token) return renderGate();
  try {
    if (!session.me) session.me = await api("GET", ApiPaths.me); // also hands the browser its read cookie
    drive.libs = await api("GET", ApiPaths.libraries);
  } catch (e) {
    if (session.token) { $("#gate").hidden = false; $("#gate").innerHTML = `<div class="gate"><form><p class="field-err">${esc(e.message)}</p></form></div>`; }
    return;
  }
  if (gen !== nav.gen) return;
  $("#gate").hidden = true;
  $("#app").hidden = false;
  $("#adminRail").hidden = $("#sysLed").hidden = !session.me.isAdmin;
  $("#me").textContent = session.me.username.slice(0, 1).toUpperCase();
  $("#me").title = session.me.username;

  const parts = location.hash.replace(/^#\/?/, "").split("/").filter(Boolean).map(decodeURIComponent);
  const [head = "files", ...rest] = parts;
  try {
    if (head === "admin") {
      if (!session.me.isAdmin || !adminPages[rest[0] ?? ""]) return void (location.hash = "#/");
      renderAside("admin", "admin:" + (rest[0] ?? ""));
      await adminPages[rest[0] ?? ""](view);
    } else if (head === "shared") {
      renderAside("files", "shared");
      await showShares(view);
    } else if (["recent", "starred", "search", "trash"].includes(head)) {
      renderAside("files", head);
      $("#q").value = head === "search" ? rest.join("/") : "";
      await showDrive(view, parts);
    } else {
      const lib = drive.libs.some((l) => l.id === rest[0]) ? rest[0] : drive.libs[0]?.id;
      renderAside("files", "lib:" + lib);
      $("#q").value = "";
      if (!lib) return void (view.innerHTML = `<div class="empty full">${icon("folder_off")}<h3>還沒有可以使用的儲存空間</h3>
        <p>${session.me.isAdmin ? "到「管理 → 儲存空間」新增伺服器上的資料夾。" : "請擁有者或管理員在「共用」把你加進他的儲存空間。"}</p></div>`);
      await showDrive(view, ["files", ...rest]); // an unknown library id falls back to the first one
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
