// Neko Cloud web Music: home, albums, artists, songs, playlists, liked songs and search, plus the
// player. The player's <audio> and bar live outside the routed view, so playback survives navigation.
import { $, $$, esc, icon, api, apiURL, session, nav, toast, busy, dialog, sheet } from "./core.js";
import { ApiPaths } from "./contract.js";
import { menu } from "./drive.js";

export const musicNav = [
  ["", "home", "首頁"],
  ["albums", "album", "專輯"],
  ["artists", "mic", "演出者"],
  ["songs", "queue_music", "歌曲"],
  ["lossless", "graphic_eq", "高解析度與無損"],
  ["playlists", "playlist_play", "播放清單"],
];
// Which sidebar entry a sub-page belongs to.
export const musicNavKey = (sub = "") => ({ album: "albums", artist: "artists", playlist: "playlists", liked: "playlists", search: "songs" })[sub] ?? sub;

const enc = encodeURIComponent;
const cover = (id) => apiURL(ApiPaths.musicCover(id));
const art = (id, cls = "") => (id ? `<img class="${cls}" src="${esc(cover(id))}" alt="" loading="lazy">` : `<span class="${cls} noart">${icon("album")}</span>`);
const dur = (ms) => { const s = Math.round((ms || 0) / 1000); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; };
const mins = (ms) => { const m = Math.max(1, Math.round((ms || 0) / 60000)); return m >= 60 ? `${Math.floor(m / 60)} 小時 ${m % 60} 分鐘` : `${m} 分鐘`; };
const quality = (a) => (a.codec ? a.codec + (a.bitDepth ? ` ${a.bitDepth}bit` : a.bitrate ? ` ${a.bitrate}kbps` : "") : "");
const n = (x) => Number(x || 0).toLocaleString("zh-TW");
const inMusic = () => location.hash.startsWith("#/music");
// Format rules as in the Apple app (Music.swift).
const isLossless = (c) => /FLAC|ALAC|WAV|PCM|AIF|DSD|DSF/i.test(c || "");
const isHiRes = (t) => isLossless(t.codec) && (/DSD|DSF/i.test(t.codec) || (t.bitDepth >= 24 && t.sampleRate > 48000) || t.sampleRate >= 88200);
const khz = (r) => String(Math.round(r / 100) / 10);
const badge = (t) => (t.bitDepth && t.sampleRate ? `${t.codec} ${t.bitDepth}/${khz(t.sampleRate)}` : t.codec || "");
const FORMATS = [
  ["all", "全部", () => true],
  ["hires", "高解析度", isHiRes],
  ["flac", "FLAC", (t) => /FLAC/i.test(t.codec)],
  ["alac", "ALAC", (t) => /ALAC/i.test(t.codec)],
  ["pcm", "WAV / AIFF", (t) => /WAV|AIF|PCM/i.test(t.codec)],
  ["dsd", "DSD", (t) => /DSD|DSF/i.test(t.codec)],
];
const shuffled = (a) => { a = a.slice(); for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; } return a; };

const state = { sum: null, lists: {} }; // lists: track lists drawn on the page, by key, for clicks

// ================= player =================

const el = new Audio();
el.preload = "auto";
el.id = "player";
el.volume = 0.8;
document.body.append(el); // no controls, so invisible; in the DOM so it can be inspected
// ab: the A-B loop (seconds, null when unset); sleep: { end } (ms) or { track: true } (stop after this song);
// gapless: play through Web Audio, the next song scheduled to the sample where this one ends.
const P = { queue: [], orig: null, idx: -1, shuffle: false, repeat: "off", panel: "", user: null, ab: { a: null, b: null }, rate: 1, sleep: null, gapless: false };

// ---- gapless engine ----
// With gapless on (and at 1x: an AudioBufferSourceNode can't keep the pitch at other speeds), a song is decoded
// whole and played from memory, with the next one decoded and started at the exact end of this one. Songs of
// GAPLESS_MAX or longer, and files the browser can't decode, play through the <audio> element as before.
// shortcut: MP3/AAC encoder padding stays as decodeAudioData leaves it, so those may keep a few ms of silence.
const GAPLESS_MAX = 20 * 60 * 1000;
// cur/next: { i, t, buf, src, t0 } where t0 is the context time of the song's position 0.
const wa = { on: false, ctx: null, gain: null, cache: new Map(), cur: null, next: null, paused: true, pos: 0, tick: 0, seq: 0, pending: false };
const ev = (type) => audio.dispatchEvent(new Event(type));

function context() {
  if (!wa.ctx) {
    wa.ctx = new AudioContext();
    wa.gain = wa.ctx.createGain();
    wa.gain.connect(wa.ctx.destination);
    syncGain();
  }
  return wa.ctx;
}
function syncGain() { if (wa.gain) wa.gain.gain.value = el.muted ? 0 : el.volume; }

// decoded fetches and decodes a song once; only the playing and the next one are kept.
function decoded(t) {
  if (!wa.cache.has(t.id)) {
    const p = fetch(apiURL(ApiPaths.musicStream(t.id))).then((r) => { if (!r.ok) throw new Error(r.status); return r.arrayBuffer(); })
      .then((b) => context().decodeAudioData(b));
    p.catch(() => wa.cache.delete(t.id));
    wa.cache.set(t.id, p);
  }
  return wa.cache.get(t.id);
}
function prune() { for (const id of wa.cache.keys()) if (id !== wa.cur?.t.id && id !== wa.next?.t.id && id !== P.queue[upcoming()]?.id) wa.cache.delete(id); }

// upcoming is the queue index that plays when this song ends by itself, or -1.
function upcoming() {
  if (P.sleep?.track || P.ab.b != null) return -1;
  if (P.repeat === "one") return P.idx;
  if (P.idx + 1 < P.queue.length) return P.idx + 1;
  return P.repeat === "all" && P.queue.length ? 0 : -1;
}

const waPos = () => (wa.paused || !wa.cur ? wa.pos : Math.min(Math.max(wa.ctx.currentTime - wa.cur.t0, 0), wa.cur.buf.duration));

function source(buf, at, offset) {
  const s = wa.ctx.createBufferSource();
  s.buffer = buf;
  s.connect(wa.gain);
  s.start(at, offset);
  return s;
}

function silence() {
  for (const s of [wa.cur?.src, wa.next?.src]) if (s) { s.onended = null; try { s.stop(); } catch {} s.disconnect(); }
  if (wa.cur) wa.cur.src = null;
  wa.next = null;
  clearInterval(wa.tick);
}

function waStart() {
  context().resume();
  const at = wa.ctx.currentTime + 0.03, c = wa.cur;
  c.src = source(c.buf, at, wa.pos);
  c.t0 = at - wa.pos;
  c.src.onended = () => waEnded(c);
  wa.paused = false;
  clearInterval(wa.tick);
  wa.tick = setInterval(() => ev("timeupdate"), 250);
  scheduleNext();
}

// scheduleNext decodes the song after this one and starts it where this one ends.
async function scheduleNext() {
  const i = upcoming(), t = P.queue[i], c = wa.cur;
  if (wa.paused || wa.next || wa.pending || !t || t.durationMs >= GAPLESS_MAX) return;
  wa.pending = true;
  const buf = await decoded(t).catch(() => null);
  wa.pending = false;
  if (!buf || wa.cur !== c || wa.paused || wa.next || upcoming() !== i || P.queue[i] !== t) return;
  const at = c.t0 + c.buf.duration;
  if (at < wa.ctx.currentTime + 0.05) return; // too late to join; the ended path takes over
  wa.next = { i, t, buf, src: source(buf, at, 0), t0: at };
  prune();
}

// requeue drops a scheduled next song that is no longer next (queue edited, repeat changed, loop set…).
function requeue() {
  if (!wa.on || wa.paused) return;
  const n = wa.next;
  if (n && (upcoming() !== n.i || P.queue[n.i] !== n.t)) { n.src.onended = null; try { n.src.stop(); } catch {} n.src.disconnect(); wa.next = null; }
  scheduleNext();
}

function waEnded(c) {
  if (wa.cur !== c) return;
  const n = wa.next;
  if (n) { // already sounding: take it over without touching the audio
    const c2 = (wa.cur = { ...n });
    wa.next = null;
    c2.src.onended = () => waEnded(c2);
    P.idx = n.i;
    P.ab = { a: null, b: null };
    shown();
    ev("loadedmetadata");
    scheduleNext();
    return;
  }
  silence();
  wa.paused = true;
  wa.pos = c.buf.duration;
  ev("ended");
}

