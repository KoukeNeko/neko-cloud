// Neko Cloud Web Core — zero-dependency ES module for the Web App and Web Admin.
// Uses native fetch, shares contract/rules with Android, Apple, and Windows via shared/contract.json.

import { API_PREFIX, NekoRules, ApiPaths } from "./contract.js";
export { API_PREFIX, NekoRules, ApiPaths };

// ---- Pure rules & formatting ----

/** True for loopback, RFC1918 private IPs, CGNAT, .local/.lan/.home.arpa, or single-label hostnames. */
export function isLocalHost(host) {
  const h = String(host ?? "").trim().toLowerCase().replace(/^\[|\]$/g, "");
  if (!h || h === "localhost" || h === "::1") return true;
  if (h.endsWith(".local") || h.endsWith(".lan") || h.endsWith(".home.arpa")) return true;
  if (!h.includes(".") && !h.includes(":")) return true;
  const parts = h.split(".");
  if (parts.length === 4 && parts.every((p) => /^\d+$/.test(p))) {
    const [a, b] = parts.map(Number);
    if (a === 127 || a === 10) return true;
    if (a === 192 && b === 168) return true;
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 100 && b >= 64 && b <= 127) return true;
  }
  return false;
}

/** "nas.local:8080" -> "http://nas.local:8080", "cloud.example.com" -> "https://cloud.example.com" */
export function normalizeServer(s) {
  const t = String(s ?? "").trim().replace(/\/+$/, "");
  if (t.startsWith("http://") || t.startsWith("https://")) return t;
  const auth = t.split("/")[0];
  const host = auth.startsWith("[") ? auth.slice(1, auth.indexOf("]") > 0 ? auth.indexOf("]") : auth.length) : auth.split(":")[0];
  return `${isLocalHost(host) ? "http" : "https"}://${t}`;
}

/** Parses a nekocloud://pair?w=...&l=...&c=... pairing URI. Returns null if invalid. */
export function parsePairUri(raw) {
  const s = String(raw ?? "").trim();
  const prefix = "nekocloud://pair?";
  if (!s.startsWith(prefix)) return null;
  const q = new URLSearchParams(s.slice(prefix.length));
  const code = (q.get("c") ?? "").trim();
  const wRaw = (q.get("w") ?? "").trim();
  const lRaw = (q.get("l") ?? "").trim();
  const wan = wRaw ? normalizeServer(wRaw) : "";
  const lan = lRaw ? normalizeServer(lRaw) : "";
  if (!code || (!wan && !lan)) return null;
  return { wan, lan, code };
}

/** Same device name validation rule as nekod's validDeviceName. Returns null if valid. */
export function validateDeviceName(name) {
  const n = String(name ?? "").trim();
  const len = [...n].length;
  if (
    len === 0 ||
    len > NekoRules.deviceNameMaxLen ||
    n.startsWith(NekoRules.deviceNameForbiddenPrefix) ||
    [...n].some((ch) => NekoRules.deviceNameForbiddenChars.includes(ch))
  ) {
    return '裝置名稱需為 1 到 64 個字，不能有 / \\ : * ? " < > | 或以 . 開頭';
  }
  return null;
}

/** Default backup folder inside a library, matching nekod's defaultBackupFolder. */
export function defaultBackupFolder(platform, name) {
  const prefix =
    platform === "android" || platform === "ios"
      ? NekoRules.mobileBackupPrefix
      : NekoRules.desktopBackupPrefix;
  return `${prefix}/${name}`;
}

export function assetName(path) {
  const i = path.lastIndexOf("/");
  return i >= 0 ? path.slice(i + 1) : path;
}

export function assetFolder(path) {
  const i = path.lastIndexOf("/");
  return i >= 0 ? path.slice(0, i) : "";
}

export function assetIsVideo(asset) {
  return asset?.kind === "video";
}

export function assetAspect(width, height) {
  if (width != null && height != null && width > 0 && height > 0) {
    return Math.min(Math.max(width / height, NekoRules.aspectRatioMin), NekoRules.aspectRatioMax);
  }
  return NekoRules.aspectRatioDefault;
}

export function isMediaFile(name) {
  const i = name.lastIndexOf(".");
  if (i < 0) return false;
  const ext = name.slice(i).toLowerCase();
  return NekoRules.imageExtensions.has(ext) || NekoRules.videoExtensions.has(ext);
}

