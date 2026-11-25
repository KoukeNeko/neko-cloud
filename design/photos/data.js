// Shared sample library for the three Photos directions.
// Photos are procedural SVG scenes, so the mockups work offline.
(function () {
  function rng(seed) {
    return function () {
      seed |= 0; seed = (seed + 0x6d2b79f5) | 0;
      let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
      t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
  }
  const pick = (r, a) => a[Math.floor(r() * a.length)];

  function ridge(r, w, h, base, amp, n) {
    let p = `0,${h} `;
    for (let i = 0; i <= n; i++) {
      const x = (i / n) * w;
      const y = base - amp * (0.4 + 0.6 * r()) * (i % 2 ? 1 : 0.55);
      p += `${x.toFixed(1)},${y.toFixed(1)} `;
    }
    return p + `${w},${h}`;
  }

  const SCENES = {
    mountain(r, w, h) {
      const sky = pick(r, [["#f6d7b0", "#8fb3d9"], ["#ffd2a1", "#e6787a"], ["#cfe3f2", "#6f97c4"], ["#fbe4c8", "#b5a6d6"]]);
      const hill = pick(r, [["#5b6e8c", "#394a66", "#1e2a3d"], ["#7a6a8f", "#4d4366", "#262238"], ["#5f7d6b", "#3b5446", "#1d2c24"]]);
      return `<defs><linearGradient id="s" x2="0" y2="1"><stop offset="0" stop-color="${sky[1]}"/><stop offset="1" stop-color="${sky[0]}"/></linearGradient></defs>
      <rect width="${w}" height="${h}" fill="url(#s)"/>
      <circle cx="${w * (0.2 + r() * 0.6)}" cy="${h * 0.42}" r="${w * 0.07}" fill="#fff6e0" opacity=".9"/>
      <polygon points="${ridge(r, w, h, h * 0.62, h * 0.28, 7)}" fill="${hill[0]}" opacity=".85"/>
      <polygon points="${ridge(r, w, h, h * 0.75, h * 0.22, 9)}" fill="${hill[1]}"/>
      <polygon points="${ridge(r, w, h, h * 0.9, h * 0.12, 12)}" fill="${hill[2]}"/>`;
    },
    sea(r, w, h) {
      const p = pick(r, [["#ffb47a", "#ff7b6b", "#5a4a8a", "#2e3f73"], ["#ffe2a8", "#ffa26b", "#2f6f9a", "#174463"], ["#bde3f5", "#7fc0e6", "#2a8bb5", "#0f5a80"]]);
      const hz = h * (0.5 + r() * 0.12);
      let streaks = "";
      for (let i = 0; i < 14; i++) {
        const y = hz + (h - hz) * r(), x = w * r();
        streaks += `<rect x="${x}" y="${y}" width="${w * (0.05 + r() * 0.2)}" height="1.5" fill="#fff" opacity="${0.15 + r() * 0.3}"/>`;
      }
      return `<defs><linearGradient id="s" x2="0" y2="1"><stop offset="0" stop-color="${p[2]}"/><stop offset=".7" stop-color="${p[1]}"/><stop offset="1" stop-color="${p[0]}"/></linearGradient>
      <linearGradient id="w" x2="0" y2="1"><stop offset="0" stop-color="${p[1]}"/><stop offset="1" stop-color="${p[3]}"/></linearGradient></defs>
      <rect width="${w}" height="${hz}" fill="url(#s)"/><circle cx="${w * (0.3 + r() * 0.4)}" cy="${hz - 4}" r="${w * 0.08}" fill="#fff2d6"/>
      <rect y="${hz}" width="${w}" height="${h - hz}" fill="url(#w)"/>${streaks}`;
    },
    city(r, w, h) {
      let b = "";
      let x = 0;
      while (x < w) {
        const bw = 18 + r() * 40, bh = h * (0.25 + r() * 0.5);
        b += `<rect x="${x}" y="${h - bh}" width="${bw}" height="${bh}" fill="${pick(r, ["#141b2e", "#1b2440", "#10162a"])}"/>`;
        for (let wy = h - bh + 6; wy < h - 6; wy += 9)
          for (let wx = x + 4; wx < x + bw - 4; wx += 7)
            if (r() < 0.35) b += `<rect x="${wx}" y="${wy}" width="3" height="4" fill="${pick(r, ["#ffd27a", "#ffe9b0", "#9fd3ff"])}"/>`;
        x += bw + 2;
      }
      return `<defs><linearGradient id="s" x2="0" y2="1"><stop offset="0" stop-color="#0b1026"/><stop offset="1" stop-color="${pick(r, ["#5b3a6e", "#7a3f4f", "#2f4a7a"])}"/></linearGradient></defs>
      <rect width="${w}" height="${h}" fill="url(#s)"/>${b}`;
    },
    forest(r, w, h) {
      let t = "";
      for (let i = 0; i < 40; i++) {
        const x = r() * w, y = h * (0.45 + r() * 0.55), s = 14 + r() * 30;
        t += `<polygon points="${x},${y - s * 2} ${x - s * 0.6},${y} ${x + s * 0.6},${y}" fill="${pick(r, ["#1f4d33", "#2b6342", "#173a27", "#3d7a4f"])}"/>`;
      }
      return `<defs><linearGradient id="s" x2="0" y2="1"><stop offset="0" stop-color="#d9efe4"/><stop offset="1" stop-color="#8cbfa0"/></linearGradient></defs>
      <rect width="${w}" height="${h}" fill="url(#s)"/>${t}`;
    },
    maple(r, w, h) {
      let c = "";
      for (let i = 0; i < 46; i++)
        c += `<circle cx="${r() * w}" cy="${r() * h}" r="${6 + r() * 34}" fill="${pick(r, ["#d9472b", "#f08a24", "#b3261e", "#f6c445", "#8f1d1d"])}" opacity="${0.35 + r() * 0.5}"/>`;
      return `<rect width="${w}" height="${h}" fill="${pick(r, ["#3a1a12", "#4a2614", "#2b1a14"])}"/>${c}
      <rect x="${w * 0.15}" y="${h * 0.55}" width="${w * 0.7}" height="${h * 0.06}" fill="#7a1f1a"/>
      <rect x="${w * 0.22}" y="${h * 0.61}" width="5" height="${h * 0.39}" fill="#5a1512"/><rect x="${w * 0.75}" y="${h * 0.61}" width="5" height="${h * 0.39}" fill="#5a1512"/>`;
    },
    snow(r, w, h) {
      let t = "";
      for (let i = 0; i < 14; i++) {
        const x = r() * w, y = h * (0.55 + r() * 0.3), s = 8 + r() * 16;
        t += `<polygon points="${x},${y - s * 2.4} ${x - s * 0.5},${y} ${x + s * 0.5},${y}" fill="#2d3b44"/>`;
      }
      return `<defs><linearGradient id="s" x2="0" y2="1"><stop offset="0" stop-color="#9ec3df"/><stop offset="1" stop-color="#e8f1f8"/></linearGradient></defs>
      <rect width="${w}" height="${h}" fill="url(#s)"/>
      <polygon points="${ridge(r, w, h, h * 0.6, h * 0.2, 6)}" fill="#f4f8fb"/>${t}
      <polygon points="${ridge(r, w, h, h * 0.88, h * 0.06, 10)}" fill="#ffffff"/>`;
    },
    table(r, w, h) {
      const wood = pick(r, ["#a0703f", "#8a5a33", "#c49a6c"]);
      let s = "";
      for (let i = 0; i < 18; i++) s += `<rect y="${(i / 18) * h}" width="${w}" height="1" fill="#000" opacity=".08"/>`;
      return `<rect width="${w}" height="${h}" fill="${wood}"/>${s}
      <circle cx="${w * 0.45}" cy="${h * 0.52}" r="${Math.min(w, h) * 0.32}" fill="#f4efe6"/>
      <circle cx="${w * 0.45}" cy="${h * 0.52}" r="${Math.min(w, h) * 0.22}" fill="${pick(r, ["#e0a03a", "#c9542e", "#6b8f3a"])}"/>
      <circle cx="${w * 0.42}" cy="${h * 0.48}" r="${Math.min(w, h) * 0.08}" fill="#fff4d0"/>
      <circle cx="${w * 0.85}" cy="${h * 0.2}" r="${Math.min(w, h) * 0.12}" fill="#e9e3d8"/>`;
    },
    cat(r, w, h) {
      const fur = pick(r, ["#e0a060", "#3a3532", "#c9c2b8", "#8a6a4a"]);
      const cx = w * 0.5, cy = h * 0.58, s = Math.min(w, h) * 0.26;
      return `<rect width="${w}" height="${h}" fill="${pick(r, ["#e8dccb", "#cfd9d4", "#e4d2d8"])}"/>
      <ellipse cx="${cx}" cy="${h}" rx="${s * 1.5}" ry="${s * 1.1}" fill="${fur}"/>
      <circle cx="${cx}" cy="${cy}" r="${s}" fill="${fur}"/>
      <polygon points="${cx - s * 0.9},${cy - s * 0.4} ${cx - s * 0.75},${cy - s * 1.45} ${cx - s * 0.2},${cy - s * 0.85}" fill="${fur}"/>
      <polygon points="${cx + s * 0.9},${cy - s * 0.4} ${cx + s * 0.75},${cy - s * 1.45} ${cx + s * 0.2},${cy - s * 0.85}" fill="${fur}"/>
      <ellipse cx="${cx - s * 0.38}" cy="${cy - s * 0.05}" rx="${s * 0.13}" ry="${s * 0.17}" fill="#2a3d1c"/>
      <ellipse cx="${cx + s * 0.38}" cy="${cy - s * 0.05}" rx="${s * 0.13}" ry="${s * 0.17}" fill="#2a3d1c"/>
      <polygon points="${cx - s * 0.1},${cy + s * 0.25} ${cx + s * 0.1},${cy + s * 0.25} ${cx},${cy + s * 0.37}" fill="#d97a7a"/>`;
    },
    person(r, w, h) {
      const bg = pick(r, [["#f3c9a8", "#e88c6a"], ["#b8d8e8", "#6a9cc8"], ["#d8e8c0", "#8ab06a"], ["#efd9f0", "#b083c0"]]);
      const skin = pick(r, ["#f1c7a3", "#d9a27a", "#b07850", "#f5d5b8"]);
      const hair = pick(r, ["#2a1d16", "#5a3a22", "#141414", "#8a5a30"]);
      const shirt = pick(r, ["#2f4a7a", "#c94f3d", "#f2f2f2", "#3d6b4f", "#e8b33a"]);
      const cx = w * (0.4 + r() * 0.2), s = Math.min(w, h) * 0.17;
      return `<defs><linearGradient id="s" x2="0" y2="1"><stop offset="0" stop-color="${bg[0]}"/><stop offset="1" stop-color="${bg[1]}"/></linearGradient></defs>
      <rect width="${w}" height="${h}" fill="url(#s)"/>
      <ellipse cx="${cx}" cy="${h}" rx="${s * 2.1}" ry="${s * 2}" fill="${shirt}"/>
      <rect x="${cx - s * 0.32}" y="${h * 0.45 + s * 0.5}" width="${s * 0.64}" height="${s * 0.8}" fill="${skin}"/>
      <circle cx="${cx}" cy="${h * 0.45}" r="${s}" fill="${skin}"/>
      <path d="M${cx - s * 1.05},${h * 0.45} a${s * 1.05},${s * 1.1} 0 0 1 ${s * 2.1},0 q${-s * 0.6},${-s * 0.55} ${-s * 2.1},0z" fill="${hair}"/>`;
    },
  };

  function svg(p) {
    const w = 300, h = Math.round((300 * p.h) / p.w);
    const body = SCENES[p.scene](rng(p.seed), w, h);
    return "data:image/svg+xml;utf8," + encodeURIComponent(
      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${w} ${h}" preserveAspectRatio="xMidYMid slice">${body}</svg>`);
  }

  // [date, place, scenes...]: one entry per day, newest first.
  const DAYS = [
    ["2026-11-26", "京都市 東山區", "maple", "maple", "person", "maple", "table", "city", "maple"],
    ["2026-11-25", "京都市 嵐山", "forest", "maple", "person", "forest", "mountain", "maple", "sea"],
    ["2026-11-24", "大阪市", "city", "city", "table", "person", "city"],
    ["2026-11-20", "台北市 大安區", "cat", "cat", "table", "person"],
    ["2026-11-16", "花蓮縣 秀林鄉", "mountain", "sea", "sea", "mountain", "forest", "person", "sea", "mountain"],
    ["2026-11-02", "台北市 信義區", "city", "person", "cat", "table"],
    ["2026-10-18", "新北市 瑞芳區", "sea", "mountain", "person", "sea"],
    ["2026-02-11", "北海道 札幌市", "snow", "snow", "person", "city", "snow", "table"],
  ];
  const RATIOS = [[4, 3], [3, 2], [3, 4], [1, 1], [16, 9], [2, 3], [4, 3], [3, 2]];
  const NAMES = ["IMG", "DSC", "PXL"];
  const PHOTOS = [];
  let seed = 7, n = 4120;
  for (const [date, place, ...scenes] of DAYS) {
    scenes.forEach((scene, i) => {
      const r = rng(++seed * 97);
      const [w, h] = scene === "person" ? [3, 4] : RATIOS[Math.floor(r() * RATIOS.length)];
      const raw = r() < 0.18, video = !raw && r() < 0.12, live = !raw && !video && r() < 0.25;
      const hh = 8 + Math.floor(r() * 11), mm = Math.floor(r() * 60);
      const p = {
        id: "a" + seed, seed: seed * 131, scene, w, h, date, place,
        time: `${String(hh).padStart(2, "0")}:${String(mm).padStart(2, "0")}`,
        name: `${NAMES[seed % 3]}_${++n}.${raw ? "ARW" : video ? "MOV" : "HEIC"}`,
        kind: video ? "video" : live ? "live" : raw ? "raw" : "photo",
        dur: video ? `0:${String(5 + Math.floor(r() * 50)).padStart(2, "0")}` : null,
        fav: r() < 0.15,
        size: (raw ? 24 + r() * 20 : video ? 40 + r() * 200 : 2 + r() * 4).toFixed(1) + " MB",
        exif: { cam: pick(r, ["Sony α7 IV", "iPhone 17 Pro", "Fujifilm X-T5", "Pixel 11"]), f: pick(r, ["f/1.8", "f/2.8", "f/4", "f/8"]), s: pick(r, ["1/250", "1/1000", "1/60", "1/125"]), iso: pick(r, [100, 200, 400, 800, 1600]), mm: pick(r, [24, 35, 50, 85]) },
        rating: Math.floor(r() * 6),
      };
      p.src = svg(p);
      PHOTOS.push(p);
    });
  }

  const avatar = (seed) => svg({ scene: "person", seed, w: 1, h: 1 });
  const PEOPLE = [
    { name: "媽媽", n: 1284, src: avatar(11) },
    { name: "小柚", n: 932, src: avatar(23) },
    { name: "阿哲", n: 611, src: avatar(37) },
    { name: "外婆", n: 240, src: avatar(41) },
    { name: "麻糬", n: 1530, pet: true, src: svg({ scene: "cat", seed: 5, w: 1, h: 1 }) },
  ];
  const ALBUMS = [
    { name: "京都 2026 秋", n: 214, cover: PHOTOS[0].src },
    { name: "花蓮三天兩夜", n: 96, cover: PHOTOS[30].src },
    { name: "麻糬成長日記", n: 388, cover: PHOTOS[27].src },
    { name: "札幌雪祭", n: 152, cover: PHOTOS[PHOTOS.length - 6].src },
  ];
  const FOLDERS = [
    { name: "家庭相片", children: ["2024", "2025", "2026"], open: true },
    { name: "外接硬碟 USB", children: ["DCIM", "Lightroom 匯出"] },
    { name: "手機備份", children: ["iPhone 17 Pro", "Pixel 11"] },
  ];
  const MEMORY = { title: "京都的秋天", sub: "2026 年 11 月 24–26 日", src: PHOTOS[1].src };
  const TOTAL = { photos: 18342, videos: 1206, size: "1.8 TB" };

  const weekday = (d) => "日一二三四五六"[new Date(d + "T12:00:00").getDay()];
  const fmtDay = (d) => { const [y, m, dd] = d.split("-").map(Number); return { y, m, d: dd, w: weekday(d) }; };

  window.NEKO = { PHOTOS, PEOPLE, ALBUMS, FOLDERS, MEMORY, TOTAL, fmtDay };
})();