// The player the rest of the page uses: the <audio> element, or the Web Audio engine dressed as one.
const audio = new (class extends EventTarget {
  get currentTime() { return wa.on ? waPos() : el.currentTime; }
  set currentTime(t) {
    if (!wa.on) { el.currentTime = t; return; }
    const playing = !wa.paused;
    if (playing) { silence(); wa.paused = true; }
    wa.pos = Math.min(Math.max(t, 0), wa.cur?.buf.duration ?? 0);
    if (playing) waStart();
    ev("timeupdate");
  }
  get duration() { return wa.on ? wa.cur?.buf.duration ?? NaN : el.duration; }
  get paused() { return wa.on ? wa.paused : el.paused; }
  play() {
    if (!wa.on) return el.play();
    if (wa.paused && wa.cur) { if (wa.pos >= wa.cur.buf.duration) wa.pos = 0; waStart(); ev("play"); }
    return Promise.resolve();
  }
  pause() {
    if (!wa.on) return el.pause();
    if (wa.paused) return;
    wa.pos = waPos();
    silence();
    wa.paused = true;
    ev("pause");
  }
  get volume() { return el.volume; }
  set volume(v) { el.volume = v; }
  get muted() { return el.muted; }
  set muted(v) { el.muted = v; }
  get playbackRate() { return el.playbackRate; }
  set playbackRate(v) { el.playbackRate = v; }
  set defaultPlaybackRate(v) { el.defaultPlaybackRate = v; }
  getAttribute(n) { return el.getAttribute(n); }
  removeAttribute(n) { wa.on = false; silence(); wa.cur = null; wa.cache.clear(); el.removeAttribute(n); }
})();
for (const type of ["timeupdate", "play", "pause", "volumechange", "loadedmetadata", "ended", "error"])
  el.addEventListener(type, () => { if (type === "volumechange") syncGain(); if (!wa.on || type === "volumechange") ev(type); });

// open starts song t, through Web Audio when gapless can take it, else through the element.
async function open(t, play, at) {
  const seq = ++wa.seq;
  silence();
  wa.paused = true;
  wa.cur = null;
  wa.pos = at;
  el.pause();
  const buf = P.gapless && P.rate === 1 && t.durationMs < GAPLESS_MAX ? await decoded(t).catch(() => null) : null;
  if (seq !== wa.seq) return;
  if (buf) {
    wa.on = true;
    if (el.getAttribute("src")) { el.removeAttribute("src"); el.load(); }
    wa.cur = { i: P.idx, t, buf, src: null, t0: 0 };
    wa.paused = true;
    wa.pos = Math.min(at, buf.duration);
    prune();
    ev("loadedmetadata");
    if (play) audio.play(); else ev("pause");
    if (P.panel === "info") drawPanel(); // the panel says which engine plays
    return;
  }
  const was = wa.on;
  wa.on = false;
  wa.cur = null;
  el.src = apiURL(ApiPaths.musicStream(t.id));
  if (at) el.addEventListener("loadedmetadata", () => (el.currentTime = at), { once: true });
  if (play) el.play().catch(() => {});
  else if (was) ev("pause");
  if (was && P.panel === "info") drawPanel();
}

// reopen moves the playing song to the other engine (gapless or speed changed), keeping place and play state.
function reopen() { if (cur()) open(cur(), !audio.paused, audio.currentTime || 0); }

// shown redraws everything that follows the current song.
function shown() {
  drawBar();
  markPlaying();
  mediaMeta();
  if (P.panel) drawPanel();
  save();
}
const cur = () => P.queue[P.idx];
const storeKey = () => "neko.music." + (P.user || "");

function save() {
  if (!P.user) return;
  try {
    localStorage.setItem(storeKey(), JSON.stringify({ queue: P.queue.slice(0, 2000), idx: P.idx, t: audio.currentTime || 0,
      shuffle: P.shuffle, repeat: P.repeat, vol: audio.volume, muted: audio.muted, rate: P.rate, gapless: P.gapless }));
  } catch {}
  requeue(); // every queue or mode change saves, so the scheduled next song follows here
}

function restore() {
  let s = null;
  try { s = JSON.parse(localStorage.getItem(storeKey()) || "null"); } catch {}
  if (!s) return;
  P.shuffle = !!s.shuffle;
  P.repeat = ["off", "all", "one"].includes(s.repeat) ? s.repeat : "off";
  audio.volume = Math.min(1, Math.max(0, +s.vol || 0.8));
  audio.muted = !!s.muted;
  P.gapless = !!s.gapless;
  setRate([0.75, 1, 1.25, 1.5].includes(+s.rate) ? +s.rate : 1);
  if (Array.isArray(s.queue) && s.queue[s.idx]) { P.queue = s.queue; load(s.idx, false, +s.t || 0); }
}

// load switches to queue item i; at seeks once the file's length is known.
function load(i, play = true, at = 0) {
  P.idx = i;
  const t = cur();
  if (!t) return;
  P.ab = { a: null, b: null };
  open(t, play, at);
  shown();
}

// playList starts a list at start; shuffle keeps start first and mixes the rest.
function playList(list, start = 0, shuffle = P.shuffle) {
  if (!list?.length) return;
  P.shuffle = shuffle;
  P.orig = list.slice();
  if (shuffle) { P.queue = [list[start], ...shuffled(list.filter((_, i) => i !== start))]; P.idx = 0; }
  else { P.queue = list.slice(); P.idx = start; }
  load(P.idx);
}

function next(auto = false) {
  if (auto && P.repeat === "one") { audio.currentTime = 0; audio.play().catch(() => {}); return; }
  if (P.idx + 1 < P.queue.length) return load(P.idx + 1);
  if (P.repeat === "all" && P.queue.length) return load(0);
  if (auto) { audio.currentTime = 0; drawBar(); } // end of the queue: stop on the last song
}

function prev() {
  if (audio.currentTime > 3 || (P.idx <= 0 && P.repeat !== "all")) { audio.currentTime = 0; return; }
  load(P.idx > 0 ? P.idx - 1 : P.queue.length - 1);
}

const toggle = () => (cur() ? (audio.paused ? audio.play().catch(() => {}) : audio.pause()) : null);

function setShuffle(on) {
  const t = cur();
  if (on && t) { P.orig = P.queue.slice(); P.queue = [t, ...shuffled(P.queue.filter((_, i) => i !== P.idx))]; P.idx = 0; }
  else if (!on && P.orig && t) { P.queue = P.orig; P.idx = Math.max(0, P.queue.findIndex((x) => x.id === t.id)); P.orig = null; }
  P.shuffle = on;
  drawBar(); if (P.panel === "queue") drawPanel(); save();
}

function enqueue(tracks, nextUp) {
  if (!tracks.length) return;
  if (!cur()) return playList(tracks, 0, false);
  P.queue.splice(nextUp ? P.idx + 1 : P.queue.length, 0, ...tracks);
  P.orig = null;
  toast(nextUp ? `接下來播放 ${tracks.length} 首` : `已加入播放佇列（${tracks.length} 首）`);
  if (P.panel === "queue") drawPanel();
  save();
}

// ---- speed, skip, A-B loop, sleep timer ----

function setRate(r) {
  const switching = cur() && P.gapless && (r === 1) !== (P.rate === 1); // gapless runs at 1x only
  P.rate = r;
  audio.defaultPlaybackRate = audio.playbackRate = r; // a new src falls back to the default rate
  if (switching) reopen();
  posState();
}

const nudge = (s) => { if (cur()) audio.currentTime = Math.min(Math.max(audio.currentTime + s, 0), audio.duration || 0); };

function setLoopA() {
  P.ab.a = audio.currentTime;
  if (P.ab.b != null && P.ab.b <= P.ab.a + 0.4) P.ab.b = null;
}

function setLoopB() {
  const now = audio.currentTime;
  if (P.ab.a != null && now > P.ab.a + 0.4) { P.ab.b = now; audio.currentTime = P.ab.a; }
  else P.ab = { a: now, b: null };
}

let sleepTick = 0;
function setSleep(s) {
  P.sleep = s;
  clearInterval(sleepTick);
  if (s?.end) sleepTick = setInterval(tickSleep, 1000);
  if (s) toast(s.track ? "已設定在這首歌播完後停止播放" : `已設定在 ${Math.round((s.end - Date.now()) / 60000)} 分鐘後停止播放`);
}

function tickSleep() {
  if (P.sleep?.end && Date.now() >= P.sleep.end) return stopForSleep();
  const el = $("#sleepLeft");
  if (el) el.textContent = sleepLabel();
}

function stopForSleep() {
  setSleep(null);
  audio.pause();
  toast("已依睡眠定時器停止播放");
  if (P.panel === "info") drawPanel();
}

const sleepLabel = () => {
  if (!P.sleep) return "";
  if (P.sleep.track) return "這首歌播完後停止";
  const s = Math.max(0, Math.ceil((P.sleep.end - Date.now()) / 1000));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")} 後停止`;
};

// ---- the bar ----