export function fmtBytes(n) {
  const u = ["B", "KB", "MB", "GB", "TB"];
  let v = Number(n ?? 0);
  let i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i += 1;
  }
  return i === 0 ? `${Math.trunc(n ?? 0)} B` : `${v.toFixed(1)} ${u[i]}`;
}

export function fmtDuration(ms) {
  const t = Math.floor((ms ?? 0) / 1000);
  return `${Math.floor(t / 60)}:${String(t % 60).padStart(2, "0")}`;
}

/** Justified rows: returns { start, end, height } so each full row fills width. */
export function justifyRows(aspects, width, target, gap) {
  const rows = [];
  let start = 0;
  let sum = 0;
  for (let i = 0; i < aspects.length; i += 1) {
    sum += aspects[i];
    const n = i - start + 1;
    if (sum * target + gap * (n - 1) >= width) {
      rows.push({ start, end: i + 1, height: (width - gap * (n - 1)) / sum });
      start = i + 1;
      sum = 0;
    }
  }
  if (start < aspects.length) {
    rows.push({ start, end: aspects.length, height: target });
  }
  return rows;
}

// ---- Web Mercator math & clustering (mirrors windows/src/geo.rs) ----

export const geo = Object.freeze({
  TILE: 256,
  MIN_ZOOM: 2,
  MAX_ZOOM: 17,

  project(lat, lon) {
    const r = (Math.min(Math.max(lat, -85.0511), 85.0511) * Math.PI) / 180;
    return [
      (lon + 180) / 360,
      (1 - Math.log(Math.tan(r) + 1 / Math.cos(r)) / Math.PI) / 2,
    ];
  },

  world(z) {
    return 256 * 2 ** z;
  },

  cluster(points, z, radius) {
    const w = 256 * 2 ** z;
    const out = [];
    const grid = new Map();
    for (let i = 0; i < points.length; i += 1) {
      const [x, y] = points[i];
      const px = x * w;
      const py = y * w;
      const gx = Math.floor(px / radius);
      const gy = Math.floor(py / radius);
      let hit = -1;
      outer: for (let dx = -1; dx <= 1; dx += 1) {
        for (let dy = -1; dy <= 1; dy += 1) {
          const bucket = grid.get(`${gx + dx},${gy + dy}`);
          if (!bucket) continue;
          for (const c of bucket) {
            if (Math.abs(out[c].x * w - px) < radius && Math.abs(out[c].y * w - py) < radius) {
              hit = c;
              break outer;
            }
          }
        }
      }
      if (hit >= 0) {
        out[hit].members.push(i);
      } else {
        const key = `${gx},${gy}`;
        let bucket = grid.get(key);
        if (!bucket) {
          bucket = [];
          grid.set(key, bucket);
        }
        bucket.push(out.length);
        out.push({ x, y, members: [i] });
      }
    }
    for (const c of out) {
      let sx = 0;
      let sy = 0;
      for (const i of c.members) {
        sx += points[i][0];
        sy += points[i][1];
      }
      c.x = sx / c.members.length;
      c.y = sy / c.members.length;
    }
    return out;
  },

  fit(points, w, h) {
    if (!points.length) return { zoom: 2, center: [0.5, 0.42] };
    let x0 = 1, y0 = 1, x1 = 0, y1 = 0;
    for (const [x, y] of points) {
      if (x < x0) x0 = x;
      if (y < y0) y0 = y;
      if (x > x1) x1 = x;
      if (y > y1) y1 = y;
    }
    let z = 14;
    while (z > 2 && ((x1 - x0) * this.world(z) > w - 160 || (y1 - y0) * this.world(z) > h - 160)) {
      z -= 1;
    }
    return { zoom: z, center: [(x0 + x1) / 2, (y0 + y1) / 2] };
  },

  placeLabel(paths) {
    const count = new Map();
    const order = [];
    for (const p of paths) {
      const parts = p.split("/");
      const dir = parts.length >= 2 ? parts[parts.length - 2] : "";
      if (!dir) continue;
      if (!count.has(dir)) order.push(dir);
      count.set(dir, (count.get(dir) ?? 0) + 1);
    }
    let best = null;
    for (const d of order) {
      if (best === null || count.get(d) > count.get(best)) best = d;
    }
    return best ?? "這個地點";
  },
});

// ---- Native fetch REST Client ----

export class ApiError extends Error {
  constructor(message, code = 0) {
    super(message);
    this.name = "ApiError";
    this.code = code;
  }
}

