// Pure helpers for 最近 (no DOM), so they can be unit-tested: server/webtest/recent.test.mjs.
export const dirOf = (p) => { const i = p.lastIndexOf("/"); return i > 0 ? p.slice(0, i) : "."; };

// Someone else's uploads into one folder become one folder row, 「kid 新增了 12 個項目」 (entries come newest first).
// A lone upload stays a file row; the folder's own 建立了 row folds into the collapsed one.
const burstKey = (e) => (!e.mine && e.action === "upload" && !e.dir ? `${e.lib}\n${e.by}\n${dirOf(e.path)}` : null);
export function collapseUploads(list, libName = (lib) => lib) {
  const n = new Map(), seen = new Set(), rows = new Set();
  for (const e of list) { const k = burstKey(e); if (k) n.set(k, (n.get(k) || 0) + 1); }
  return list.flatMap((e) => {
    const k = burstKey(e);
    if (!k || n.get(k) < 2) return [e];
    if (seen.has(k)) return [];
    seen.add(k);
    const p = dirOf(e.path);
    return [{ ...e, path: p, name: p === "." ? libName(e.lib) : p.split("/").pop(), dir: true, size: undefined, n: n.get(k) }];
  }).filter((e) => { const id = e.lib + "\n" + e.path; return rows.has(id) ? false : rows.add(id); });
}