document.body.insertAdjacentHTML("beforeend", `
<div class="np glass" id="np" hidden>
  <div class="now"><button class="art" id="npArt" title="前往專輯"></button>
    <div class="meta"><b id="npTitle"></b><small id="npSub"></small></div>
    <button class="ib fav" id="npFav"></button></div>
  <div class="ctl"><div class="btns">
      <button class="ib" id="npShuf" title="隨機播放">${icon("shuffle")}</button>
      <button class="ib" id="npPrev" title="上一首">${icon("skip_previous", "f")}</button>
      <button class="pp" id="npPlay"></button>
      <button class="ib" id="npNext" title="下一首">${icon("skip_next", "f")}</button>
      <button class="ib" id="npRep"></button>
      <button class="ib" id="npOpen" title="打開音樂">${icon("open_in_full")}</button></div>
    <div class="prog"><span class="num" id="npCur">0:00</span><input type="range" class="rng" id="npSeek" min="0" max="1000" value="0" aria-label="播放進度"><span class="num" id="npDur">0:00</span></div></div>
  <div class="right">
    <button class="ib" id="npInfo" title="播放控制與音質">${icon("tune")}</button>
    <button class="ib" id="npLyr" title="歌詞">${icon("lyrics")}</button>
    <button class="ib" id="npQue" title="播放佇列">${icon("queue_music")}</button>
    <button class="ib" id="npMute"></button>
    <input type="range" class="rng vol" id="npVol" min="0" max="100" aria-label="音量"></div>
</div>
<section class="mpanel glass" id="mpanel" hidden></section>`);
const bar = $("#np"), panel = $("#mpanel");

function drawBar() {
  const t = cur();
  syncShown();
  if (!t) return;
  $("#npArt").innerHTML = art(t.hasCover && t.id);
  $("#npTitle").textContent = t.title;
  $("#npSub").textContent = `${t.artist} · ${t.album}`;
  $("#npFav").innerHTML = icon("favorite", t.fav ? "f" : "");
  $("#npFav").classList.toggle("lit", !!t.fav);
  $("#npFav").title = t.fav ? "取消喜歡" : "喜歡";
  $("#npPlay").innerHTML = icon(audio.paused ? "play_arrow" : "pause", "f");
  $("#npPlay").title = audio.paused ? "播放" : "暫停";
  $("#npShuf").classList.toggle("act", P.shuffle);
  $("#npShuf").ariaPressed = P.shuffle;
  $("#npRep").innerHTML = icon(P.repeat === "one" ? "repeat_one" : "repeat");
  $("#npRep").classList.toggle("act", P.repeat !== "off");
  $("#npRep").title = { off: "重複播放：關", all: "重複播放：全部", one: "重複播放：單曲" }[P.repeat];
  $("#npMute").innerHTML = icon(audio.muted || !audio.volume ? "volume_off" : audio.volume < 0.5 ? "volume_down" : "volume_up");
  $("#npMute").title = audio.muted ? "取消靜音" : "靜音";
  $("#npLyr").classList.toggle("on", P.panel === "lyrics");
  $("#npQue").classList.toggle("on", P.panel === "queue");
  $("#npInfo").classList.toggle("on", P.panel === "info");
  $("#npInfo").classList.toggle("act", P.rate !== 1 || P.ab.a != null || !!P.sleep);
  setRange($("#npVol"), Math.round((audio.muted ? 0 : audio.volume) * 100));
  drawTime();
}

function setRange(r, v) { r.value = v; r.style.setProperty("--p", (100 * (v - r.min)) / (r.max - r.min) + "%"); }

let seeking = false;
function drawTime() {
  const d = audio.duration || (cur()?.durationMs || 0) / 1000;
  $("#npCur").textContent = dur(audio.currentTime * 1000);
  $("#npDur").textContent = dur(d * 1000);
  if (!seeking) setRange($("#npSeek"), d ? Math.round((audio.currentTime / d) * 1000) : 0);
}

// Full bar inside the music space, a small one bottom-right elsewhere; hidden when signed out.
function syncShown() {
  const shown = !!cur() && !$("#app").hidden;
  bar.hidden = !shown;
  panel.hidden = !shown || !P.panel || !inMusic();
  bar.classList.toggle("mini", !inMusic());
  place();
}

function place() {
  const r = $("#view").getBoundingClientRect();
  if (!r.width) return;
  const pad = 16, mini = !inMusic();
  bar.style.left = mini ? "auto" : r.left + pad + "px";
  bar.style.right = innerWidth - r.right + pad + "px";
  bar.style.bottom = innerHeight - r.bottom + pad + "px";
  panel.style.right = innerWidth - r.right + pad + "px";
  panel.style.top = r.top + pad + "px";
  panel.style.bottom = innerHeight - r.bottom + pad + 76 + 12 + "px";
}
new ResizeObserver(place).observe($("#view"));
addEventListener("resize", place);
addEventListener("hashchange", syncShown);
// Sign-out (the app hides) stops the music; sign-in restores that user's queue.
new MutationObserver(() => {
  if ($("#app").hidden) { audio.pause(); P.queue = []; P.idx = -1; P.user = null; P.panel = ""; setSleep(null); audio.removeAttribute("src"); }
  else if (session.me && P.user !== session.me.id) { P.user = session.me.id; restore(); }
  syncShown();
}).observe($("#app"), { attributes: true, attributeFilter: ["hidden"] });

$("#npPlay").onclick = toggle;
$("#npNext").onclick = () => next();
$("#npPrev").onclick = prev;
$("#npShuf").onclick = () => setShuffle(!P.shuffle);
$("#npRep").onclick = () => { P.repeat = { off: "all", all: "one", one: "off" }[P.repeat]; drawBar(); save(); };
$("#npFav").onclick = () => cur() && setFav([cur()], !cur().fav);
$("#npArt").onclick = () => cur() && (location.hash = "#/music/album/" + enc(cur().albumId));
$("#npOpen").onclick = () => (location.hash = "#/music");
$("#npMute").onclick = () => { audio.muted = !audio.muted; if (!audio.muted && !audio.volume) audio.volume = 0.5; };
$("#npVol").oninput = (e) => { audio.volume = e.target.value / 100; audio.muted = false; };
$("#npSeek").oninput = (e) => { seeking = true; setRange(e.target, e.target.value); const d = audio.duration || 0; $("#npCur").textContent = dur((e.target.value / 1000) * d * 1000); };
$("#npSeek").onchange = (e) => { seeking = false; if (audio.duration) audio.currentTime = (e.target.value / 1000) * audio.duration; };
$("#npLyr").onclick = () => togglePanel("lyrics");
$("#npQue").onclick = () => togglePanel("queue");
$("#npInfo").onclick = () => togglePanel("info");

let saved = 0;
audio.addEventListener("timeupdate", () => {
  if (P.ab.b != null && audio.currentTime >= P.ab.b) audio.currentTime = P.ab.a;
  drawTime();
  syncLyrics();
  if (Date.now() - saved > 5000) { saved = Date.now(); save(); posState(); }
});
for (const ev of ["play", "pause"]) audio.addEventListener(ev, () => { drawBar(); markPlaying(); if ("mediaSession" in navigator) navigator.mediaSession.playbackState = audio.paused ? "paused" : "playing"; save(); });
audio.addEventListener("volumechange", () => { drawBar(); save(); });
audio.addEventListener("loadedmetadata", drawTime);
audio.addEventListener("ended", () => (P.sleep?.track ? stopForSleep() : next(true)));
audio.addEventListener("error", () => { if (audio.getAttribute("src") && cur()) toast(`無法播放「${cur().title}」`, true); });
addEventListener("pagehide", save);

// ---- OS media controls ----

function mediaMeta() {
  const t = cur();
  if (!("mediaSession" in navigator) || !t) return;
  navigator.mediaSession.metadata = new MediaMetadata({ title: t.title, artist: t.artist, album: t.album,
    artwork: t.hasCover ? [{ src: new URL(cover(t.id), location.href).href, sizes: "512x512", type: "image/jpeg" }] : [] });
}
function posState() {
  if (!("mediaSession" in navigator) || !audio.duration) return;
  try { navigator.mediaSession.setPositionState({ duration: audio.duration, position: Math.min(audio.currentTime, audio.duration), playbackRate: audio.playbackRate }); } catch {}
}
if ("mediaSession" in navigator) {
  const ms = navigator.mediaSession, set = (a, fn) => { try { ms.setActionHandler(a, fn); } catch {} };
  set("play", () => audio.play().catch(() => {}));
  set("pause", () => audio.pause());
  set("previoustrack", prev);
  set("nexttrack", () => next());
  set("seekto", (d) => { audio.currentTime = d.seekTime; posState(); });
  set("seekbackward", (d) => { audio.currentTime = Math.max(0, audio.currentTime - (d.seekOffset || 10)); posState(); });
  set("seekforward", (d) => { audio.currentTime = Math.min(audio.duration || 0, audio.currentTime + (d.seekOffset || 10)); posState(); });
}

// ---- queue and lyrics panel ----

function togglePanel(which) {
  P.panel = P.panel === which ? "" : which;
  if (P.panel && !inMusic()) location.hash = "#/music";
  drawPanel();
  drawBar();
}

