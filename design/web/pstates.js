// Photos pages and states (?state=p-...). Uses app.html's helpers (av, cb, seg) and PH from design/photos/data.js.
(() => {
  const state = new URLSearchParams(location.search).get("state") || "";
  if (!state.startsWith("p-")) return;
  const $ = (s) => document.querySelector(s), $$ = (s) => [...document.querySelectorAll(s)];
  const P = PH.PHOTOS, mainEl = $("main");
  const nav = (label) => window.navTo(label);
  const page = (html) => { mainEl.innerHTML = html; };
  const overlay = (html) => document.body.insertAdjacentHTML("beforeend", html);
  const head = (title, right = "") => `<div class="head"><div class="ptitle">${title}</div><div class="grow"></div>${right}</div>`;
  const cnt = (t) => `<span style="font-size:13px;font-weight:500;color:var(--faint);margin-left:6px">${t}</span>`;
  const sub = () => ""; // the sidebar carries these now
  const scale = (on) => `<div class="tg">${["年", "月", "日"].map((t) => `<button class="${t === on ? "on" : ""}" style="width:auto;padding:0 12px">${t}</button>`).join("")}</div>`;
  const avo = (o) => av(o).replace(/<\/span>[^<]*<\/span>$/, "</span></span>");
  const tag = (p) => p.kind === "video" ? `<span class="badge2"><span class="i f" style="font-size:16px">play_circle</span>${p.dur}</span>` : p.kind === "raw" ? `<span class="badge2">RAW</span>` : p.kind === "live" ? `<span class="badge2"><span class="i" style="font-size:16px">motion_photos_on</span></span>` : "";
  const byDay = (list) => { const d = {}; list.forEach((p) => (d[p.date] ??= []).push(p)); return Object.entries(d); };
  const tile = (p, { sel, hov, h = 168 } = {}) => `<div class="p ${sel ? "sel" : ""} ${hov ? "hov" : ""}" style="flex:${p.w / p.h} 1 ${Math.round(h * p.w / p.h)}px;height:${h}px">${sel !== undefined || hov ? `<span class="pcb ${sel ? "on" : ""}">${sel ? `<span class="i">check</span>` : ""}</span>` : ""}<img src="${p.src}" alt="">${tag(p)}${p.fav ? `<span class="i f fav">favorite</span>` : ""}</div>`;
  const timeline = (list, { days = 4, sel = new Set(), selecting = false } = {}) => byDay(list).slice(0, days).map(([d, ps]) => {
    const t = PH.fmtDay(d), all = ps.every((p) => sel.has(p.id));
    return `<div class="ph-day"><h4>${selecting ? `<span class="dayck ${all ? "on" : ""}">${all ? `<span class="i">check</span>` : ""}</span>` : ""}${t.m}月${t.d}日 週${t.w}<small>${ps[0].place} · ${ps.length} 項</small></h4><div class="jrow">${ps.map((p) => tile(p, selecting ? { sel: sel.has(p.id) } : {})).join("")}</div></div>`;
  }).join("");
  const scrub = `<div class="scrub"><span style="color:var(--blue)">11月</span><span>10月</span><span>2月</span><span>2025</span><span>2024</span><span>2023</span></div>`;
  const mapSvg = `<svg viewBox="0 0 1000 700" preserveAspectRatio="none"><defs><pattern id="g" width="50" height="50" patternUnits="userSpaceOnUse"><path d="M50 0H0V50" fill="none" stroke="#16242E" stroke-width="1"/></pattern></defs><rect width="1000" height="700" fill="url(#g)"/><g transform="translate(-40 40) scale(.8)">
    <g fill="#243641" stroke="#33495A" stroke-width="2"><ellipse cx="190" cy="560" rx="26" ry="64" transform="rotate(14 190 560)"/><ellipse cx="440" cy="445" rx="38" ry="52"/><path d="M462 420 C 540 380, 620 330, 690 260 S 740 170, 735 150" fill="none" stroke="#243641" stroke-width="58" stroke-linecap="round"/><ellipse cx="775" cy="105" rx="62" ry="46"/><ellipse cx="560" cy="470" rx="40" ry="16" transform="rotate(-18 560 470)"/></g>
    <g fill="none" stroke="#25404F" stroke-width="1.5" stroke-dasharray="4 6"><path d="M200 560 L 520 360 L 760 120"/></g></g></svg>`;

  const S = {
    "p-month"() {
      nav("相片");
      const months = [["2026年11月", "京都市、大阪市、台北市、花蓮縣", P.filter((p) => p.date >= "2026-11-01")], ["2026年10月", "新北市 瑞芳區", P.filter((p) => p.date.startsWith("2026-10"))], ["2026年2月", "北海道 札幌市", P.filter((p) => p.date.startsWith("2026-02"))]];
      page(`${head(`相片${cnt("18,342 張 · 1,206 部影片")}`, `${scale("月")}<button class="ib"><span class="i">filter_list</span></button><button class="btn ton"><span class="i">upload</span>上傳</button>`)}${sub("時間軸")}
        <div class="scroll" style="padding-right:64px">${months.map(([m, where, ps]) => `<div class="mhead"><b>${m}</b><small>${where} · ${ps.length} 項</small></div><div class="mgrid">${ps.map((p) => `<img src="${p.src}" alt="">`).join("")}</div>`).join("")}</div>${scrub}`);
    },

    "p-year"() {
      nav("相片");
      const Y = [["2026", "4,812 張 · 京都、花蓮、札幌", [0, 12, 30, 44]], ["2025", "5,310 張 · 東京、墾丁", [8, 20, 37, 40]], ["2024", "3,906 張 · 首爾、台南", [16, 25, 33, 46]], ["2023", "2,441 張", [3, 27, 35, 42]], ["2022", "1,180 張", [5, 23, 31, 47]], ["2021 以前", "693 張", [10, 18, 38, 45]]];
      page(`${head(`相片${cnt("18,342 張 · 1,206 部影片")}`, `${scale("年")}<button class="ib"><span class="i">filter_list</span></button><button class="btn ton"><span class="i">upload</span>上傳</button>`)}${sub("時間軸")}
        <div class="scroll"><div class="ygrid">${Y.map(([y, s, ix]) => `<div class="ycard"><div class="mos">${ix.slice(0, 3).map((i) => `<img src="${P[i % P.length].src}" alt="">`).join("")}</div><div class="t"><b>${y}</b><small>${s}</small></div></div>`).join("")}</div></div>`);
    },

    "p-select"() {
      nav("相片");
      const sel = new Set([...P.slice(0, 7).map((p) => p.id), P[8].id, P[10].id]);
      page(`<div class="head"><div class="ptitle">相片</div><div class="grow"></div>${scale("日")}</div>
        <div class="selbar"><button class="ib" title="取消選取"><span class="i">close</span></button><span class="cnt">已選取 9 項</span>
          <button class="act hl"><span class="i">add_photo_alternate</span>加到相簿</button><button class="act"><span class="i">share</span>分享</button><button class="act"><span class="i">download</span>下載</button><button class="act"><span class="i">favorite</span>我的最愛</button><button class="act"><span class="i">delete</span>刪除</button><button class="ib" title="更多"><span class="i">more_horiz</span></button><span class="sz">按住 Shift 點選可選一段</span></div>
        <div class="scroll" style="padding-right:64px">${timeline(P, { days: 3, sel, selecting: true })}</div>${scrub}`);
    },

    "p-viewer"() {
      nav("相片");
      const p = P.find((q) => q.kind === "photo" && q.scene === "maple"), strip = P.slice(0, 13);
      overlay(`<div class="vw"><div class="stg"><img class="main" src="${p.src}" alt="">
        <div class="bar"><button class="ib"><span class="i">arrow_back</span></button><div class="t"><b>11月26日 週四 ${p.time}</b><small>${p.place}</small></div><span class="grow"></span>
          <button class="ib" title="分享"><span class="i">share</span></button><button class="ib" title="我的最愛"><span class="i f" style="color:#FF8A80">favorite</span></button><button class="ib" title="加到相簿"><span class="i">add_photo_alternate</span></button><button class="ib" title="編輯"><span class="i">tune</span></button><button class="ib" title="下載"><span class="i">download</span></button><button class="ib" title="資訊"><span class="i f" style="color:#60CDFF">info</span></button><button class="ib" title="刪除"><span class="i">delete</span></button></div>
        <button class="nav glass" style="left:24px"><span class="i">chevron_left</span></button><button class="nav glass" style="right:24px"><span class="i">chevron_right</span></button>
        <div class="film glass">${strip.map((q, i) => `<img class="${q === p ? "on" : ""}" src="${q.src}" alt="">`).join("")}</div></div>
        <div class="side"><div class="big">11月26日 週四</div><div style="color:#A4ACB6">2026 · ${p.time} · GMT+9</div>
          <div class="sideh"><span class="i" style="font-size:16px">photo_camera</span>${p.exif.cam}</div>
          <div class="exif"><span>${p.exif.f}</span><span>${p.exif.s}</span><span>ISO ${p.exif.iso}</span><span>${p.exif.mm}mm</span><span>4032×3024</span></div>
          <div class="sideh"><span class="i" style="font-size:16px">location_on</span>${p.place}</div>
          <div class="minimap"><div class="map">${mapSvg.replace('preserveAspectRatio="none"', 'preserveAspectRatio="none" style="transform:scale(3.2);transform-origin:41.6% 48%"')}</div><div class="mpin small" style="left:50%;top:60%"><div class="ph"><img src="${p.src}" alt=""></div></div></div>
          <div class="sideh"><span class="i" style="font-size:16px">face</span>人物</div>
          <div class="faces2">${PH.PEOPLE.slice(0, 2).map((x) => `<div><img src="${x.src}" alt="">${x.name}</div>`).join("")}<div><span style="width:48px;height:48px;border-radius:50%;background:#262B31;display:grid;place-items:center;margin-bottom:4px"><span class="i">add</span></span>標記</div></div>
          <div class="sideh"><span class="i" style="font-size:16px">photo_album</span>相簿</div><span class="chip" style="background:#262B31;color:#E7E9EC">京都 2026 秋</span>
          <div class="sideh"><span class="i" style="font-size:16px">description</span>檔案</div>
          <dl class="kv" style="font-size:13px"><dt style="color:#A4ACB6">名稱</dt><dd>${p.name}</dd><dt style="color:#A4ACB6">大小</dt><dd>${p.size}</dd><dt style="color:#A4ACB6">位置</dt><dd>相片庫 / 2026 / 11</dd></dl></div></div>`);
    },

    "p-search"() {
      nav("相片");
      const f = $(".find"); f.querySelector(".t").innerHTML = `<span style="color:var(--ink)">海邊 日落</span>`;
      f.querySelector(".key").outerHTML = `<button class="ib" style="width:30px;height:30px"><span class="i" style="font-size:18px">close</span></button>`;
      const hits = P.filter((p) => ["sea", "mountain"].includes(p.scene));
      page(`<div class="qhead" style="padding:var(--pad) calc(var(--pad) + var(--item)) var(--stack)"><h2>「海邊 日落」</h2><p>依相片內容找到 ${hits.length} 張 · 也搜尋了檔名和地點</p></div>
        <div class="chips"><span class="chip"><span class="i" style="font-size:18px">face</span>人物<span class="i">arrow_drop_down</span></span><span class="chip"><span class="i" style="font-size:18px">location_on</span>地點<span class="i">arrow_drop_down</span></span><span class="chip"><span class="i" style="font-size:18px">event</span>日期<span class="i">arrow_drop_down</span></span><span class="chip on"><span class="i" style="font-size:16px">check</span>只看相片</span><span class="chip">影片</span></div>
        <div class="related" style="padding:0 calc(var(--pad) + var(--item)) var(--stack)">相近的搜尋<span class="chip">沙灘</span><span class="chip">海浪</span><span class="chip">花蓮</span></div>
        <div class="scroll">${timeline(hits, { days: 4 })}</div>`);
    },

    "p-people"() {
      nav("人物");
      const extra = P.filter((p) => p.scene === "person").slice(0, 7);
      page(`${head(`人物和寵物${cnt("5 位已命名 · 7 位未命名")}`, `<button class="btn txt"><span class="i">visibility_off</span>顯示隱藏的人物</button>`)}${sub("人物")}
        <div class="scroll"><div class="sec">已命名</div><div class="pgrid">${PH.PEOPLE.map((x, i) => `<div class="person ${i === 1 ? "hov" : ""}"><img src="${x.src}" alt=""><b>${x.name}${x.pet ? ` <span class="i" style="font-size:16px;color:var(--muted)">pets</span>` : ""}</b><small>${x.n.toLocaleString()} 張</small></div>`).join("")}</div>
        <div class="sec" style="margin-top:var(--pad)">還沒命名</div><div class="pgrid">${extra.slice(0, 6).map((p, i) => `<div class="person noname"><img src="${p.src}" alt=""><b>加上名字</b><small>${[86, 41, 23, 12, 9, 6][i]} 張</small></div>`).join("")}</div>
        <div class="note" style="margin-top:var(--pad)"><span class="i dim">merge</span><div class="t">同一個人被分成兩組？把一組拖到另一組上就能合併。</div></div></div>`);
    },

    "p-person"() {
      nav("人物");
      const me = PH.PEOPLE[0], ps = P.filter((p) => p.scene === "person" || p.scene === "table" || p.scene === "cat");
      page(`<div class="head"><button class="ib"><span class="i">arrow_back</span></button><div class="grow"></div><button class="btn ton"><span class="i">slideshow</span>播放回憶</button><button class="btn out"><span class="i">add_photo_alternate</span>建立相簿</button><button class="ib"><span class="i">more_vert</span></button></div>
        <div class="phero" style="padding:0 calc(var(--pad) + var(--item)) var(--pad)"><img src="${me.src}" alt=""><div><h1>${me.name}<button class="ib" title="重新命名"><span class="i">edit</span></button></h1><p>${me.n.toLocaleString()} 張 · 2019 年至今 · 最常一起出現：小柚</p>
          <div style="display:flex;gap:8px"><span class="chip on">全部</span><span class="chip"><img src="${PH.PEOPLE[1].src}" style="width:20px;height:20px;border-radius:50%" alt="">和小柚</span><span class="chip">只有她</span></div></div></div>
        <div class="scroll" style="padding-right:64px">${timeline(ps, { days: 4 })}</div>${scrub}`);
    },

    "p-places"() {
      nav("地點");
      const pins = [[20, 75, 2, 482, "台北市"], [21.5, 83, 12, 214, "花蓮縣"], [57, 53, 0, 318, "京都市"], [54, 57, 21, 96, "大阪市"], [77.5, 15, 44, 152, "札幌市"], [17.5, 77, 40, 61, "新北市"]].map(([x, y, ...r]) => [x * .8 - 4, y * .8 + 5.7, ...r]); // same transform as the land group
      page(`${head(`地點${cnt("23 個地點 · 9,412 張有位置")}`, `<button class="ib"><span class="i">filter_list</span></button>`)}${sub("地點")}
        <div class="mapwrap"><div class="map">${mapSvg}</div>
          ${pins.map(([x, y, i, n], k) => `<div class="mpin ${n < 100 ? "small" : ""}" style="left:${x}%;top:${y}%"><div class="ph"><img src="${P[i].src}" alt=""></div><span class="n">${n}</span></div>`).join("")}
          <div class="mapchips"><span class="chip glass" style="color:var(--ink)">2026<span class="i">arrow_drop_down</span></span><span class="chip glass" style="color:var(--ink)"><span class="i" style="font-size:18px">layers</span>熱度</span></div>
          <div class="mapctl glass"><button class="ib"><span class="i">add</span></button><button class="ib"><span class="i">remove</span></button><button class="ib"><span class="i">my_location</span></button></div>
          <div class="plist glass"><div class="lbl" style="margin:var(--stack)">畫面中的地點</div>${pins.sort((a, b) => b[3] - a[3]).map(([, , i, n, name], k) => `<div class="row ${k === 1 ? "on" : ""}"><img src="${P[i].src}" alt=""><div><b>${name}</b><small>${n} 張</small></div></div>`).join("")}</div></div>`);
      mainEl.style.display = "flex";
    },

    "p-album"() {
      nav("相簿");
      const a = PH.ALBUMS[0], ps = P.filter((p) => p.date >= "2026-11-24");
      page(`<div class="scroll" style="padding-top:var(--pad)"><div class="ahero"><img src="${P[3].src}" alt=""><div class="cap"><div style="flex:1"><p>相簿</p><h1>${a.name}</h1><p>11月24–26日 · ${a.n} 個項目 · 京都、大阪</p></div>
          <div class="avs">${avo("我")}${avo("mom")}</div><button class="btn"><span class="i">person_add</span>與 mom 共用</button><button class="btn"><span class="i">slideshow</span>播放</button><button class="btn pri"><span class="i">add</span>新增相片</button></div></div>
        <div class="chips" style="padding:0 0 var(--stack)"><span class="chip on">全部 ${a.n}</span><span class="chip">mom 加入的 38</span><span class="chip">影片 12</span><span class="chip">依拍攝時間<span class="i">arrow_drop_down</span></span></div>
        ${timeline(ps, { days: 3 })}</div>`);
    },

    "p-addalbum"() {
      S["p-select"]();
      overlay(`<div class="scrim"><div class="dialog glass" style="width:600px"><h2>加到相簿</h2><p class="lead">已選取 9 項</p>
        <div class="field"><span class="i">search</span><span class="v" style="color:var(--muted)">搜尋相簿</span></div>
        <div class="albl"><div><span class="nw"><span class="i" style="font-size:36px">add</span></span><b>新相簿</b><small>用這 9 項建立</small></div>${PH.ALBUMS.slice(0, 5).map((a, i) => `<div class="${i === 0 ? "on" : ""}"><img src="${a.cover}" alt=""><b>${a.name}</b><small>${a.n} 個項目${i === 0 ? " · 與 mom 共用" : ""}</small></div>`).join("")}</div>
        <div class="foot"><span class="dim" style="font-size:13px">已在相簿裡的會略過</span><span class="grow"></span><button class="btn out">取消</button><button class="btn pri">加到「京都 2026 秋」</button></div></div></div>`);
    },

    "p-memory"() {
      const m = PH.MEMORY;
      overlay(`<div class="mem2"><img class="bgblur" src="${m.src}" alt="">
        <div class="side2" style="left:calc(50% - 520px)"><img src="${P[30].src}" alt=""><span>花蓮三天兩夜</span></div>
        <div class="side2" style="right:calc(50% - 520px)"><img src="${P[44].src}" alt=""><span>札幌的雪</span></div>
        <button class="nav glass" style="left:calc(50% - 320px)"><span class="i">chevron_left</span></button><button class="nav glass" style="right:calc(50% - 320px)"><span class="i">chevron_right</span></button>
        <div class="frame"><img src="${m.src}" alt=""><div class="bars"><i><b style="width:100%"></b></i><i><b style="width:100%"></b></i><i><b style="width:45%"></b></i><i></i><i></i><i></i></div>
          <div class="top"><span style="font-weight:600">一年前的今天</span><span class="grow"></span><button class="ib"><span class="i f">pause</span></button><button class="ib"><span class="i">volume_off</span></button><button class="ib"><span class="i">share</span></button><button class="ib"><span class="i">close</span></button></div>
          <div class="cap"><small>${m.sub}</small><h2>${m.title}</h2><small>京都市 東山區 · 和 媽媽、小柚</small></div></div></div>`);
    },

    "p-dupes"() {
      nav("相簿");
      const G = [[0, 1, 4], [12, 13], [30, 31, 33]];
      const sizes = [["4032×3024 · 3.8 MB", "原始檔"], ["2048×1536 · 0.9 MB", "壓縮過"], ["4032×3024 · 3.8 MB", "完全相同"]];
      page(`${head("重複項目", `<button class="btn txt"><span class="i">tune</span>比對設定</button>`)}
        <div class="scroll"><div class="sbar"><span class="i" style="font-size:28px">auto_awesome</span><div class="t"><b>找到 12 組相似的相片，可省下 486 MB</b>每組已幫你留下畫質最好的一張，其餘預先勾選。</div><button class="btn pri"><span class="i">delete</span>刪除 21 張重複</button></div>
        ${G.map((g, k) => `<div class="dgrp"><div class="h2"><b>${P[g[0]].place} · ${PH.fmtDay(P[g[0]].date).m}月${PH.fmtDay(P[g[0]].date).d}日</b><span class="dim" style="font-size:13px">${g.length} 張${k === 2 ? " · 檔案完全相同" : " · 很像"}</span><button class="btn txt" style="height:32px">不是重複</button></div>
          <div class="cmp">${g.map((i, j) => `<div class="dup ${j ? "del" : ""}"><span class="pcb ${j ? "on" : ""}">${j ? `<span class="i">check</span>` : ""}</span>${j ? "" : `<span class="keep">保留</span>`}<img src="${P[i].src}" alt=""><b>${P[i].name}</b><small>${sizes[j][0]} · ${sizes[j][1]}</small></div>`).join("")}</div></div>`).join("")}</div>`);
    },

    "p-deleted"() {
      nav("最近刪除");
      const ps = P.slice(10, 34);
      page(`${head(`最近刪除${cnt("24 項 · 612 MB")}`, `<button class="btn txt bad"><span class="i">delete_forever</span>全部永久刪除</button>`)}
        <div class="selbar"><button class="ib"><span class="i">close</span></button><span class="cnt">已選取 3 項</span><button class="act hl"><span class="i">restore</span>還原</button><button class="act"><span class="i">delete_forever</span>永久刪除</button><span class="sz">還原後回到原本的資料夾</span></div>
        <div class="scroll"><div class="note"><span class="i dim">info</span><div class="t">刪除的相片會放在 <span class="url">.neko-trash</span>，永久刪除之前都能還原，手機和電腦上的刪除也會出現在這裡。</div></div>
        <div class="dgrid" style="margin-top:var(--stack)">${ps.map((p, i) => `<div class="c ${[1, 2, 5].includes(i) ? "sel" : ""}">${[1, 2, 5].includes(i) ? `<span class="pcb on"><span class="i">check</span></span>` : ""}<img src="${p.src}" alt=""><span class="when">${i < 6 ? "今天" : i < 14 ? "3 天前" : "11月12日"}</span></div>`).join("")}</div></div>`);
    },
  };
  S[state]?.();
})();
