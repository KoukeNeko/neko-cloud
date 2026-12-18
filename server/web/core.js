// Shared pieces of the web app: the API client, formatting, toast and dialogs.
import { API_PREFIX, ApiPaths, NekoRules } from "./contract.js";

export const $ = (s, el = document) => el.querySelector(s);
export const $$ = (s, el = document) => [...el.querySelectorAll(s)];
export const esc = (v) => String(v ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
export const icon = (name, cls = "") => `<span class="i ${cls}" aria-hidden="true">${name}</span>`;

export const session = { token: null, me: null };

// nav.gen bumps on every navigation; stale draws and polls compare against it.
export const nav = { gen: 0 };
export const every = (fn, ms) => {
  const g = nav.gen;
  const h = setInterval(() => (g !== nav.gen ? clearInterval(h) : document.visibilityState === "visible" && fn().catch(() => {})), ms);
};
try { session.token = localStorage.getItem("neko.token") ?? sessionStorage.getItem("neko.token"); } catch {}

// remember=false keeps the token for this tab only (the server also ends that session sooner).
export function setToken(t, remember = true) {
  session.token = t;
  if (!t) session.me = null;
  try {
    localStorage.removeItem("neko.token");
    sessionStorage.removeItem("neko.token");
    if (t) (remember ? localStorage : sessionStorage).setItem("neko.token", t);
  } catch {}
}

// Builds "/api/files/download?lib=..&path=.." style URLs; arrays repeat the key.
export function apiURL(path, query = {}) {
  const q = new URLSearchParams();
  for (const [k, v] of Object.entries(query)) (Array.isArray(v) ? v : [v]).forEach((x) => x != null && q.append(k, x));
  const s = q.toString();
  return API_PREFIX + path + (s ? "?" + s : "");
}

// sendFile PUTs a file to an upload call and resolves with the finished XMLHttpRequest. Proxies such as
// Cloudflare refuse a body over 100 MB, so a larger file goes up in chunks the server stages, and the
// last chunk goes to the upload call with &part=. onProgress gets the bytes sent so far.
export async function sendFile(path, query, file, { headers = {}, onProgress = () => {}, signal } = {}) {
  const put = (url, body, base) => new Promise((resolve) => {
    const xhr = new XMLHttpRequest();
    xhr.open("PUT", url);
    if (session.token) xhr.setRequestHeader("Authorization", "Bearer " + session.token);
    for (const [k, v] of Object.entries(headers)) xhr.setRequestHeader(k, v);
    xhr.upload.onprogress = (e) => onProgress(base + e.loaded);
    xhr.onloadend = () => resolve(xhr);
    signal?.addEventListener("abort", () => xhr.abort(), { once: true });
    xhr.send(body);
  });
  const chunk = NekoRules.uploadChunkBytes;
  if (file.size <= chunk) return put(apiURL(path, query), file, 0);
  // crypto.randomUUID needs a secure context; a LAN address is plain http.
  const part = [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
  let at = 0;
  for (; at + chunk < file.size; at += chunk) {
    const xhr = await put(apiURL(ApiPaths.uploadPart(part), { offset: at }), file.slice(at, at + chunk), at);
    if (xhr.status !== 200 || signal?.aborted) return xhr;
  }
  return put(apiURL(path, { ...query, part }), file.slice(at), at);
}

export function uploadError(xhr) {
  try { return JSON.parse(xhr.responseText).error; } catch { return xhr.status ? `伺服器回應 ${xhr.status}` : "連線中斷"; }
}

export async function api(method, path, body, query) {
  const res = await fetch(apiURL(path, query), {
    method,
    headers: { ...(session.token ? { Authorization: "Bearer " + session.token } : {}), ...(body ? { "Content-Type": "application/json" } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (res.status === 401 && session.token) {
    setToken(null);
    dispatchEvent(new Event("neko:signedout"));
    throw new Error("登入已過期，請重新登入");
  }
  const data = res.status === 204 ? null : await res.json().catch(() => null);
  if (!res.ok) throw new Error(data?.error || `伺服器回應 ${res.status}`);
  return data;
}

// A toast can carry one action, e.g. 「查看」 after moving something away.
export function toast(msg, bad = false, action) {
  const t = $("#toast");
  t.innerHTML = `<span>${esc(msg)}</span>${action ? `<button type="button" class="link">${esc(action.label)}</button>` : ""}`;
  if (action) t.querySelector("button").onclick = () => { t.className = ""; action.run(); };
  t.className = "show" + (bad ? " bad" : "");
  clearTimeout(t._h);
  t._h = setTimeout(() => (t.className = bad ? "bad" : ""), bad || action ? 6000 : 2600);
}

// Run an async action with the button showing it is working; errors become a toast.
export async function busy(btn, fn) {
  btn?.setAttribute("aria-busy", "true");
  if (btn) btn.disabled = true;
  try { await fn(); } catch (e) { toast(e.message, true); } finally { btn?.removeAttribute("aria-busy"); if (btn) btn.disabled = false; }
}

export const fmtBytes = (n) => {
  if (!n) return "0 B";
  const u = ["B", "KB", "MB", "GB", "TB", "PB"];
  const i = Math.min(u.length - 1, Math.floor(Math.log(n) / Math.log(1024)));
  return (n / 1024 ** i).toFixed(i >= 3 ? 2 : i ? 1 : 0).replace(/\.0$/, "") + " " + u[i];
};
export const fmtTime = (s) => {
  if (!s) return "—";
  const d = new Date(s), now = new Date();
  const sec = (now - d) / 1000;
  if (sec < 60 && sec > -60) return "剛剛";
  if (sec < 3600 && sec > 0) return Math.floor(sec / 60) + " 分鐘前";
  const hm = d.toLocaleTimeString("zh-TW", { hour: "2-digit", minute: "2-digit", hour12: false });
  if (d.toDateString() === now.toDateString()) return "今天 " + hm;
  const yd = new Date(now); yd.setDate(now.getDate() - 1);
  if (d.toDateString() === yd.toDateString()) return "昨天 " + hm;
  return d.getFullYear() === now.getFullYear() ? `${d.getMonth() + 1}月${d.getDate()}日` : `${d.getFullYear()}年${d.getMonth() + 1}月${d.getDate()}日`;
};
export const since = (s) => {
  const m = Math.floor((Date.now() - new Date(s)) / 60000);
  if (m < 60) return m + " 分鐘";
  if (m < 1440) return Math.floor(m / 60) + " 小時";
  return Math.floor(m / 1440) + " 天";
};

// ---- dialogs (one <dialog>, reused) ----

// sheet shows custom content. wire(form, close) hooks it up; the promise resolves with
// whatever close() is given, or null when dismissed.
export function sheet(html, wire = () => {}) {
  const dlg = $("#dlg"), form = $("#dlgForm");
  form.innerHTML = html;
  return new Promise((resolve) => {
    let result = null;
    const close = (v = null) => { result = v; dlg.close(); };
    dlg.onclose = () => resolve(result);
    form.onsubmit = (e) => e.preventDefault();
    $$("[data-close]", form).forEach((b) => (b.onclick = () => close()));
    dlg.showModal();
    wire(form, close);
  });
}

// dialog is a confirm or a short form. fields: [{label, name, type, value, min}].
export function dialog({ title, text, fields = [], ok, danger = false, select }) {
  return sheet(`<h3>${esc(title)}</h3>${text ? `<p>${esc(text)}</p>` : ""}
    ${fields.map((f) => `<label>${esc(f.label)}<input type="${f.type || "text"}" name="${f.name}" value="${esc(f.value ?? "")}" autocomplete="${f.type === "password" ? "new-password" : "off"}" required minlength="${f.min || 1}"></label>`).join("")}
    <div class="row"><button type="button" class="btn txt" data-close>取消</button>
    <button type="submit" class="btn ${danger ? "bad" : "pri"}">${esc(ok)}</button></div>`, (form, close) => {
    const input = form.querySelector("input");
    if (input) { input.focus(); select ? input.setSelectionRange(...select(input.value)) : input.select(); }
    form.onsubmit = (e) => { e.preventDefault(); if (form.reportValidity()) close(Object.fromEntries(new FormData(form))); };
  });
}