// lines: { t, words (the line's text), parts (timed words), tr (translation or romanization) }.
const lyr = { id: null, lines: [], synced: false, at: -1, source: "", parts: false, raf: 0 };
const lyricSources = { betterlyrics: "Better Lyrics", lyricsplus: "LyricsPlus", binilyrics: "BiniLyrics", kugou: "酷狗音樂", qq: "QQ 音樂", netease: "網易雲音樂", lrclib: "LRCLIB" };

async function drawPanel() {
  syncShown();
  if (!P.panel || !cur()) return;
  if (P.panel === "info") drawInfo();
  else if (P.panel === "queue") {
    const last = P.queue.length - 1;
    const row = (t, i) => `<div class="qrow ${i === P.idx ? "on" : ""}" data-q="${i}" ${i > P.idx ? 'draggable="true"' : ""}>${art(t.hasCover && t.id, "qa")}
      <div class="meta"><b>${esc(t.title)}</b><small>${esc(t.artist)}</small></div><span class="num dim">${dur(t.durationMs)}</span>
      ${i === P.idx ? "" : `<span class="qmv"><button class="ib" data-qmv="${i},-1" title="上移" ${i <= P.idx + 1 ? "disabled" : ""}>${icon("arrow_upward")}</button><button class="ib" data-qmv="${i},1" title="下移" ${i >= last ? "disabled" : ""}>${icon("arrow_downward")}</button></span>
        <button class="ib" data-qdel="${i}" title="從佇列移除">${icon("close")}</button>`}</div>`;
    const up = P.queue.slice(P.idx + 1);
    panel.innerHTML = `<div class="phead"><b>播放佇列</b><span class="grow"></span>${up.length ? `<button class="btn txt sm" id="qClear">清除接下來</button>` : ""}
      <button class="ib" data-pclose title="關閉">${icon("close")}</button></div>
      <div class="pbody"><div class="sec">正在播放</div>${row(cur(), P.idx)}
      ${up.length ? `<div class="sec">接下來 · ${up.length} 首</div>${up.map((t, k) => row(t, P.idx + 1 + k)).join("")}` : `<p class="dim pnote">佇列裡沒有其他歌曲了。</p>`}</div>`;
    // Only what comes next moves, so the playing song keeps its place.
    const move = (from, to) => {
      if (from === to || from <= P.idx || to <= P.idx || to >= P.queue.length) return;
      P.queue.splice(to, 0, ...P.queue.splice(from, 1));
      P.orig = null; drawPanel(); save();
    };
    $$("[data-q]", panel).forEach((r) => (r.onclick = (e) => !e.target.closest("button") && load(+r.dataset.q)));
    $$("[data-qdel]", panel).forEach((b) => (b.onclick = () => { P.queue.splice(+b.dataset.qdel, 1); P.orig = null; drawPanel(); save(); }));
    $$("[data-qmv]", panel).forEach((b) => (b.onclick = () => { const [i, d] = b.dataset.qmv.split(",").map(Number); move(i, i + d); }));
    const body = $(".pbody", panel);
    let from = -1;
    body.ondragstart = (e) => { from = +e.target.closest("[data-q]")?.dataset.q; e.dataTransfer.effectAllowed = "move"; };
    body.ondragover = (e) => { const r = e.target.closest("[draggable]"); if (from < 0 || !r) return; e.preventDefault(); $$(".drop", body).forEach((x) => x.classList.remove("drop")); r.classList.add("drop"); };
    body.ondragend = () => { from = -1; $$(".drop", body).forEach((x) => x.classList.remove("drop")); };
    body.ondrop = (e) => { const r = e.target.closest("[draggable]"); e.preventDefault(); if (r && from >= 0) move(from, +r.dataset.q); };
    $("#qClear", panel)?.addEventListener("click", () => { P.queue.length = P.idx + 1; P.orig = null; drawPanel(); save(); });
  } else {
    const t = cur();
    panel.innerHTML = `<div class="phead"><b>歌詞</b><span class="dim ell">${esc(t.title)}</span><span class="grow"></span>
      <button class="ib" data-pclose title="關閉">${icon("close")}</button></div><div class="pbody lyr" id="lyrBody"><div class="loading">${icon("progress_activity")}</div></div>`;
    if (lyr.id !== t.id) {
      lyr.id = t.id; lyr.lines = []; lyr.synced = false; lyr.source = ""; lyr.parts = false;
      try {
        const r = await api("GET", ApiPaths.musicLyrics(t.id));
        if (lyr.id !== t.id) return;
        lyr.synced = r.synced;
        lyr.source = r.source || "";
        lyr.lines = r.synced && r.lines?.length
          ? r.lines.map((l) => ({ t: l.t, words: l.text, parts: l.words || [], tr: l.tr || l.roma || "", duet: !!l.duet }))
          : r.synced ? parseLRC(r.lyrics) : r.lyrics.split(/\r?\n/).map((words) => ({ t: -1, words }));
        lyr.parts = lyr.lines.some((l) => l.parts?.length);
      } catch {}
    }
    if (P.panel !== "lyrics" || cur()?.id !== t.id) return;
    const body = $("#lyrBody", panel);
    body.classList.toggle("synced", lyr.synced);
    const line = (l, i) => `<p data-l="${i}"${l.duet ? ' class="duet"' : ""}>${l.parts?.length ? l.parts.map((w) => `<span class="w${w.bg ? " bg" : ""}">${esc(w.text)}</span>`).join("") : esc(l.words) || "&nbsp;"}${l.tr && l.words ? `<small>${esc(l.tr)}</small>` : ""}</p>`;
    body.innerHTML = lyr.lines.some((l) => l.words.trim())
      ? lyr.lines.map(line).join("") + (lyricSources[lyr.source] ? `<div class="credit dim">歌詞來源：${lyricSources[lyr.source]}</div>` : "")
      : `<div class="empty">${icon("lyrics")}<h3>沒有歌詞</h3><p>網路上也找不到這首歌的歌詞。可以在歌曲旁放一個同名的 .lrc 檔。</p></div>`;
    if (lyr.synced) $$("[data-l]", body).forEach((p) => (p.onclick = () => { audio.currentTime = lyr.lines[+p.dataset.l].t; audio.play().catch(() => {}); }));
    lyr.at = -1;
    syncLyrics();
    if (lyr.parts && !lyr.raf) lyr.raf = requestAnimationFrame(lyricWords);
  }
  $("[data-pclose]", panel).onclick = () => togglePanel(P.panel);
}

// The output device's rate, read once from an AudioContext (the browser mixes everything to it).
let outRate;
function outputRate() {
  if (outRate === undefined) try { const c = new AudioContext(); outRate = c.sampleRate; c.close(); } catch { outRate = 0; }
  return outRate;
}

