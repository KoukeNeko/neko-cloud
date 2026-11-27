// Music: a placeholder space to check the rail and sidebar hold a third app (?state=m-home, m-album).
(() => {
  const state = new URLSearchParams(location.search).get("state") || "";
  if (!state.startsWith("m-")) return;
  const P = PH.PHOTOS, mainEl = document.querySelector("main");
  const css = `
  .mrow { display: grid; grid-template-columns: repeat(6, 1fr); gap: var(--pad); }
  .mal img { width: 100%; aspect-ratio: 1; object-fit: cover; border-radius: 16px; display: block; box-shadow: var(--shadow-1); }
  .mal b { display: block; margin: var(--stack) 2px 0; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .mal small { margin: 0 2px; color: var(--muted); }
  .mal.hov { position: relative; }
  .mal.hov .play { position: absolute; right: 10px; top: calc(100% - 110px); width: 44px; height: 44px; border-radius: 22px; background: var(--blue); color: var(--on-blue); display: grid; place-items: center; box-shadow: 0 6px 16px rgba(0,0,0,.4); }
  .np { position: absolute; left: var(--pad); right: var(--pad); bottom: var(--pad); height: 76px; border-radius: 22px; display: grid; grid-template-columns: 300px 1fr 300px; align-items: center; padding: 0 var(--pad) 0 var(--item); z-index: 20; }
  .np .now { display: flex; align-items: center; gap: var(--item); min-width: 0; }
  .np .now img { width: 52px; height: 52px; border-radius: 12px; object-fit: cover; }
  .np .now b { display: block; }
  .np .now small { color: var(--muted); }
  .np .ctl { display: flex; flex-direction: column; align-items: center; gap: 4px; }
  .np .btns { display: flex; align-items: center; gap: 6px; }
  .np .pp { width: 40px; height: 40px; border-radius: 20px; background: var(--ink); color: var(--panel); display: grid; place-items: center; }
  .np .prog { display: flex; align-items: center; gap: var(--stack); font-size: 11px; color: var(--muted); width: 100%; max-width: 460px; }
  .np .prog .bar2 { flex: 1; height: 4px; border-radius: 2px; background: var(--slot); }
  .np .prog .bar2 i { display: block; width: 38%; height: 100%; border-radius: 2px; background: var(--ink); }
  .np .right { display: flex; justify-content: flex-end; align-items: center; gap: 2px; }
  .vol { width: 90px; height: 4px; border-radius: 2px; background: var(--slot); margin-left: 4px; }
  .vol i { display: block; width: 70%; height: 100%; background: var(--muted); border-radius: 2px; }
  .ahead { display: flex; gap: 24px; align-items: flex-end; padding: var(--stack) var(--item) var(--pad); }
  .ahead img { width: 220px; height: 220px; border-radius: 22px; object-fit: cover; box-shadow: var(--shadow-2); }
  .ahead small { color: var(--muted); font-weight: 600; }
  .ahead h1 { margin: 4px 0; font-size: 34px; }
  .ahead p { margin: 0 0 var(--pad); color: var(--muted); }
  .trk td { height: 48px; }
  .trk tr.playing td { background: var(--blue-soft); color: var(--blue-ink); }
  .trk .no { width: 48px; text-align: center; color: var(--muted); }`;
  document.head.insertAdjacentHTML("beforeend", `<style>${css}</style>`);
  const A = [["雨天的貓", "青苔樂隊", 3], ["夜行巴士", "林間散步", 9], ["海風 2026", "小島合唱團", 30], ["白色的冬天", "北方信號", 44], ["慢慢來", "午後茶", 22], ["城市燈火", "霓虹週末", 12]];
  const np = `<div class="np glass"><div class="now"><img src="${P[3].src}" alt=""><div><b>窗邊的午後</b><small>青苔樂隊 · 雨天的貓</small></div><button class="ib"><span class="i f" style="color:var(--blue)">favorite</span></button></div>
    <div class="ctl"><div class="btns"><button class="ib"><span class="i">shuffle</span></button><button class="ib"><span class="i f">skip_previous</span></button><button class="pp"><span class="i f">pause</span></button><button class="ib"><span class="i f">skip_next</span></button><button class="ib"><span class="i">repeat</span></button></div>
      <div class="prog"><span class="num">1:24</span><span class="bar2"><i></i></span><span class="num">3:41</span></div></div>
    <div class="right"><button class="ib"><span class="i">lyrics</span></button><button class="ib"><span class="i">queue_music</span></button><button class="ib"><span class="i">volume_up</span></button><span class="vol"><i></i></span></div></div>`;
  const S = {
    "m-home"() {
      navTo("首頁", "music");
      const pl = [["開車用", 42, 12], ["讀書", 88, 25], ["週末早晨", 31, 40], ["全家旅行", 57, 1], ["睡前", 24, 42], ["新加入", 19, 33]];
      mainEl.innerHTML = `<div class="head"><div class="ptitle">音樂<span style="font-size:13px;font-weight:500;color:var(--faint);margin-left:6px">412 張專輯 · 5,280 首 · 來自「家用 NAS / 音樂」</span></div></div>
        <div class="scroll" style="padding-bottom:110px"><div class="sec">最近加入</div><div class="mrow">${A.map(([t, a, i], k) => `<div class="mal ${k === 1 ? "hov" : ""}"><img src="${P[i].src}" alt="">${k === 1 ? `<span class="play"><span class="i f">play_arrow</span></span>` : ""}<b>${t}</b><small>${a}</small></div>`).join("")}</div>
        <div class="sec" style="margin-top:var(--pad)">播放清單</div><div class="mrow">${pl.map(([t, n, i]) => `<div class="mal"><img src="${P[i].src}" alt=""><b>${t}</b><small>${n} 首</small></div>`).join("")}</div></div>${np}`;
    },
    "m-album"() {
      navTo("專輯");
      const T = ["清晨", "窗邊的午後", "雨停了", "傘下", "回家的路", "貓在睡覺", "晚安"], L = ["3:12", "3:41", "4:05", "2:58", "3:33", "4:20", "5:01"];
      mainEl.innerHTML = `<div class="scroll" style="padding:var(--pad) var(--pad) 110px"><div class="ahead"><img src="${P[3].src}" alt=""><div><small>專輯 · 2025</small><h1>雨天的貓</h1><p>青苔樂隊 · 7 首 · 27 分鐘 · FLAC 24bit</p>
        <div style="display:flex;gap:8px"><button class="btn pri"><span class="i f">play_arrow</span>播放</button><button class="btn ton"><span class="i">shuffle</span>隨機播放</button><button class="ib"><span class="i">favorite</span></button><button class="ib"><span class="i">more_vert</span></button></div></div></div>
        <table class="trk"><thead><tr><th class="no">#</th><th>標題</th><th>演出者</th><th class="r">長度</th><th style="width:60px"></th></tr></thead><tbody>${T.map((t, i) => `<tr class="${i === 1 ? "playing" : ""}"><td class="no">${i === 1 ? `<span class="i f" style="font-size:18px">graphic_eq</span>` : i + 1}</td><td class="nm">${t}</td><td class="dim">青苔樂隊</td><td class="r num dim">${L[i]}</td><td></td></tr>`).join("")}</tbody></table></div>${np}`;
    },
  };
  S[state]?.();
})();