export class NekoClient {
  /**
   * @param {{ baseUrl?: string, token?: string | null, onUnauthorized?: () => void, fetchImpl?: typeof fetch }} [opts]
   */
  constructor(opts = {}) {
    this.baseUrl = opts.baseUrl ? normalizeServer(opts.baseUrl) : "";
    this.token = opts.token ?? null;
    this.onUnauthorized = opts.onUnauthorized ?? null;
    this._fetch = opts.fetchImpl ?? globalThis.fetch.bind(globalThis);
  }

  url(path, query) {
    const prefix = `${this.baseUrl}${API_PREFIX}${path}`;
    if (!query) return prefix;
    const sp = new URLSearchParams();
    for (const [k, v] of Object.entries(query)) {
      if (v !== undefined && v !== null && v !== "") sp.set(k, String(v));
    }
    const qs = sp.toString();
    return qs ? `${prefix}?${qs}` : prefix;
  }

  thumbUrl(id) { return this.url(ApiPaths.photoThumb(id)); }
  originalUrl(id) { return this.url(ApiPaths.photoOriginal(id)); }
  motionUrl(id) { return this.url(ApiPaths.photoMotion(id)); }
  faceUrl(id) { return this.url(ApiPaths.personFace(id)); }
  downloadUrl(lib, path) { return this.url(ApiPaths.fileDownload, { lib, path }); }
  shareUrl(share) { return share.url || `${this.baseUrl}${share.path}`; } // url: the server's public link (older servers omit it)

  async request(method, path, { query, body, signal, headers } = {}) {
    const h = {
      ...(this.token ? { Authorization: `Bearer ${this.token}` } : {}),
      ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
      ...headers,
    };
    let res;
    try {
      res = await this._fetch(this.url(path, query), {
        method,
        headers: h,
        body: body !== undefined ? JSON.stringify(body) : undefined,
        signal,
      });
    } catch (e) {
      throw new ApiError(`連不上 NAS：${e?.message ?? e}`, 0);
    }
    if (res.status === 401) {
      if (this.token) this.onUnauthorized?.();
      const data = await res.json().catch(() => null);
      throw new ApiError(data?.error || "請先登入", 401);
    }
    if (res.status === 204) return null;
    const data = await res.json().catch(() => null);
    if (!res.ok) throw new ApiError(data?.error || `伺服器回應 ${res.status}`, res.status);
    return data;
  }

  health() { return this.request("GET", ApiPaths.health); }
  setupStatus() { return this.request("GET", ApiPaths.setupStatus); }
  login(username, password) { return this.request("POST", ApiPaths.login, { body: { username, password } }); }
  logout() { return this.request("POST", ApiPaths.logout); }
  me() { return this.request("GET", ApiPaths.me); }

  libraries() { return this.request("GET", ApiPaths.libraries); }
  listFiles(lib, path = "") { return this.request("GET", ApiPaths.files, { query: { lib, path } }); }
  mkdir(lib, path) { return this.request("POST", ApiPaths.fileMkdir, { body: { lib, path } }); }
  moveFile(lib, from, to) { return this.request("POST", ApiPaths.fileMove, { body: { lib, from, to } }); }
  deleteFile(lib, path, permanent = false) { return this.request("DELETE", ApiPaths.fileDelete, { query: { lib, path, permanent: permanent ? "1" : undefined } }); }

  timeline({ cursor, kind, fav, q, lib, dir, person, place, limit = NekoRules.defaultTimelineLimit } = {}) {
    return this.request("GET", ApiPaths.photosTimeline, {
      query: { cursor, kind, fav: fav ? "1" : undefined, q, lib, dir, person, place, limit },
    });
  }
  months() { return this.request("GET", ApiPaths.photosMonths); }
  favoriteIds() { return this.request("GET", ApiPaths.photosFavorites); }
  setFavorite(id, on) { return this.request(on ? "PUT" : "DELETE", on ? ApiPaths.photoFavoritePut(id) : ApiPaths.photoFavoriteDelete(id)); }
  deletePhoto(id, permanent = false) { return this.request("DELETE", ApiPaths.photoDelete(id), { query: { permanent: permanent ? "1" : undefined } }); }
  restorePhoto(id) { return this.request("POST", ApiPaths.photoRestore(id)); }
  deleted() { return this.request("GET", ApiPaths.photosDeleted); }
  places() { return this.request("GET", ApiPaths.photosPlaces); }
  collections() { return this.request("GET", ApiPaths.photosCollections); }
  memories() { return this.request("GET", ApiPaths.photosMemories); }
  duplicates() { return this.request("GET", ApiPaths.photosDuplicates); }
  search(q) { return this.request("GET", ApiPaths.photosSearch, { query: { q } }); }