// The info panel: the signal path for the playing song, then skip, A-B loop, speed and sleep timer.
function drawInfo() {
  const t = cur(), out = outputRate(), lossless = isLossless(t.codec);
  const spec = [t.codec, t.bitDepth && t.sampleRate ? `${t.bitDepth}-bit / ${khz(t.sampleRate)} kHz` : t.sampleRate ? `${khz(t.sampleRate)} kHz` : "", t.bitrate ? `${n(t.bitrate)} kbps` : ""].filter(Boolean).join(" · ");
  const verdict = !lossless ? "標準音質" : isHiRes(t) ? "高解析度無損" : "無損";
  const resampled = out && t.sampleRate && Math.abs(out - t.sampleRate) > 150;
  const note = !lossless ? "來源是有損壓縮的音檔。"
    : P.rate !== 1 ? `正在以 ${P.rate}x 播放，瀏覽器會做時間伸縮。`
    : resampled ? `瀏覽器會將 ${khz(t.sampleRate)} kHz 的音訊重新取樣成輸出裝置的 ${khz(out)} kHz。`
    : "音訊以原本的取樣率送到輸出裝置。";
  const node = (ic, title, primary, secondary, ok) => `<div class="sp"><span class="spi">${icon(ic)}</span><div class="meta"><small>${title}</small><b>${esc(primary)}</b>${secondary ? `<small>${esc(secondary)}</small>` : ""}</div><span class="dot ${ok ? "ok" : ""}"></span></div>`;
  const chip = (attr, label, on) => `<button class="chip ${on ? "on" : ""}" ${attr} aria-pressed="${!!on}">${label}</button>`;
  const ab = P.ab;
  panel.innerHTML = `<div class="phead"><b>播放控制與音質</b><span class="grow"></span><button class="ib" data-pclose title="關閉">${icon("close")}</button></div>
    <div class="pbody minfo">
      <div class="verdict ${lossless ? "ok" : ""}"><b>${verdict}</b><small>${esc(note)}</small></div>
      <div class="sec">訊號路徑</div>
      ${node("music_note", "來源檔案", badge(t) || "未知格式", spec, lossless)}
      ${node("memory", "解碼", wa.on ? "Web Audio · 無間隙" : "瀏覽器", P.rate === 1 ? "原速播放" : `倍速 ${P.rate}x · 時間伸縮`, P.rate === 1)}
      ${node("volume_up", "輸出", "系統音訊輸出", out ? `${khz(out)} kHz${resampled ? " · 重新取樣" : ""}` : "", !resampled)}
      <div class="gapless"><span><b>無間隙播放</b><small>${!P.gapless ? "開啟後，下一首會從這首結束的那一刻接著播放，適合現場錄音與連續的專輯。"
        : P.rate !== 1 ? "以 1x 播放時才會無間隙。" : wa.on ? "這首歌已載入記憶體，下一首會無縫接上。" : "這首歌太長或無法解碼，改用一般方式播放。"}</small></span>
        <button type="button" class="sw" id="gapSw" role="switch" aria-checked="${P.gapless}" aria-label="無間隙播放"></button></div>
      <div class="sec">跳轉</div>
      <div class="chips">${chip('data-nudge="-5"', `${icon("skip_previous")}倒退 5 秒`)}${chip('data-nudge="5"', `快轉 5 秒${icon("skip_next")}`)}</div>
      <div class="sec">A-B 段落循環</div>
      <div class="chips">${chip("data-loop=a", `A${ab.a != null ? ` · ${dur(ab.a * 1000)}` : ""}`, ab.a != null)}${chip("data-loop=b", `B${ab.b != null ? ` · ${dur(ab.b * 1000)}` : ""}`, ab.b != null)}${ab.a != null ? chip("data-loop=clear", "清除") : ""}</div>
      <p class="dim pnote">${ab.b != null ? "正在循環 A 到 B 這一段。" : ab.a != null ? "播到想結束的地方，再按 B。" : "先在段落開頭按 A，再在結尾按 B。"}</p>
      <div class="sec">播放速度</div>
      <div class="chips">${[0.75, 1, 1.25, 1.5].map((r) => chip(`data-rate="${r}"`, r + "x", P.rate === r)).join("")}</div>
      <div class="sec">睡眠定時器</div>
      <div class="chips">${chip("data-sleep=track", "本曲結束", P.sleep?.track)}${[15, 30, 60].map((m) => chip(`data-sleep="${m}"`, `${m} 分鐘`)).join("")}${P.sleep ? chip("data-sleep=off", "關閉") : ""}</div>
      ${P.sleep ? `<p class="dim pnote num" id="sleepLeft">${sleepLabel()}</p>` : ""}
    </div>`;
  const redo = () => { drawInfo(); drawBar(); $("[data-pclose]", panel).onclick = () => togglePanel("info"); };
  $("#gapSw", panel).onclick = () => { P.gapless = !P.gapless; save(); redo(); reopen(); };
  $$("[data-nudge]", panel).forEach((b) => (b.onclick = () => nudge(+b.dataset.nudge)));
  $$("[data-loop]", panel).forEach((b) => (b.onclick = () => { const k = b.dataset.loop; k === "a" ? setLoopA() : k === "b" ? setLoopB() : (P.ab = { a: null, b: null }); redo(); }));
  $$("[data-rate]", panel).forEach((b) => (b.onclick = () => { setRate(+b.dataset.rate); save(); redo(); }));
  $$("[data-sleep]", panel).forEach((b) => (b.onclick = () => { const k = b.dataset.sleep; setSleep(k === "off" ? null : k === "track" ? { track: true } : { end: Date.now() + k * 60000 }); redo(); }));
}

// parseLRC reads "[mm:ss.xx]words" lines (several stamps per line allowed) into time-sorted lines.
export function parseLRC(text) {
  const out = [];
  for (const line of String(text).split(/\r?\n/)) {
    const stamps = [...line.matchAll(/\[(\d{1,3}):(\d{2}(?:[.:]\d{1,3})?)\]/g)];
    const words = line.replace(/\[[^\]]*\]/g, "").trim();
    for (const m of stamps) out.push({ t: +m[1] * 60 + parseFloat(m[2].replace(":", ".")), words });
  }
  return out.sort((a, b) => a.t - b.t);
}

function syncLyrics() {
  if (P.panel !== "lyrics" || !lyr.synced || lyr.id !== cur()?.id) return;
  let at = -1;
  for (let i = 0; i < lyr.lines.length && lyr.lines[i].t <= audio.currentTime + 0.15; i++) at = i;
  if (at === lyr.at) return;
  lyr.at = at;
  const body = $("#lyrBody");
  $$(".cur", body).forEach((p) => p.classList.remove("cur"));
  const p = body && $(`[data-l="${at}"]`, body);
  if (p) { p.classList.add("cur"); body.scrollTo({ top: p.offsetTop - body.clientHeight / 2 + p.offsetHeight / 2, behavior: "smooth" }); }
}

// Word-by-word lyrics: every frame, each word of the sung line brightens by how much of it has been sung.
function lyricWords() {
  if (P.panel !== "lyrics" || !lyr.parts || lyr.id !== cur()?.id) { lyr.raf = 0; return; }
  syncLyrics();
  const l = lyr.lines[lyr.at], p = l?.parts.length && $(`#lyrBody [data-l="${lyr.at}"]`);
  if (p) {
    const now = audio.currentTime;
    $$(".w", p).forEach((s, k) => {
      const w = l.parts[k];
      s.style.setProperty("--p", w.d > 0 ? Math.min(Math.max((now - w.t) / w.d, 0), 1) : now >= w.t ? 1 : 0);
    });
  }
  lyr.raf = requestAnimationFrame(lyricWords);
}

// ================= shared actions =================

async function setFav(tracks, on) {
  await busy(null, async () => {
    for (const t of tracks) await api(on ? "PUT" : "DELETE", (on ? ApiPaths.musicFavoritePut : ApiPaths.musicFavoriteDelete)(t.id));
    const ids = new Set(tracks.map((t) => t.id));
    for (const list of [P.queue, ...Object.values(state.lists)]) for (const t of list) if (ids.has(t.id)) t.fav = on;
    $$("[data-fav]").forEach((b) => ids.has(b.dataset.fav) && (b.innerHTML = icon("favorite", on ? "f" : ""), b.classList.toggle("lit", on)));
    drawBar();
    dispatchEvent(new Event("neko:musicfav"));
    toast(on ? (tracks.length > 1 ? `已喜歡 ${tracks.length} 首` : "已加到喜歡的歌曲") : "已從喜歡的歌曲移除");
  });
}

async function addToPlaylist(tracks) {
  const lists = await api("GET", ApiPaths.playlists).catch(() => []);
  const r = await sheet(`<h3>加到播放清單</h3>${tracks.length > 1 ? `<p>${tracks.length} 首歌</p>` : `<p>${esc(tracks[0].title)}</p>`}
    ${lists.length ? `<div class="mpick">${lists.map((p) => `<button type="button" class="mi" data-pl="${esc(p.id)}">${icon("playlist_play")}<span>${esc(p.name)}</span><span class="k">${p.tracks} 首</span></button>`).join("")}</div>` : ""}
    <label>新播放清單<input type="text" name="plname" maxlength="200" placeholder="名稱" autocomplete="off"></label>
    <div class="row"><button type="button" class="btn txt" data-close>取消</button><button type="submit" class="btn pri">建立並加入</button></div>`, (form, close) => {
    $$("[data-pl]", form).forEach((b) => (b.onclick = () => close({ id: b.dataset.pl, name: lists.find((p) => p.id === b.dataset.pl).name })));
    form.onsubmit = (e) => { e.preventDefault(); const v = form.querySelector("input").value.trim(); if (v) close({ name: v, create: true }); else form.querySelector("input").focus(); };
  });
  if (!r) return;
  const trackIds = tracks.map((t) => t.id);
  await busy(null, async () => {
    if (r.create) await api("POST", ApiPaths.playlistCreate, { name: r.name, trackIds });
    else await api("POST", ApiPaths.playlistAddItems(r.id), { trackIds });
    toast(`已加到「${r.name}」`);
  });
}

async function newPlaylist() {
  const r = await dialog({ title: "新播放清單", fields: [{ label: "名稱", name: "name" }], ok: "建立" });
  if (r) await busy(null, async () => { const p = await api("POST", ApiPaths.playlistCreate, { name: r.name }); location.hash = "#/music/playlist/" + enc(p.id); });
}

function trackMenu(at, t, list, extra = []) {
  menu(at, [
    { icon: "play_arrow", label: "播放", run: () => playList(list, list.indexOf(t)) },
    { icon: "playlist_play", label: "接下來播放", run: () => enqueue([t], true) },
    { icon: "queue_music", label: "加入播放佇列", run: () => enqueue([t], false) },
    { icon: "playlist_add", label: "加到播放清單…", run: () => addToPlaylist([t]) },
    { icon: "favorite", label: t.fav ? "取消喜歡" : "喜歡", run: () => setFav([t], !t.fav) },
    { icon: "album", label: "前往專輯", run: () => (location.hash = "#/music/album/" + enc(t.albumId)) },
    { icon: "mic", label: "前往演出者", run: () => (location.hash = "#/music/artist/" + enc(t.artistId)) },
    { icon: "download", label: "下載", run: () => { const a = document.createElement("a"); a.href = apiURL(ApiPaths.musicStream(t.id)); a.download = ""; a.click(); } },
    ...extra,
  ]);
}

