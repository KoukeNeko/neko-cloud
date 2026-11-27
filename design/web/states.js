// Every page and state of the web app, picked with ?state=. Runs after app.html's own script.
(() => {
  const state = new URLSearchParams(location.search).get("state") || "files";
  const $ = (s) => document.querySelector(s), $$ = (s) => [...document.querySelectorAll(s)];
  const mainEl = $("main");
  const nav = (label) => window.navTo(label);
  const page = (html) => { mainEl.innerHTML = html; };
  const head = (title, right = "") => `<div class="head"><div class="ptitle">${title}</div><div class="grow"></div>${right}</div>`;
  const tg = (grid) => `<div class="tg"><button class="${grid ? "" : "on"}" title="清單"><span class="i">view_list</span></button><button class="${grid ? "on" : ""}" title="格狀"><span class="i">grid_view</span></button></div>`;
  const plain = () => { // the files page with nothing selected and no upload running
    $(".selbar")?.remove(); $(".tx")?.remove();
    $$("tr.sel").forEach((r) => { r.classList.remove("sel"); const c = r.querySelector(".cb"); c.className = "cb"; c.innerHTML = ""; });
  };
  const table = (heads, rows) => `<table><thead><tr><th></th>${heads.map((h) => `<th class="${h.r ? "r" : ""}">${h.t}</th>`).join("")}<th style="width:120px"></th></tr></thead><tbody>${rows.join("")}</tbody></table>`;
  const tr = (icon, cells, { cls = "", act = acts } = {}) => `<tr class="${cls}"><td>${cb(cls.includes("sel"))}${icon}</td>${cells.map((c) => `<td class="${c.r ? "r num" : c.d ? "dim num" : ""}">${c.h ?? c}</td>`).join("")}<td>${act}</td></tr>`;
  const file = (n) => D.files.find((f) => f.name === n);
  const fi = (n) => ft(file(n).kind);
  const nm = (t, extra = "") => ({ h: `<span class="nm">${t}</span>${extra}` });
  const photo = (i) => PH.PHOTOS[i].src;
  const overlay = (html) => document.body.insertAdjacentHTML("beforeend", html);

  const S = {
    files() {},

    home() {
      nav("首頁");
      const folders = [["2026 報稅", "家用 NAS / 文件", false], ["學校", "kid 共用", true], ["京都 2026 秋", "相片庫", false], ["掃描", "家用 NAS / 文件", false]];
      const activity = [
        [av("mom"), "<b>mom</b> 修改了 家庭預算.xlsx", "昨天 22:18"],
        [av("kid"), "<b>kid</b> 上傳了 12 個項目到 學校", "昨天 21:40"],
        [av("我"), "你建立了 房屋租賃契約_2026.pdf 的分享連結", "今天 10:05"],
      ];
      page(`<div class="scroll" style="padding-top:var(--pad)">
        <div class="hello">早安，今天想找什麼？</div>
        <div class="hgrid"><div>
          <div class="sec"><span class="i" style="font-size:18px">expand_more</span>建議資料夾</div>
          <div class="fold4">${folders.map(([n, s, sh]) => `<div class="ftile">${folder(sh)}<div>${n}<small>${s}</small></div></div>`).join("")}</div>
          <div class="sec" style="margin-top:var(--stack)"><span class="i" style="font-size:18px">expand_more</span>建議檔案</div>
          <div class="sugg">${$("#sugg") ? "" : ""}${D.suggested.map((s) => { const f = D.files[s.file]; return `<div class="card">${thumb(f)}<div class="meta">${ft(f.kind)}<span class="nm">${f.name}</span><span class="why">${s.why}</span></div></div>`; }).join("")}</div>
          <div class="sec" style="margin-top:var(--stack)"><span class="i" style="font-size:18px">expand_more</span>最近活動</div>
          ${table([{ t: "動態" }, { t: "時間", r: 1 }], activity.map(([a, t, w]) => `<tr><td style="padding-left:var(--item)">${a.replace(/<\/span>[^<]*<\/span>$/, "</span></span>")}</td><td>${t}</td><td class="r dim num">${w}</td><td></td></tr>`))}
        </div><div>
          <div class="mem"><img src="${PH.MEMORY.src}" alt=""><div class="cap"><small>一年前的今天</small><h3 style="margin:2px 0 0;font-size:20px">${PH.MEMORY.title}</h3><small>${PH.MEMORY.sub}</small></div></div>
          <div class="panel2"><h4>儲存空間</h4>${D.libraries.map((l) => { const r = l.used / l.total, hot = r > .8; return `<div style="margin:10px 0"><div style="display:flex;gap:8px;align-items:center"><span class="led ${hot ? "warn" : ""}"></span><b style="flex:1;font-weight:600">${l.name}</b><span class="dim num" style="font-size:12px">剩 ${TB(l.total - l.used)}</span></div><div class="meter">${seg(Math.round(r * 20), 20, hot)}</div></div>`; }).join("")}</div>
        </div></div></div>`);
    },

    grid() {
      plain();
      $(".tg").outerHTML = tg(true);
      const files = D.files.slice(0, 9);
      $(".scroll").innerHTML = `<div class="chips" style="padding:0 0 var(--item)"><span class="chip">類型<span class="i">arrow_drop_down</span></span><span class="chip">擁有者<span class="i">arrow_drop_down</span></span><span class="chip">修改時間<span class="i">arrow_drop_down</span></span><span class="chip on"><span class="i" style="font-size:16px">check</span>只看我的</span></div>
        <div class="sec">資料夾</div>
        <div class="fgrid">${D.folders.map((f) => `<div class="ftile">${folder(f.shared)}${f.name}</div>`).join("")}</div>
        <div class="sec" style="margin-top:var(--stack)">檔案</div>
        <div class="fgrid">${files.map((f, i) => `<div class="card ${i === 1 ? "sel" : i === 2 ? "lift" : ""}" style="position:relative">${thumb(f)}${i === 1 || i === 2 ? `<span class="cbx">${cb(i === 1)}</span>` : ""}<div class="meta">${ft(f.kind)}<span class="nm">${f.name}</span><span class="why">${f.size} · ${f.mtime}</span></div></div>`).join("")}</div>`;
    },

    newmenu() {
      plain();
      overlay(`<div class="pop glass" style="left:20px;top:188px;width:260px">
        <div class="mi hl"><span class="i">create_new_folder</span>新資料夾<span class="k">Alt+C F</span></div>
        <div class="hr"></div>
        <div class="mi"><span class="i">upload_file</span>上傳檔案<span class="k">Alt+C U</span></div>
        <div class="mi"><span class="i">drive_folder_upload</span>上傳資料夾<span class="k">Alt+C I</span></div>
        <div class="hr"></div>
        <div class="mi"><span class="i">add_photo_alternate</span>新相簿</div>
        <div class="mi"><span class="i">add_circle</span>連接儲存空間</div></div>`);
    },

    menu() {
      plain();
      overlay(`<div class="pop glass" style="left:640px;top:500px;width:280px">
        <div class="mi"><span class="i">visibility</span>預覽<span class="k">Space</span></div>
        <div class="mi"><span class="i">open_in_new</span>在新分頁開啟<span class="k">Enter</span></div>
        <div class="mi"><span class="i">download</span>下載</div>
        <div class="hr"></div>
        <div class="mi hl"><span class="i">link</span>分享連結<span class="k">Ctrl+Alt+A</span></div>
        <div class="mi"><span class="i">drive_file_move</span>移到…<span class="k">Z</span></div>
        <div class="mi"><span class="i">drive_file_rename_outline</span>重新命名<span class="k">F2</span></div>
        <div class="mi"><span class="i f">push_pin</span>從常用移除<span class="k">S</span></div>
        <div class="mi"><span class="i">info</span>詳細資料<span class="k">Alt+V D</span></div>
        <div class="hr"></div>
        <div class="mi bad"><span class="i">delete</span>移到垃圾桶<span class="k">Del</span></div></div>`);
    },

    drop() {
      plain();
      mainEl.insertAdjacentHTML("beforeend", `<div class="drop"><div><div class="big"><span class="i">cloud_upload</span></div><h2>放開就上傳到「文件」</h2><p>家用 NAS / 文件 · 剩餘 1.29 TB</p></div></div>`);
      overlay(`<div class="ghost glass">${ft("img")}${ft("pdf")}3 個項目</div>`); // browsers hide file names until drop, so the chip shows the count
    },

    search() {
      plain();
      const f = $(".find"); f.classList.add("open"); f.querySelector(".t").innerHTML = `<span style="color:var(--ink)">契約</span><span style="border-left:2px solid var(--blue);margin-left:1px"></span>`;
      f.querySelector(".key").outerHTML = `<button class="ib" style="width:30px;height:30px"><span class="i" style="font-size:18px">close</span></button>`;
      const hit = (s) => s.replace("契約", "<mark>契約</mark>");
      overlay(`<div class="sdrop glass">
        <div class="chips"><span class="chip"><span class="i f" style="font-size:16px;color:${K.pdf.color}">picture_as_pdf</span>PDF</span><span class="chip">圖片</span><span class="chip">影片</span><span class="chip">資料夾</span><span class="chip">與我共用</span><span class="chip">最近 7 天</span></div>
        <div class="lbl">檔案和資料夾</div>
        <div class="sres hl">${fi("房屋租賃契約_2026.pdf")}<div class="t">${hit("房屋租賃契約_2026.pdf")}<small>家用 NAS / 文件 · 今天 10:05</small></div><span class="key">Enter</span></div>
        <div class="sres">${ft("pdf")}<div class="t">${hit("租屋契約_2024.pdf")}<small>家用 NAS / 文件 / 合約 · 2024年1月2日</small></div></div>
        <div class="sres">${folder()}<div class="t">合約<small>內容包含「契約」· 22 個項目</small></div></div>
        <div class="lbl">相片內容</div>
        <div class="sres"><img class="ph" src="${photo(23)}" alt=""><div class="t">相片裡的文字「契約」<small>相片庫 · 11月20日 · 2 張</small></div></div>
        <div class="sfoot"><span>↑↓ 選擇 · Enter 開啟 · Tab 篩選</span><span>按 Enter 看全部 12 筆結果</span></div></div>`);
    },

    details() {
      plain();
      $(".tx")?.remove();
      mainEl.classList.add("with-side");
      $(".head .ib").innerHTML = `<span class="i f" style="color:var(--blue)">info</span>`;
      $$("tr.hov").forEach((r) => { r.classList.remove("hov"); r.classList.add("sel"); const c = r.querySelector(".cb"); c.className = "cb on"; c.innerHTML = `<span class="i">check</span>`; });
      const f = file("房屋租賃契約_2026.pdf");
      mainEl.insertAdjacentHTML("beforeend", `<div class="side"><div class="top">${ft("pdf")}<b>${f.name}</b><button class="ib"><span class="i">close</span></button></div>
        ${thumb(f)}<div class="tabs2"><span class="on">詳細資料</span><span>活動</span></div>
        <dl class="kv"><dt>類型</dt><dd>PDF 文件</dd><dt>大小</dt><dd class="num">2.4 MB</dd><dt>位置</dt><dd>家用 NAS / 文件</dd><dt>擁有者</dt><dd>我</dd><dt>修改時間</dt><dd>今天 10:05</dd><dt>建立時間</dt><dd>2026年1月3日</dd><dt>分享</dt><dd><span class="pill ok">連結 · 剩 34 天</span></dd><dt>常用</dt><dd>是</dd></dl>
        <div class="lbl">最近活動</div>
        <div class="act-row">${av("我").replace(/<\/span>我<\/span>/, "</span></span>")}<div>你建立了分享連結<small>今天 10:05</small></div></div>
        <div class="act-row">${av("我").replace(/<\/span>我<\/span>/, "</span></span>")}<div>你上傳了這個檔案<small>1月3日</small></div></div></div>`);
    },

    preview() {
      plain();
      const f = file("房屋租賃契約_2026.pdf");
      overlay(`<div class="pv"><div class="bar"><button class="ib"><span class="i">arrow_back</span></button>${ft("pdf")}<b>${f.name}</b><span class="dim" style="margin-left:4px">2.4 MB</span><span class="grow"></span>
        <button class="btn ton"><span class="i">link</span>分享連結</button><button class="ib"><span class="i">download</span></button><button class="ib"><span class="i">print</span></button><button class="ib"><span class="i f" style="color:var(--blue)">info</span></button><button class="ib"><span class="i">more_vert</span></button></div>
        <div class="stagep"><button class="nav glass" style="left:24px"><span class="i">chevron_left</span></button>
          <div class="sheet"><h3>房屋租賃契約書</h3><p>立契約書人 出租人（以下簡稱甲方）· 承租人（以下簡稱乙方）</p>${["", "92%", "", "70%", "", "", "86%", "", "54%", "", "80%", "", "", "66%", "", "90%", "", "40%"].map((w) => `<i style="width:${w || "100%"}"></i>`).join("")}</div>
          <button class="nav glass" style="right:24px"><span class="i">chevron_right</span></button>
          <div class="pager glass"><button class="ib"><span class="i">remove</span></button>1 / 6<button class="ib"><span class="i">add</span></button><span style="width:1px;height:20px;background:var(--glass-edge)"></span><span class="num">100%</span></div></div>
        <div class="side"><div class="tabs2" style="margin-top:0"><span class="on">詳細資料</span><span>活動</span></div>
          <dl class="kv"><dt>類型</dt><dd>PDF 文件 · 6 頁</dd><dt>位置</dt><dd>家用 NAS / 文件</dd><dt>擁有者</dt><dd>我</dd><dt>修改時間</dt><dd>今天 10:05</dd><dt>建立時間</dt><dd>2026年1月3日</dd><dt>分享</dt><dd><span class="pill ok">連結 · 剩 34 天</span></dd></dl>
          <div class="lbl">同資料夾</div>
          ${D.files.slice(1, 5).map((g) => `<div class="mi">${ft(g.kind)}<span style="overflow:hidden;text-overflow:ellipsis">${g.name}</span></div>`).join("")}</div></div>`);
    },

    share() {
      plain();
      overlay(`<div class="scrim"><div class="dialog glass">
        <h2>${ft("pdf")}分享「房屋租賃契約_2026.pdf」</h2>
        <div class="lbl">家人</div>
        <div class="field"><span class="i">person_add</span><span class="v" style="color:var(--muted)">輸入帳號名稱</span></div>
        <div class="opt">${av("我").replace(/<\/span>我<\/span>/, "</span></span>")}<div class="t">我<small>擁有者</small></div></div>
        <div class="opt">${av("mom").replace(/<\/span>mom<\/span>/, "</span></span>")}<div class="t">mom<small>家用 NAS 的使用者</small></div><span class="sel-chip">可檢視<span class="i">arrow_drop_down</span></span></div>
        <div class="lbl">公開連結</div>
        <div class="field"><span class="i">link</span><span class="v mono" style="font-size:13px">https://nas.example/s/8fK2-qW9x</span><button class="btn ton" style="height:34px"><span class="i">content_copy</span>複製</button></div>
        <div class="opt"><span class="i dim">event</span><div class="t">到期時間<small>到期後連結自動失效</small></div><span class="sel-chip">30 天<span class="i">arrow_drop_down</span></span></div>
        <div class="opt"><span class="i dim">lock</span><div class="t">需要密碼</div><span class="sw"></span></div>
        <div class="opt"><span class="i dim">download</span><div class="t">允許下載<small>關閉後只能線上預覽</small></div><span class="sw on"></span></div>
        <div class="foot"><button class="btn txt bad"><span class="i">link_off</span>停用連結</button><span class="grow"></span><button class="btn pri">完成</button></div></div></div>`);
    },

    move() {
      plain();
      overlay(`<div class="scrim"><div class="dialog glass">
        <h2>移動 2 個項目</h2><p class="lead">家庭預算.xlsx、京都行程.docx</p>
        <div class="path" style="font-size:15px"><a>家用 NAS</a><span class="i sl">chevron_right</span><a class="c">文件</a></div>
        <div class="mvlist">${D.folders.map((f, i) => `<div class="mi ${i === 1 ? "on" : ""}">${`<span class="i f">${f.shared ? "folder_shared" : "folder"}</span>`}${f.name}<span class="k" style="font-family:var(--sans)">${f.items} 項 <span class="i" style="font-size:18px;vertical-align:-4px">chevron_right</span></span></div>`).join("")}</div>
        <div class="foot"><button class="btn txt"><span class="i">create_new_folder</span>新資料夾</button><span class="grow"></span><button class="btn out">取消</button><button class="btn pri">移到「合約」</button></div></div></div>`);
    },

    empty() {
      nav("所有檔案");
      page(`<div class="head"><div class="path"><a>家用 NAS</a><span class="i sl">chevron_right</span><a>文件</a><span class="i sl">chevron_right</span><a class="c">保險<span class="i">arrow_drop_down</span></a><span class="cnt">0 個項目</span></div><div class="grow"></div>${tg(false)}<button class="ib"><span class="i">info</span></button></div>
        <div class="empty"><div><div class="art"><div class="f0"></div><div class="f1"></div><div class="pg"></div><div class="f2"><span class="i" style="font-size:30px">upload</span></div></div>
        <h2>這個資料夾是空的</h2><p>把檔案拖進來，或按下面的按鈕上傳</p>
        <div style="display:flex;gap:8px;justify-content:center"><button class="btn pri"><span class="i">upload_file</span>上傳檔案</button><button class="btn ton"><span class="i">create_new_folder</span>新資料夾</button></div></div></div>`);
    },

    photos() {
      nav("相片");
      const days = {};
      PH.PHOTOS.forEach((p, i) => (days[p.date] ??= []).push([p, i]));
      const tag = (p) => p.kind === "video" ? `<span class="badge2"><span class="i f" style="font-size:16px">play_circle</span>${p.dur}</span>` : p.kind === "raw" ? `<span class="badge2">RAW</span>` : p.kind === "live" ? `<span class="badge2"><span class="i" style="font-size:16px">motion_photos_on</span></span>` : "";
      page(`${head(`相片 <span class="cnt" style="font-size:13px;font-weight:500;color:var(--faint);margin-left:4px">${PH.TOTAL.photos.toLocaleString()} 張 · ${PH.TOTAL.videos.toLocaleString()} 部影片</span>`, `<div class="tg"><button style="width:auto;padding:0 12px">年</button><button style="width:auto;padding:0 12px">月</button><button class="on" style="width:auto;padding:0 12px">日</button></div><button class="ib"><span class="i">filter_list</span></button><button class="btn ton" style="margin-left:4px"><span class="i">upload</span>上傳</button>`)}
        <div class="scroll" style="padding-right:64px">${Object.entries(days).slice(0, 4).map(([d, ps]) => { const t = PH.fmtDay(d); return `<div class="ph-day"><h4>${t.m}月${t.d}日 週${t.w}<small>${ps[0][0].place} · ${ps.length} 項</small></h4><div class="jrow">${ps.map(([p, i]) => `<div class="p ${i === 2 ? "hov" : ""}" style="flex:${p.w / p.h} 1 ${Math.round(168 * p.w / p.h)}px">${i === 2 ? `<span class="pcb"></span>` : ""}<img src="${p.src}" alt="">${tag(p)}${p.fav ? `<span class="i f fav">favorite</span>` : ""}</div>`).join("")}</div></div>`; }).join("")}</div>
        <div class="scrub"><span style="color:var(--blue)">11月</span><span>10月</span><span>2月</span><span>2025</span><span>2024</span><span>2023</span></div>`);
    },

    albums() {
      nav("相簿");
      const spots = [[22, 30, 14], [30, 52, 9], [58, 40, 18], [70, 64, 8], [82, 30, 6]];
      page(`${head("相簿", `<button class="btn ton"><span class="i">add</span>新相簿</button>`)}
        <div class="scroll">
          <div class="hero"><img src="${PH.ALBUMS[0].cover}" alt=""><div class="cap"><div><p>最近更新</p><h2>${PH.ALBUMS[0].name}</h2><p>${PH.ALBUMS[0].n} 個項目 · 11月24–26日 · 與 mom 共用</p></div></div><div class="dots"><i class="on"></i><i></i><i></i></div></div>
          <div class="smart">
            <div class="stile"><img class="bg" src="${photo(19)}" alt=""><div class="lbl2"><span class="blob" style="background:#F5A524;color:#3D2600"><span class="i f">favorite</span></span><b>我的最愛</b><small>128</small></div></div>
            <div class="stile"><img class="bg" src="${photo(24)}" alt=""><div class="lbl2"><span class="blob" style="background:#8E6CEF"><span class="i f">play_circle</span></span><b>影片</b><small>1,206</small></div></div>
            <div class="stile plain"><div class="faces">${PH.PEOPLE.slice(0, 4).map((p) => `<img src="${p.src}" alt="">`).join("")}</div><div class="lbl2"><span class="blob" style="background:#3C8DD9"><span class="i f">face</span></span><b>人物和寵物</b><small>${PH.PEOPLE.length}</small></div></div>
            <div class="stile"><div class="dmap">${spots.map(([x, y, s]) => `<i style="left:${x}%;top:${y}%;width:${s}px;height:${s}px"></i>`).join("")}</div><div class="lbl2"><span class="blob" style="background:#34A36B"><span class="i f">location_on</span></span><b>地點</b><small>23</small></div></div>
          </div>
          <div class="tools"><span class="chip"><span class="i" style="font-size:18px">link</span>分享連結</span><span class="chip"><span class="i" style="font-size:18px">content_copy</span>重複項目</span><span class="chip"><span class="i" style="font-size:18px">delete</span>最近刪除</span></div>
          <div class="secrow"><h3>我的相簿</h3><span class="chip">最近更新<span class="i">arrow_drop_down</span></span></div>
          <div class="agrid"><div class="alb add"><div class="cv"><span class="i">add</span></div><b>新相簿</b><small>從相片挑選</small></div>${PH.ALBUMS.map((a) => `<div class="alb"><div class="cv"><img src="${a.cover}" alt=""></div><b>${a.name}</b><small>${a.n} 個項目</small></div>`).join("")}</div>
        </div>`);
    },

    shared() {
      nav("與我共用");
      const rows = [
        tr(folder(true), [nm("學校"), av("kid"), { h: "昨天 21:40", d: 1 }, { h: "31 項", r: 1 }]),
        tr(fi("家庭預算.xlsx"), [nm("家庭預算.xlsx"), av("mom"), { h: "11月2日", d: 1 }, { h: "86 KB", r: 1 }], { cls: "hov" }),
        tr(fi("家庭聚會簡報.pptx"), [nm("家庭聚會簡報.pptx"), av("kid"), { h: "11月16日", d: 1 }, { h: "12.6 MB", r: 1 }]),
        tr(`<span class="ft" style="--c:#3C8DD9"><span class="i f">photo_album</span></span>`, [nm("麻糬成長日記", `<span class="badge">相簿</span>`), av("mom"), { h: "10月3日", d: 1 }, { h: "388 項", r: 1 }]),
      ];
      page(`${head("共用", tg(false))}<div class="chips"><span class="chip on">與我共用 4</span><span class="chip">我分享的連結 4</span></div><div class="scroll">${table([{ t: "名稱" }, { t: "分享者" }, { t: "分享日期" }, { t: "大小", r: 1 }], rows)}</div>`);
    },

    recent() {
      nav("最近");
      const g = (t, rows) => `<div class="grp-h">${t}</div>${table([{ t: "名稱" }, { t: "動作" }, { t: "時間" }, { t: "位置", r: 1 }], rows)}`;
      page(`${head("最近", tg(false))}<div class="chips"><span class="chip on">全部</span><span class="chip">我開過的</span><span class="chip">我上傳的</span><span class="chip">別人修改的</span></div>
        <div class="scroll">${g("今天", [tr(fi("房屋租賃契約_2026.pdf"), [nm("房屋租賃契約_2026.pdf"), { h: "你開過", d: 1 }, { h: "10:05", d: 1 }, { h: "文件", r: 1 }], { cls: "hov" }), tr(ft("img"), [nm("IMG_4821.HEIC"), { h: "你上傳了", d: 1 }, { h: "09:40", d: 1 }, { h: "文件", r: 1 }])])}
        ${g("昨天", [tr(fi("家庭預算.xlsx"), [nm("家庭預算.xlsx"), { h: "mom 修改了", d: 1 }, { h: "22:18", d: 1 }, { h: "文件", r: 1 }]), tr(folder(true), [nm("學校"), { h: "kid 新增了 12 個項目", d: 1 }, { h: "21:40", d: 1 }, { h: "文件", r: 1 }])])}
        ${g("這週", [tr(fi("京都行程.docx"), [nm("京都行程.docx"), { h: "你開過", d: 1 }, { h: "11月24日", d: 1 }, { h: "文件", r: 1 }]), tr(fi("護照掃描.jpg"), [nm("護照掃描.jpg"), { h: "你開過", d: 1 }, { h: "11月23日", d: 1 }, { h: "掃描", r: 1 }])])}</div>`);
    },

    pinned() {
      nav("常用");
      const fs = [file("房屋租賃契約_2026.pdf"), file("家庭預算.xlsx"), file("京都行程.docx")];
      page(`${head("常用", tg(true))}<div class="scroll">
        <div class="sec">資料夾</div><div class="fgrid">${[["2026 報稅", false], ["學校", true], ["掃描", false]].map(([n, s]) => `<div class="ftile">${folder(s)}<span style="flex:1">${n}</span><span class="i f dim" style="font-size:16px">push_pin</span></div>`).join("")}</div>
        <div class="sec" style="margin-top:var(--stack)">檔案</div><div class="fgrid">${fs.map((f, i) => `<div class="card ${i === 0 ? "lift" : ""}">${thumb(f)}<div class="meta">${ft(f.kind)}<span class="nm">${f.name}</span><span class="why">${f.mtime}</span></div></div>`).join("")}</div>
        <div class="note" style="margin-top:var(--pad)"><span class="i dim">info</span><div class="t">在任何檔案或資料夾上按 <span class="key">S</span> 就能加到常用；手機 App 也會同步顯示。</div></div></div>`);
    },

    links() {
      nav("分享連結");
      const L = [
        [fi("房屋租賃契約_2026.pdf"), "房屋租賃契約_2026.pdf", "s/8fK2-qW9x", "今天", `<span class="pill ok">剩 34 天</span>`, "3", true],
        [`<span class="ft" style="--c:#3C8DD9"><span class="i f">photo_album</span></span>`, "京都 2026 秋", "s/Ky0t-26aU", "11月26日", `<span class="pill">永不過期</span>`, "41", false],
        [folder(), "掃描", "s/Pq7n-c1Lm", "11月3日", `<span class="pill warn">剩 2 天</span>`, "7", true],
        [fi("發票備份.zip"), "發票備份.zip", "s/Zz31-0bXe", "9月30日", `<span class="pill">已過期</span>`, "12", false],
      ];
      const act = `<span class="ra" style="opacity:1;transform:none"><button class="ib" title="複製連結"><span class="i">content_copy</span></button><button class="ib" title="設定"><span class="i">tune</span></button><button class="ib" title="停用"><span class="i">link_off</span></button></span>`;
      page(`${head("共用")}<div class="chips"><span class="chip">與我共用 4</span><span class="chip on">我分享的連結 4</span><span style="width:1px;background:var(--line);margin:4px"></span><span class="chip">有效 3</span><span class="chip">已過期 1</span></div><div class="scroll">${table([{ t: "項目" }, { t: "連結" }, { t: "建立" }, { t: "期限" }, { t: "瀏覽", r: 1 }],
        L.map(([ic, n, u, c, e, v, lock], i) => tr(ic, [nm(n, lock ? `<span class="i dim" style="font-size:15px;margin-left:6px" title="需要密碼">lock</span>` : ""), { h: `<span class="url">nas.example/${u}</span>` }, { h: c, d: 1 }, e, { h: v, r: 1 }], { act, cls: i === 0 ? "hov" : "" })))}</div>`);
    },

    trash() {
      nav("垃圾桶");
      const T = [["保單掃描.pdf", "pdf", "文件", "今天 09:58", "1.6 MB"], ["舊版_家庭預算.xlsx", "xls", "文件", "11月21日", "72 KB"], ["DSC_0192.ARW", "img", "相片庫 / 2025", "11月12日", "31.4 MB"], ["暫存", null, "家用 NAS", "10月30日", "6 項"]];
      const act = `<span class="ra" style="opacity:1;transform:none"><button class="ib" title="還原"><span class="i">restore</span></button><button class="ib" title="永久刪除"><span class="i" style="color:var(--bad)">delete_forever</span></button></span>`;
      page(`${head("垃圾桶", `<button class="btn txt bad"><span class="i">delete_sweep</span>清空垃圾桶</button>`)}
        <div style="padding:0 var(--pad)"><div class="note"><span class="i dim">info</span><div class="t">刪除的項目放在各儲存空間的 <span class="url">.neko-trash</span> 資料夾，清空之前都能還原到原位置。</div></div></div>
        <div class="scroll">${table([{ t: "名稱" }, { t: "原位置" }, { t: "刪除時間" }, { t: "大小", r: 1 }], T.map(([n, k, loc, t, s], i) => tr(k ? ft(k) : folder(), [nm(n), { h: loc, d: 1 }, { h: t, d: 1 }, { h: s, r: 1 }], { act, cls: i === 0 ? "hov" : "" })))}</div>`);
    },

    libmenu() {
      plain();
      $(".path a").innerHTML = `家用 NAS<span class="i">arrow_drop_down</span>`;
      overlay(`<div class="pop glass" style="left:288px;top:118px;width:320px;padding:var(--stack)">
        <div class="lbl" style="margin:var(--stack) var(--item)">切換儲存空間</div>
        ${D.libraries.map(bayHTML).join("")}
        <div class="hr"></div>
        <div class="mi"><span class="i">add_circle</span>連接儲存空間</div>
        <div class="mi"><span class="i">dns</span>在管理後台設定</div></div>`);
    },

    storage() {
      plain();
      $("#store").classList.add("on");
      overlay(`<div class="pop glass" style="left:20px;bottom:110px;width:340px;padding:var(--pad)">
        <div style="display:flex;align-items:baseline;gap:8px;margin-bottom:var(--item)"><b style="font-size:16px;flex:1">儲存空間</b><span class="dim num" style="font-size:13px">共 7 TB · 剩 ${TB(D.libraries.reduce((n, l) => n + l.total - l.used, 0))}</span></div>
        ${D.libraries.map(bayHTML).join("")}
        <div class="note" style="margin:var(--stack) 0 0;background:color-mix(in srgb, var(--warn) 14%, transparent)"><span class="i f" style="color:var(--warn)">warning</span><div class="t" style="font-size:13px">外接硬碟只剩 140 GB，備份可能會停下來。</div></div>
        <div class="foot" style="display:flex;gap:8px;margin-top:var(--item)"><button class="btn txt"><span class="i">add_circle</span>連接儲存空間</button><span class="grow"></span><button class="btn ton">管理</button></div></div>`);
    },

    login() {      $(".app").style.display = "none";
      overlay(`<div class="login"><div class="orb" style="width:420px;height:420px;left:22%;top:12%;background:#00658F"></div><div class="orb" style="width:360px;height:360px;right:20%;bottom:10%;background:#2FA866"></div><div class="orb" style="width:260px;height:260px;right:34%;top:18%;background:#7C6CF2"></div>
        <div class="card2 glass"><span class="mark"><span class="i f">pets</span><span class="led"></span></span><h1>登入 Neko Cloud</h1><p>用 NAS 上的帳號登入</p>
        <div class="field"><span class="i">person</span><span class="v">kid</span></div>
        <div class="field"><span class="i">lock</span><span class="v">••••••••••</span><span class="i">visibility</span></div>
        <div class="opt" style="min-height:40px"><span class="t" style="font-size:13px;color:var(--muted)">在這台電腦保持登入 30 天</span><span class="sw on"></span></div>
        <button class="btn pri">登入</button>
        <div class="srv"><span class="led"></span>nas.local:8080 · 0.1.0</div></div></div>`);
    },
  };
  (S[state] || S.files)();
})();