  people() { return this.request("GET", ApiPaths.people); }
  renamePerson(id, name) { return this.request("PUT", ApiPaths.personUpdate(id), { body: { name } }); }
  hidePerson(id, hidden) { return this.request("PUT", ApiPaths.personUpdate(id), { body: { hidden } }); }
  mergePerson(id, into) { return this.request("POST", ApiPaths.personMerge(id), { body: { into } }); }

  albums() { return this.request("GET", ApiPaths.albums); }
  album(id) { return this.request("GET", ApiPaths.album(id)); }
  createAlbum(name) { return this.request("POST", ApiPaths.albumCreate, { body: { name } }); }
  renameAlbum(id, name) { return this.request("PUT", ApiPaths.albumRename(id), { body: { name } }); }
  deleteAlbum(id) { return this.request("DELETE", ApiPaths.albumDelete(id)); }
  addToAlbum(id, ids) { return this.request("POST", ApiPaths.albumAddAssets(id), { body: { ids } }); }
  removeFromAlbum(id, asset) { return this.request("DELETE", ApiPaths.albumRemoveAsset(id, asset)); }
  addAlbumMember(id, username) { return this.request("POST", ApiPaths.albumAddMember(id), { body: { username } }); }
  removeAlbumMember(id, user) { return this.request("DELETE", ApiPaths.albumRemoveMember(id, user)); }
  users() { return this.request("GET", ApiPaths.users); }

  shares() { return this.request("GET", ApiPaths.shares); }
  createShare({ albumId, ids, title, days } = {}) {
    const body = albumId ? { albumId } : { ids: ids ?? [] };
    if (title) body.title = title;
    if (days > 0) body.days = days;
    return this.request("POST", ApiPaths.shareCreate, { body });
  }
  deleteShare(token) { return this.request("DELETE", ApiPaths.shareDelete(token)); }
  publicShare(token) { return this.request("GET", ApiPaths.publicShare(token)); }
}

// ---- Optimistic session state (mirrors Android/Apple Marks & Feed) ----

export class Marks {
  constructor() {
    this.deleted = new Set();
    this.favs = new Set();
    this.favsLoaded = false;
  }

  async loadFavs(client) {
    if (this.favsLoaded) return;
    const ids = await client.favoriteIds();
    for (const id of ids ?? []) this.favs.add(id);
    this.favsLoaded = true;
  }

  async toggleFav(client, id) {
    const on = !this.favs.has(id);
    if (on) this.favs.add(id); else this.favs.delete(id);
    try {
      await client.setFavorite(id, on);
    } catch (e) {
      if (on) this.favs.delete(id); else this.favs.add(id);
      throw e;
    }
  }
}

export class Feed {
  constructor(loadPage, marks = null) {
    this._loadPage = loadPage;
    this._marks = marks;
    this.assets = [];
    this.next = "";
    this.done = false;
    this.loading = false;
    this.error = null;
  }

  get visible() {
    if (!this._marks || this._marks.deleted.size === 0) return this.assets;
    return this.assets.filter((a) => !this._marks.deleted.has(a.id));
  }

  async more() {
    if (this.loading || this.done) return;
    this.loading = true;
    try {
      const page = await this._loadPage(this.next || undefined);
      this.assets = this.assets.concat(page?.assets ?? []);
      this.next = page?.next ?? "";
      this.done = !this.next;
      this.error = null;
    } catch (e) {
      this.error = e?.message ?? String(e);
      throw e;
    } finally {
      this.loading = false;
    }
  }

  async reload() {
    this.assets = [];
    this.next = "";
    this.done = false;
    this.error = null;
    await this.more();
  }

  /** Loads pages until an asset from `month` ("YYYY-MM") or older is loaded; returns its index or -1. */
  async loadUntil(month, maxPages = 60) {
    for (let p = 0; p < maxPages; p += 1) {
      const idx = this.assets.findIndex((a) => (a.takenAt ?? "").slice(0, 7) <= month && a.takenAt != null);
      if (idx >= 0 || this.done) return idx;
      await this.more();
    }
    return -1;
  }
}