function markPlaying() {
  const id = cur()?.id;
  $$(".trk tr[data-id]").forEach((r) => r.classList.toggle("playing", r.dataset.id === id));
  $$(".trk").forEach((t) => t.classList.toggle("paused", audio.paused));
}

// ---- track table ----
// opts: album (show album column), cover (thumb in title), num ("track" | "index"), playlist (id, for remove/reorder)
function trackTable(key, list, opts = {}) {
  state.lists[key] = list;
  const sortable = opts.sort;
  const th = (k, label, cls = "") => `<th class="${cls}">${sortable ? `<button class="srt ${sortable.by === k ? "on" : ""}" data-sort="${k}">${label}${sortable.by === k ? icon(sortable.dir > 0 ? "arrow_upward" : "arrow_downward") : ""}</button>` : label}</th>`;
  return `<table class="trk" data-list="${key}"><thead><tr><th class="no">#</th>${th("title", "標題")}${th("artist", "演出者", "c-ar")}${opts.album ? th("album", "專輯", "c-al") : ""}${opts.fmt ? `<th class="c-fm">格式</th>` : ""}${th("dur", "長度", "r")}<th class="act"></th></tr></thead>
    <tbody>${list.map((t, i) => `<tr data-i="${i}" data-id="${esc(t.id)}" ${opts.playlist ? 'draggable="true"' : ""}>
      <td class="no"><span class="n">${opts.num === "track" ? t.track || "" : i + 1}</span>${icon("graphic_eq", "f eq")}${icon("play_arrow", "f pl")}</td>
      <td class="nm">${opts.cover ? art(t.hasCover && t.id, "tc") : ""}<span>${esc(t.title)}</span></td>
      <td class="dim c-ar"><a href="#/music/artist/${enc(t.artistId)}">${esc(t.artist)}</a></td>
      ${opts.album ? `<td class="dim c-al"><a href="#/music/album/${enc(t.albumId)}">${esc(t.album)}</a></td>` : ""}
      ${opts.fmt ? `<td class="c-fm"><span class="fmt ${isHiRes(t) ? "hr" : ""}">${esc(badge(t))}</span></td>` : ""}
      <td class="r num dim">${dur(t.durationMs)}</td>
      <td class="act"><button class="ib fav ${t.fav ? "lit" : ""}" data-fav="${esc(t.id)}" title="喜歡">${icon("favorite", t.fav ? "f" : "")}</button><button class="ib" data-more aria-haspopup="menu" title="更多">${icon("more_vert")}</button></td></tr>`).join("")}</tbody></table>`;
}

function wireTracks(root, key, opts = {}) {
  const tbl = $(`.trk[data-list="${key}"]`, root);
  if (!tbl) return;
  const list = state.lists[key];
  tbl.onclick = (e) => {
    const s = e.target.closest("[data-sort]");
    if (s) return opts.onSort?.(s.dataset.sort);
    const tr = e.target.closest("tr[data-i]");
    if (!tr || e.target.closest("a")) return;
    const t = list[+tr.dataset.i];
    if (e.target.closest("[data-fav]")) return setFav([t], !t.fav);
    if (e.target.closest("[data-more]")) return trackMenu(e.target.closest("[data-more]"), t, list, opts.extra?.(t, +tr.dataset.i) ?? []);
    cur()?.id === t.id && !audio.paused ? audio.pause() : cur()?.id === t.id ? audio.play().catch(() => {}) : playList(list, +tr.dataset.i);
  };
  tbl.oncontextmenu = (e) => {
    const tr = e.target.closest("tr[data-i]");
    if (!tr) return;
    e.preventDefault();
    trackMenu({ x: e.clientX, y: e.clientY }, list[+tr.dataset.i], list, opts.extra?.(list[+tr.dataset.i], +tr.dataset.i) ?? []);
  };
  if (opts.onMove) { // drag a row to reorder (playlists)
    let from = -1;
    tbl.ondragstart = (e) => { from = +e.target.closest("tr[data-i]")?.dataset.i; e.dataTransfer.effectAllowed = "move"; };
    tbl.ondragover = (e) => { const tr = e.target.closest("tbody tr"); if (from < 0 || !tr) return; e.preventDefault(); $$(".drop", tbl).forEach((r) => r.classList.remove("drop")); tr.classList.add("drop"); };
    tbl.ondragend = () => { from = -1; $$(".drop", tbl).forEach((r) => r.classList.remove("drop")); };
    tbl.ondrop = (e) => { const tr = e.target.closest("tbody tr"); e.preventDefault(); if (tr && from >= 0) opts.onMove(from, +tr.dataset.i); };
  }
  markPlaying();
}

// ---- tiles ----

const albumTile = (a) => `<div class="mal"><div class="cvw"><a href="#/music/album/${enc(a.id)}" tabindex="-1">${art(a.coverId, "cv")}</a>
  <button class="play" data-play-alb="${esc(a.id)}" title="播放「${esc(a.title)}」">${icon("play_arrow", "f")}</button></div>
  <a class="t" href="#/music/album/${enc(a.id)}"><b>${esc(a.title)}</b></a><small><a href="#/music/artist/${enc(a.artistId)}">${esc(a.artist)}</a>${a.year ? ` · ${a.year}` : ""}</small></div>`;
const playlistTile = (p) => `<div class="mal"><div class="cvw"><a href="#/music/playlist/${enc(p.id)}" tabindex="-1">${p.coverId ? art(p.coverId, "cv") : `<span class="cv noart">${icon("queue_music")}</span>`}</a>
  ${p.tracks ? `<button class="play" data-play-pl="${esc(p.id)}" title="播放「${esc(p.name)}」">${icon("play_arrow", "f")}</button>` : ""}</div>
  <a class="t" href="#/music/playlist/${enc(p.id)}"><b>${esc(p.name)}</b></a><small>${n(p.tracks)} 首</small></div>`;

function wireTiles(root) {
  $$("[data-play-alb]", root).forEach((b) => (b.onclick = () => busy(b, async () => playList((await api("GET", ApiPaths.musicAlbum(b.dataset.playAlb))).tracks, 0, false))));
  $$("[data-play-pl]", root).forEach((b) => (b.onclick = () => busy(b, async () => playList((await api("GET", ApiPaths.playlist(b.dataset.playPl))).tracks, 0, false))));
  $$("[data-play-liked]", root).forEach((b) => (b.onclick = () => busy(b, async () => playList(await api("GET", ApiPaths.musicTracks, null, { fav: 1 }), 0, false))));
}

// ---- upload ----

export async function pickMusicUpload() {
  const sum = state.sum || (await api("GET", ApiPaths.music).catch(() => null));
  if (!sum?.uploadLib) return toast("沒有可以上傳的儲存空間", true);
  const inp = document.createElement("input");
  inp.type = "file";
  inp.multiple = true;
  inp.accept = "audio/*,.flac,.m4a,.opus,.ogg,.dsf,.aif,.aiff,.lrc";
  inp.onchange = async () => {
    const files = [...inp.files];
    let ok = 0;
    for (const f of files) {
      toast(`正在上傳 ${ok + 1} / ${files.length}：${f.name}`);
      try {
        const res = await fetch(apiURL(ApiPaths.fileUpload, { lib: sum.uploadLib, path: (sum.uploadDir ? sum.uploadDir + "/" : "") + f.name, rename: "1" }), {
          method: "PUT", headers: { Authorization: "Bearer " + session.token, "Content-Type": "application/octet-stream" }, body: f });
        if (!res.ok) throw new Error((await res.json().catch(() => null))?.error || `上傳失敗 (${res.status})`);
        ok++;
      } catch (e) { toast(`${f.name}：${e.message}`, true); }
    }
    if (!ok) return;
    toast(`已上傳 ${ok} 個檔案，正在讀取歌曲資訊…`);
    // Tags are read by a background job; redraw once it has had a moment.
    for (const ms of [2500, 8000]) setTimeout(() => inMusic() && dispatchEvent(new HashChangeEvent("hashchange")), ms);
  };
  inp.click();
}

// ================= pages =================

export async function showMusic(view, parts) {
  const [sub = "", ...rest] = parts;
  const arg = rest.join("/");
  state.lists = {};
  view.innerHTML = `<div class="loading">${icon("progress_activity")}</div>`;
  const pages = { "": home, albums, album, artists, artist, songs, lossless, playlists, playlist, liked, search };
  await (pages[sub] || home)(view, arg, nav.gen);
  syncShown();
}

