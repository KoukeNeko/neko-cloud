// 首頁 of 檔案: a greeting, folders and files you're likely after, and what changed lately.
import { $$, esc, icon, api, nav, session } from "./core.js";
import { ApiPaths } from "./contract.js";
import { recentActivity, sharedWithMe, whyLine, cardHTML, folderHash, openEntry, dirOf, where, av, clock } from "./drive.js";

const greeting = (h = new Date().getHours()) => (h >= 5 && h < 11 ? "早安" : h >= 11 && h < 18 ? "午安" : "晚安");
const base = (p) => p.split("/").pop();
const when = (s) => { const d = new Date(s), t = new Date(); return d.toDateString() === t.toDateString() ? "今天 " + clock(s) : new Date(t - 864e5).toDateString() === d.toDateString() ? "昨天 " + clock(s) : `${d.getMonth() + 1}月${d.getDate()}日`; };

// One line per thing that happened; a run of uploads by one person into one folder is one line.
function feedLines(list) {
  const out = [];
  for (const a of list) {
    const last = out.at(-1);
    if (last && a.action === "upload" && last.action === "upload" && last.by === a.by && dirOf(last.path) === dirOf(a.path)) { last.n++; continue; }
    out.push({ ...a, n: 1 });
  }
  const what = (a) => {
    const n = `<span class="hl">${esc(base(a.path))}</span>`;
    return {
      upload: a.n > 1 ? `上傳了 ${a.n} 個項目到 <span class="hl">${esc(dirOf(a.path) === "." ? "根目錄" : base(dirOf(a.path)))}</span>` : `上傳了 ${n}`,
      modify: `修改了 ${n}`, mkdir: `建立了資料夾 ${n}`, copy: `複製了 ${n}`, move: `移動了 ${n}`,
      rename: `把 ${esc(a.detail)} 重新命名為 ${n}`, restore: `還原了 ${n}`, delete: `把 ${n} 移到垃圾桶`,
      link: `建立了 ${n} 的分享連結`, share: `把 ${n} 分享給 ${esc(a.detail)}`,
    }[a.action] ?? `${esc(a.action)} ${n}`;
  };
  return out.slice(0, 8).map((a) => ({ a, html: `${a.mine ? "你" : `<b>${esc(a.by)}</b> `}${what(a)}` }));
}

export async function showHome(main) {
  const g = nav.gen;
  main.classList.remove("with-side");
  main.innerHTML = `<div class="scroll home"><div class="loading">${icon("progress_activity")}</div></div>`;
  const [recent, feed, shared] = await Promise.all([
    recentActivity(true).catch(() => []),
    api("GET", ApiPaths.activityFeed).then((r) => r.entries).catch(() => []),
    sharedWithMe().catch(() => []),
  ]);
  if (g !== nav.gen) return;

  // Folders: where my recent files live, then shared folders, most recent first.
  const folders = new Map();
  for (const r of recent) {
    const p = r.dir ? r.path : dirOf(r.path);
    if (p !== "." && !p.startsWith(".neko") && !folders.has(r.lib + "\n" + p)) folders.set(r.lib + "\n" + p, { lib: r.lib, path: p, sub: where({ lib: r.lib, path: p }) });
  }
  for (const s of shared) if (s.dir && s.kind === "item" && !folders.has(s.lib + "\n" + s.path)) folders.set(s.lib + "\n" + s.path, { lib: s.lib, path: s.path, sub: `${s.by} 共用`, shared: true });
  const fold = [...folders.values()].slice(0, 4);
  const files = recent.filter((r) => !r.dir).slice(0, 4);
  const lines = feedLines(feed);

  main.innerHTML = `<div class="scroll home"><div class="hello">${greeting()}，今天想找什麼？</div>
    <div class="hmain">
      ${fold.length ? `<div class="sec">${icon("expand_more")}建議資料夾</div>
      <div class="fold4">${fold.map((f, i) => `<a class="ftile" href="${folderHash(f.lib, f.path)}" data-f="${i}"><span class="ft k-folder">${icon(f.shared ? "folder_shared" : "folder", "f")}</span><div class="t"><span class="nm">${esc(base(f.path))}</span><small>${esc(f.sub)}</small></div></a>`).join("")}</div>` : ""}
      <div class="sec">${icon("expand_more")}建議檔案</div>
      ${files.length ? `<div class="sugg">${files.map((r, i) => cardHTML(r, whyLine(r), `data-i="${i}"`)).join("")}</div>`
        : `<div class="note">${icon("lightbulb", "dim")}<div class="t">開過、上傳或別人修改的檔案會出現在這裡。先到<a href="#/files">所有檔案</a>看看吧。</div></div>`}
      <div class="sec">${icon("expand_more")}最近活動</div>
      ${lines.length ? `<table class="files feed"><thead><tr><th class="c-ic"></th><th>動態</th><th class="r">時間</th></tr></thead><tbody>
        ${lines.map(({ a, html }, i) => `<tr data-a="${i}"><td class="c-ic">${av(a.mine ? session.me?.username : a.by)}</td><td class="c-name">${html}</td><td class="r dim num">${when(a.at)}</td></tr>`).join("")}</tbody></table>`
        : `<p class="dim pad">還沒有任何活動。</p>`}
    </div></div>`;
  $$(".sugg [data-i]", main).forEach((c) => (c.onclick = () => openEntry(files[c.dataset.i])));
  $$("tr[data-a]", main).forEach((row) => (row.onclick = () => {
    const { a } = lines[row.dataset.a];
    if (a.action === "delete") return void (location.hash = "#/trash");
    if (a.n > 1) return void (location.hash = folderHash(a.lib, dirOf(a.path)));
    openEntry({ lib: a.lib, path: a.path, dir: a.dir, name: base(a.path) });
  }));
}