const live = (gen) => gen === nav.gen;
const scroll = (html, cls = "") => `<div class="scroll mus ${cls}">${html}</div>`;
const empty = (ic, title, text) => `<div class="empty full">${icon(ic)}<h3>${title}</h3>${text ? `<p>${text}</p>` : ""}</div>`;

async function home(view, _, gen) {
  const [sum, albs, lists] = await Promise.all([api("GET", ApiPaths.music), api("GET", ApiPaths.musicAlbums, null, { sort: "recent" }), api("GET", ApiPaths.playlists)]);
  if (!live(gen)) return;
  state.sum = sum;
  const headline = `<div class="head"><span class="ptitle">音樂</span><span class="psub num">${n(sum.albums)} 張專輯 · ${n(sum.tracks)} 首${sum.source ? ` · 來自「${esc(sum.source)}」` : ""}</span>${sourceChip(sum)}</div>`;
  if (!sum.tracks) {
    view.innerHTML = headline + empty("library_music", "還沒有音樂", `把音樂檔放進儲存空間${sum.uploadDir ? `的「${esc(sum.uploadDir)}」資料夾` : ""}，或按「上傳」。檔案在伺服器上直接放進去的話，請管理員到「管理 → 儲存空間」重新掃描。`);
    wireSources(view, sum, gen);
    return;
  }
  view.innerHTML = headline + scroll(`<div class="sec">最近加入</div><div class="mrow">${albs.slice(0, 6).map(albumTile).join("")}</div>
    <div class="sec">播放清單</div><div class="mrow">${lists.slice(0, 6).map(playlistTile).join("")}
      ${lists.length < 6 ? `<div class="mal"><button class="cv noart newpl" id="newPl">${icon("add")}</button><b>新播放清單</b><small>&nbsp;</small></div>` : ""}</div>`);
  wireTiles(view);
  wireSources(view, sum, gen);
  $("#newPl", view)?.addEventListener("click", newPlaylist);
}

// The libraries music comes from, kept on the NAS for every device (musicLibs [] is every library).
const sourceIds = (sum) => new Set(sum.musicLibs?.length ? sum.musicLibs : (sum.libraries || []).map((l) => l.id));
function sourceChip(sum) {
  const libs = sum.libraries || [], on = sourceIds(sum);
  if (libs.length < 2) return "";
  const label = on.size === libs.length ? "全部儲存空間" : on.size === 1 ? libs.find((l) => on.has(l.id))?.name || "" : `${on.size} 個儲存空間`;
  return `<span class="grow"></span><button class="chip ${on.size < libs.length ? "on" : ""}" id="musSrc" aria-haspopup="menu">${icon("hard_drive")}${esc(label)}${icon("arrow_drop_down")}</button>`;
}
function wireSources(view, sum, gen) {
  $("#musSrc", view)?.addEventListener("click", (e) => {
    const libs = sum.libraries, on = sourceIds(sum);
    const save = (ids) => api("PUT", ApiPaths.musicSources, { libs: ids.length === libs.length ? [] : ids })
      .then(() => live(gen) && home(view, null, gen), (err) => toast(err.message, true));
    menu(e.currentTarget, [
      { icon: on.size === libs.length ? "check" : "", label: "全部儲存空間", run: () => save(libs.map((l) => l.id)) },
      { sep: true },
      ...libs.map((l) => ({ icon: on.has(l.id) ? "check" : "", label: l.name, hint: `${n(l.tracks)} 首`, disabled: on.has(l.id) && on.size === 1,
        run: () => { on.has(l.id) ? on.delete(l.id) : on.add(l.id); save([...on]); } })),
    ]);
  });
}

async function albums(view, _, gen) {
  let sort = "recent";
  try { sort = localStorage.getItem("neko.music.albumSort") || "recent"; } catch {}
  const list = await api("GET", ApiPaths.musicAlbums, null, { sort });
  if (!live(gen)) return;
  view.innerHTML = `<div class="head"><span class="ptitle">專輯</span><span class="psub num">${n(list.length)} 張</span><span class="grow"></span>
    <div class="tg" role="group" aria-label="排序"><button class="${sort === "recent" ? "on" : ""}" data-s="recent" title="最近加入">${icon("schedule")}</button><button class="${sort === "name" ? "on" : ""}" data-s="name" title="名稱">${icon("sort_by_alpha")}</button></div></div>`
    + (list.length ? scroll(`<div class="mgrid">${list.map(albumTile).join("")}</div>`) : empty("album", "還沒有專輯"));
  $$("[data-s]", view).forEach((b) => (b.onclick = () => { try { localStorage.setItem("neko.music.albumSort", b.dataset.s); } catch {} albums(view, _, nav.gen); }));
  wireTiles(view);
}

// pageHead draws the big header of an album, artist, playlist or liked songs page.
const pageHead = ({ img, kicker, title, line, actions }) => `<div class="ahead">${img}<div class="ainfo"><small>${kicker}</small><h1>${esc(title)}</h1><p>${line}</p>
  <div class="aact">${actions}</div></div></div>`;
const playBtns = `<button class="btn pri" data-playall>${icon("play_arrow", "f")}播放</button><button class="btn ton" data-shuffle>${icon("shuffle")}隨機播放</button>`;

function wireHead(view, list) {
  $("[data-playall]", view)?.addEventListener("click", () => playList(list, 0, false));
  $("[data-shuffle]", view)?.addEventListener("click", () => playList(list, Math.floor(Math.random() * list.length), true));
}

async function album(view, id, gen) {
  const { album: a, tracks } = await api("GET", ApiPaths.musicAlbum(id));
  if (!live(gen)) return;
  const allFav = () => tracks.every((t) => t.fav);
  view.innerHTML = scroll(pageHead({
    img: art(a.coverId, "big"), kicker: `專輯${a.year ? ` · ${a.year}` : ""}`, title: a.title,
    line: `<a href="#/music/artist/${enc(a.artistId)}">${esc(a.artist)}</a> · ${n(a.tracks)} 首 · ${mins(a.durationMs)}${quality(a) ? ` · ${esc(quality(a))}` : ""}`,
    actions: `${playBtns}<button class="ib fav" id="albFav" title="喜歡整張專輯">${icon("favorite", allFav() ? "f" : "")}</button><button class="ib" id="albMore" aria-haspopup="menu" title="更多">${icon("more_vert")}</button>`,
  }) + trackTable("album", tracks, { num: tracks.some((t) => t.track) ? "track" : "index" }), "page");
  wireHead(view, tracks);
  wireTracks(view, "album");
  const favBtn = $("#albFav", view);
  favBtn.classList.toggle("lit", allFav());
  favBtn.onclick = async () => { await setFav(allFav() ? tracks : tracks.filter((t) => !t.fav), !allFav()); favBtn.innerHTML = icon("favorite", allFav() ? "f" : ""); favBtn.classList.toggle("lit", allFav()); };
  $("#albMore", view).onclick = (e) => menu(e.currentTarget, [
    { icon: "playlist_play", label: "接下來播放", run: () => enqueue(tracks, true) },
    { icon: "queue_music", label: "加入播放佇列", run: () => enqueue(tracks, false) },
    { icon: "playlist_add", label: "加到播放清單…", run: () => addToPlaylist(tracks) },
    { icon: "mic", label: "前往演出者", run: () => (location.hash = "#/music/artist/" + enc(a.artistId)) },
  ]);
}

async function artists(view, _, gen) {
  const list = await api("GET", ApiPaths.musicArtists);
  if (!live(gen)) return;
  view.innerHTML = `<div class="head"><span class="ptitle">演出者</span><span class="psub num">${n(list.length)} 位</span></div>`
    + (list.length ? scroll(`<div class="mgrid art">${list.map((a) => `<a class="mar" href="#/music/artist/${enc(a.id)}">${art(a.coverId, "cv")}<b>${esc(a.name)}</b><small>${n(a.albums)} 張專輯 · ${n(a.tracks)} 首</small></a>`).join("")}</div>`) : empty("mic", "還沒有演出者"));
}

async function artist(view, id, gen) {
  const [{ artist: a, albums: albs }, tracks] = await Promise.all([api("GET", ApiPaths.musicArtist(id)), api("GET", ApiPaths.musicTracks, null, { artist: id })]);
  if (!live(gen)) return;
  // Play an artist album by album, newest first, like the page shows them.
  const order = new Map(albs.map((x, i) => [x.id, i]));
  tracks.sort((x, y) => order.get(x.albumId) - order.get(y.albumId) || x.disc - y.disc || x.track - y.track);
  view.innerHTML = scroll(pageHead({
    img: art(a.coverId, "big round"), kicker: "演出者", title: a.name, line: `${n(a.albums)} 張專輯 · ${n(a.tracks)} 首 · ${mins(tracks.reduce((s, t) => s + t.durationMs, 0))}`,
    actions: playBtns,
  }) + `<div class="sec">專輯</div><div class="mgrid">${albs.map(albumTile).join("")}</div>`, "page");
  wireHead(view, tracks);
  wireTiles(view);
}

async function songs(view, _, gen, q) {
  const list = await api("GET", ApiPaths.musicTracks, null, q ? { q } : {});
  if (!live(gen)) return;
  let sort = { by: "", dir: 1 };
  try { sort = JSON.parse(localStorage.getItem("neko.music.songSort")) || sort; } catch {}
  const key = { title: (t) => t.title, artist: (t) => t.artist + "\u0000" + t.album, album: (t) => t.album + "\u0000" + String(t.track).padStart(4, "0"), dur: (t) => t.durationMs };
  const draw = () => {
    const rows = sort.by ? list.slice().sort((x, y) => {
      const a = key[sort.by](x), b = key[sort.by](y);
      return (typeof a === "number" ? a - b : String(a).localeCompare(String(b), "zh-Hant")) * sort.dir;
    }) : list;
    $(".body", view).innerHTML = rows.length ? scroll(trackTable("songs", rows, { album: true, cover: true, sort })) : empty("search_off", q ? "找不到相符的歌曲" : "還沒有歌曲");
    wireTracks(view, "songs", { onSort: (k) => { sort = { by: k, dir: sort.by === k ? -sort.dir : 1 }; try { localStorage.setItem("neko.music.songSort", JSON.stringify(sort)); } catch {} draw(); } });
  };
  view.innerHTML = `<div class="head"><span class="ptitle">${q ? `搜尋「${esc(q)}」` : "歌曲"}</span><span class="psub num">${n(list.length)} 首</span><span class="grow"></span>
    ${list.length ? `<button class="btn ton sm" data-shuffle>${icon("shuffle")}隨機播放</button>` : ""}</div><div class="body"></div>`;
  $("[data-shuffle]", view)?.addEventListener("click", () => playList(list, Math.floor(Math.random() * list.length), true));
  draw();
}

const search = (view, q, gen) => songs(view, null, gen, q);

// Lossless songs only, narrowed by a format filter (only formats the library has are offered).
async function lossless(view, _, gen) {
  const base = (await api("GET", ApiPaths.musicTracks)).filter((t) => isLossless(t.codec)).sort((x, y) => x.title.localeCompare(y.title, "zh-Hant"));
  if (!live(gen)) return;
  const offered = FORMATS.filter(([k, , ok]) => k === "all" || base.some(ok));
  let f = "all";
  try { f = localStorage.getItem("neko.music.format") || "all"; } catch {}
  if (!offered.some(([k]) => k === f)) f = "all";
  const draw = () => {
    const ok = FORMATS.find(([k]) => k === f)[2], list = base.filter(ok);
    $(".psub", view).textContent = `${n(list.length)} 首`;
    $$("[data-fmt]", view).forEach((b) => { b.classList.toggle("on", b.dataset.fmt === f); b.ariaPressed = b.dataset.fmt === f; });
    $(".body", view).innerHTML = list.length ? scroll(trackTable("lossless", list, { album: true, cover: true, fmt: true })) : "";
    wireTracks(view, "lossless");
    $("[data-shuffle]", view).onclick = () => playList(list, Math.floor(Math.random() * list.length), true);
    $("[data-playall]", view).onclick = () => playList(list, 0, false);
  };
  view.innerHTML = `<div class="head"><span class="ptitle">高解析度與無損</span><span class="psub num"></span><span class="grow"></span>
    ${base.length ? `<button class="btn pri sm" data-playall>${icon("play_arrow", "f")}播放</button><button class="btn ton sm" data-shuffle>${icon("shuffle")}隨機播放</button>` : ""}</div>`
    + (base.length ? `${offered.length > 1 ? `<div class="chips mfmt" role="group" aria-label="格式">${offered.map(([k, label]) => `<button class="chip" data-fmt="${k}">${label}</button>`).join("")}</div>` : ""}<div class="body"></div>`
      : empty("graphic_eq", "沒有無損音檔", "將 FLAC、ALAC、WAV、AIFF 或 DSD 音樂檔案放進 NAS，就會出現在這裡。"));
  if (!base.length) return;
  $$("[data-fmt]", view).forEach((b) => (b.onclick = () => { f = b.dataset.fmt; try { localStorage.setItem("neko.music.format", f); } catch {} draw(); }));
  draw();
}

async function playlists(view, _, gen) {
  const [list, favs] = await Promise.all([api("GET", ApiPaths.playlists), api("GET", ApiPaths.musicTracks, null, { fav: 1 })]);
  if (!live(gen)) return;
  view.innerHTML = `<div class="head"><span class="ptitle">播放清單</span><span class="psub num">${n(list.length)} 個</span><span class="grow"></span>
    <button class="btn pri sm" id="newPl">${icon("add")}新播放清單</button></div>` + scroll(`<div class="mgrid">
      <div class="mal"><div class="cvw"><a href="#/music/liked" tabindex="-1"><span class="cv liked">${icon("favorite", "f")}</span></a>
        ${favs.length ? `<button class="play" data-play-liked title="播放喜歡的歌曲">${icon("play_arrow", "f")}</button>` : ""}</div>
        <a class="t" href="#/music/liked"><b>喜歡的歌曲</b></a><small>${n(favs.length)} 首</small></div>
      ${list.map(playlistTile).join("")}</div>`);
  $("#newPl", view).onclick = newPlaylist;
  wireTiles(view);
}

async function playlist(view, id, gen) {
  const { playlist: p, tracks } = await api("GET", ApiPaths.playlist(id));
  if (!live(gen)) return;
  view.innerHTML = scroll(pageHead({
    img: p.coverId ? art(p.coverId, "big") : `<span class="big noart">${icon("queue_music")}</span>`, kicker: "播放清單", title: p.name,
    line: `${n(tracks.length)} 首${tracks.length ? ` · ${mins(p.durationMs)}` : ""}`,
    actions: `${tracks.length ? playBtns : ""}<button class="ib" id="plRename" title="重新命名">${icon("edit")}</button><button class="ib" id="plDel" title="刪除播放清單">${icon("delete")}</button>`,
  }) + (tracks.length ? trackTable("pl", tracks, { album: true, cover: true, playlist: true }) : empty("playlist_add", "這個播放清單還是空的", "在歌曲或專輯的「⋮」選單選「加到播放清單」。")), "page");
  wireHead(view, tracks);
  const redraw = () => playlist(view, id, nav.gen);
  const move = (from, to) => {
    if (from === to) return;
    const order = tracks.map((t) => t.itemId);
    order.splice(to, 0, ...order.splice(from, 1));
    busy(null, async () => { await api("PUT", ApiPaths.playlistReorder(p.id), { itemIds: order }); }).then(redraw);
  };
  wireTracks(view, "pl", {
    onMove: move,
    extra: (t, i) => [
      ...(i > 0 ? [{ icon: "arrow_upward", label: "上移", run: () => move(i, i - 1) }] : []),
      ...(i < tracks.length - 1 ? [{ icon: "arrow_downward", label: "下移", run: () => move(i, i + 1) }] : []),
      { icon: "remove_circle", label: "從播放清單移除", danger: true, run: () => busy(null, async () => { await api("DELETE", ApiPaths.playlistRemoveItem(p.id, t.itemId)); toast("已從播放清單移除"); redraw(); }) },
    ],
  });
  $("#plRename", view).onclick = async () => {
    const r = await dialog({ title: "重新命名", fields: [{ label: "播放清單名稱", name: "name", value: p.name }], ok: "儲存" });
    if (r) busy(null, async () => { await api("PUT", ApiPaths.playlistRename(p.id), { name: r.name }); redraw(); });
  };
  $("#plDel", view).onclick = async () => {
    if (await dialog({ title: `刪除「${p.name}」？`, text: "歌曲本身會保留在 NAS 上。", ok: "刪除", danger: true }))
      busy(null, async () => { await api("DELETE", ApiPaths.playlistDelete(p.id)); toast("已刪除播放清單"); location.hash = "#/music/playlists"; });
  };
}

async function liked(view, _, gen) {
  const tracks = await api("GET", ApiPaths.musicTracks, null, { fav: 1 });
  if (!live(gen)) return;
  view.innerHTML = scroll(pageHead({
    img: `<span class="big liked">${icon("favorite", "f")}</span>`, kicker: "播放清單", title: "喜歡的歌曲",
    line: `${n(tracks.length)} 首${tracks.length ? ` · ${mins(tracks.reduce((s, t) => s + t.durationMs, 0))}` : ""}`, actions: tracks.length ? playBtns : "",
  }) + (tracks.length ? trackTable("liked", tracks, { album: true, cover: true }) : empty("favorite", "還沒有喜歡的歌曲", "點歌曲旁的愛心，就會出現在這裡。")), "page");
  wireHead(view, tracks);
  wireTracks(view, "liked");
}
