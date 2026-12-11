//! What is playing: the queue, favourites and lyrics, played by GStreamer's playbin3 straight from the
//! NAS (souphttpsrc sends the session's bearer token). One per app, as the Mac's Music.shared.

use super::model::{LyricMode, LyricSetting, Lyrics, LyricsReply, Track};
use crate::api::{self, Session};
use crate::ui::{self, Listeners};
use gst::prelude::*;
use gtk::glib;
use std::cell::{Cell, RefCell};
use std::collections::HashSet;
use std::rc::Rc;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub enum Repeat {
    #[default]
    Off,
    All,
    One,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Quality {
    BitPerfect,
    Lossless,
    Bluetooth,
    Lossy,
}

impl Quality {
    pub fn title(self) -> &'static str {
        match self {
            Quality::BitPerfect => "無損直通",
            Quality::Lossless => "無損",
            Quality::Bluetooth => "藍牙壓縮傳輸",
            Quality::Lossy => "標準音質",
        }
    }
}

#[derive(Default)]
pub struct State {
    pub favs: HashSet<String>,
    pub queue: Vec<Track>,
    /// The queue as it was given, to go back to when shuffle is turned off.
    given: Vec<Track>,
    pub index: usize,
    /// How many songs right after the current one were added with 插播下一首.
    pub hand_queued: usize,
    /// The album, playlist, artist or station the queue came from, for 來自「…」.
    pub source: Option<String>,
    pub playing: bool,
    pub elapsed: f64,
    pub duration: f64,
    counted: Option<String>,
    pub shuffle: bool,
    pub repeat: Repeat,
    pub autoplay: bool,
    pub lyrics: Vec<Lyrics>,
    pub selected_lyrics: usize,
    /// None while loading.
    pub lyrics_loaded: bool,
    /// Every version has been asked for, and whether that answer is in.
    lyrics_full: bool,
    lyrics_full_loaded: bool,
    /// Bumped whenever `lyrics` is replaced or set otherwise, so views know to redraw.
    pub lyrics_rev: u64,
    /// How the user set the chosen lyrics on this song: plain text, offset, alignment.
    pub lyric_setting: LyricSetting,
    /// Waiting for the user to tap the line being sung, to align another take's lyrics.
    pub aligning: bool,
    pub gapless: bool,
    /// 對齊外接 DAC 取樣率: ask the sound server for each song's own sample rate.
    pub match_rate: bool,
    pub rate: f64,
    pub ab: (Option<f64>, Option<f64>),
    pub sleep_end: Option<Instant>,
    pub sleep_after: bool,
    pub volume: f64,
    /// The chosen output device's name; None is the system default.
    pub output: Option<String>,
    pub output_bluetooth: bool,
    /// Where the sound server last said the sound goes; None until asked, or when it can't say.
    pub route: Option<Route>,
    /// Every song in the library, for 自動播放.
    pub library: Vec<Track>,
}

impl State {
    fn reset_lyrics(&mut self) {
        self.lyrics = vec![];
        self.selected_lyrics = 0;
        self.lyrics_loaded = false;
        self.lyrics_full = false;
        self.lyrics_full_loaded = false;
        self.lyrics_rev += 1;
        self.lyric_setting = LyricSetting::default();
        self.aligning = false;
    }

    pub fn current(&self) -> Option<&Track> {
        self.queue.get(self.index)
    }

    pub fn up_next(&self) -> &[Track] {
        if self.queue.is_empty() {
            &[]
        } else {
            &self.queue[self.index + 1..]
        }
    }

    pub fn lyrics(&self) -> Option<&Lyrics> {
        self.lyrics.get(self.selected_lyrics)
    }

    /// The playing song's length in seconds, as the NAS knows it.
    pub fn length(&self) -> f64 {
        self.current()
            .map_or(0.0, |t| t.duration_ms as f64 / 1000.0)
    }

    pub fn lyric_mode(&self) -> Option<LyricMode> {
        Some(self.lyrics()?.mode(self.length(), &self.lyric_setting))
    }

    /// The chosen lyrics' time at playback time `at`, when they follow playback.
    pub fn lyric_time(&self, at: f64) -> Option<f64> {
        self.lyrics()?
            .lyric_time(at, self.length(), &self.lyric_setting)
    }

    pub fn has_sleep(&self) -> bool {
        self.sleep_after || self.sleep_end.is_some()
    }

    /// Moving on uses up the songs added by hand; going back leaves none ahead of the rest.
    fn set_index(&mut self, i: usize) {
        if i > self.index {
            self.hand_queued = self.hand_queued.saturating_sub(i - self.index);
        } else if i < self.index {
            self.hand_queued = 0;
        }
        self.index = i;
    }

    /// How the song reaches the output, and what changes its samples on the way. 無損直通 only
    /// when the sound server confirms the device runs at the song's rate and depth with nothing
    /// scaling the sound.
    pub fn quality(&self, t: &Track) -> (Quality, Option<String>) {
        if !super::model::is_lossless(&t.codec) {
            return (Quality::Lossy, None);
        }
        if self.output_bluetooth || self.route.as_ref().is_some_and(|r| r.bluetooth) {
            return (Quality::Bluetooth, None);
        }
        let change = if self.rate != 1.0 {
            Some(format!("播放速度 {}x", self.rate))
        } else if self.volume < 1.0 {
            // playbin's volume is applied to the samples (soft-volume).
            Some(format!("音量 {:.0}%", self.volume * 100.0))
        } else {
            match &self.route {
                Some(r) if r.scaled => Some("系統音量".into()),
                Some(r) if t.sample_rate > 0 && r.rate > 0 && r.rate != t.sample_rate => {
                    Some(format!(
                        "重新取樣 {} → {} kHz",
                        super::model::khz(t.sample_rate),
                        super::model::khz(r.rate)
                    ))
                }
                Some(r) if t.sample_rate > 0 && r.rate > 0 && r.bits() < t.bit_depth => {
                    Some(format!("降為 {}-bit", r.bits()))
                }
                Some(r) if t.sample_rate > 0 && r.rate > 0 => return (Quality::BitPerfect, None),
                // Without the device's format it can't be confirmed.
                _ => None,
            }
        };
        (Quality::Lossless, change)
    }
}

/// Shows a toast with the text.
pub type Notify = Box<dyn Fn(&str)>;

pub struct Player {
    pub st: RefCell<State>,
    /// The queue, the song, play/pause, favourites or a setting changed.
    pub changed: Listeners,
    /// The position moved (every 150 ms while playing).
    pub tick: Listeners,
    /// A toast to show; the music view shows these.
    pub notify: RefCell<Option<Notify>>,
    session: RefCell<Option<Session>>,
    playbin: gst::Element,
    token: Arc<Mutex<String>>,
    gapless_next: Arc<Mutex<Option<GaplessNext>>>,
    /// What `request_rate` asks for now, for sinks playbin adds later.
    wanted_rate: Arc<AtomicU32>,
    /// Bumped on every load, so a late stream URL for an earlier song is dropped.
    generation: Cell<u64>,
    _bus: RefCell<Option<gst::bus::BusWatchGuard>>,
}

thread_local! {
    static PLAYER: Rc<Player> = Player::new();
}

pub fn player() -> Rc<Player> {
    PLAYER.with(|p| p.clone())
}

/// The song playbin moves on to by itself when the current one ends (gapless).
struct GaplessNext {
    id: String,
    uri: String,
    /// The sample rate to ask the sound server for, or 0 (see `request_rate`).
    rate: u32,
    /// about-to-finish has handed the URL to playbin.
    handed: bool,
}

/// Asks the sound server to run at `rate` (PipeWire's `node.rate`, honoured when the rate is in
/// its allowed-rates), or with 0 holds the rate it already runs at: pipewire-pulse would otherwise
/// follow each stream's rate. A sink reads this when it next opens a stream.
fn request_rate(sink: &gst::Element, rate: u32) {
    if sink.has_property("stream-properties") {
        let props = gst::Structure::builder("props");
        let props = if rate > 0 {
            props.field("node.rate", format!("1/{rate}"))
        } else {
            // A string: pulsesink drops non-string properties.
            props.field("node.lock-rate", "true")
        };
        sink.set_property("stream-properties", props.build());
    }
}

/// Where the sound goes, as the sound server (PipeWire) reports it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Route {
    pub device: String,
    /// The format the device runs at: "S32LE", 192000, 4.
    pub format: String,
    pub rate: i64,
    pub channels: i64,
    /// The device's software volume, or this app's volume in the system mixer, scales the samples.
    pub scaled: bool,
    pub bluetooth: bool,
}

impl Route {
    /// "S24_32LE" carries 24 bits; float carries a 24-bit sample exactly.
    fn bits(&self) -> i64 {
        let n: i64 = self
            .format
            .chars()
            .skip(1)
            .take_while(char::is_ascii_digit)
            .collect::<String>()
            .parse()
            .unwrap_or(0);
        if self.format.starts_with('F') {
            n.min(24)
        } else {
            n
        }
    }

    /// "MiniFuse 1 Pro · 32-bit / 192 kHz · 4 聲道"
    pub fn spec(&self) -> String {
        let mut parts = vec![self.device.clone()];
        let float = if self.format.starts_with('F') {
            " 浮點"
        } else {
            ""
        };
        let depth = self
            .format
            .chars()
            .skip(1)
            .take_while(char::is_ascii_digit)
            .collect::<String>();
        let rate = super::model::khz(self.rate);
        match (depth.is_empty(), self.rate > 0) {
            (false, true) => parts.push(format!("{depth}-bit{float} / {rate} kHz")),
            (true, true) => parts.push(format!("{rate} kHz")),
            (false, false) => parts.push(format!("{depth}-bit{float}")),
            (true, false) => {}
        }
        match self.channels {
            1 => parts.push("單聲道".into()),
            2 => parts.push("立體聲".into()),
            n if n > 2 => parts.push(format!("{n} 聲道")),
            _ => {}
        }
        parts.join(" · ")
    }
}

/// The route in a `pw-dump`: the device this process's stream is linked to, or without a stream
/// (nothing loaded), the chosen device by name or else the default one.
fn route_from_dump(dump: &serde_json::Value, pid: u32, chosen: Option<&str>) -> Option<Route> {
    let objects = dump.as_array()?;
    let props = |o: &serde_json::Value| o.pointer("/info/props").cloned().unwrap_or_default();
    let prop = |o: &serde_json::Value, k: &str| props(o).get(k).cloned().unwrap_or_default();
    let id = |o: &serde_json::Value| o.get("id").and_then(|v| v.as_u64());
    let node = |f: &dyn Fn(&serde_json::Value) -> bool| {
        objects.iter().find(|o| {
            o.get("type").and_then(|t| t.as_str()) == Some("PipeWire:Interface:Node") && f(o)
        })
    };
    let stream = node(&|o| {
        prop(o, "media.class") == "Stream/Output/Audio"
            && (prop(o, "application.process.id") == pid
                || prop(o, "application.process.id") == pid.to_string().as_str())
    });
    let linked = stream.and_then(id).and_then(|sid| {
        objects.iter().find_map(|o| {
            let info = o.get("info")?;
            (o.get("type")?.as_str()? == "PipeWire:Interface:Link"
                && info.get("output-node-id")?.as_u64()? == sid)
                .then(|| info.get("input-node-id")?.as_u64())?
        })
    });
    let default = || {
        objects.iter().find_map(|o| {
            // Metadata keeps its props at the top, not under info.
            (o.pointer("/props/metadata.name")?.as_str()? == "default").then_some(())?;
            o.get("metadata")?.as_array()?.iter().find_map(|m| {
                (m.get("key")?.as_str()? == "default.audio.sink")
                    .then(|| m.pointer("/value/name")?.as_str().map(str::to_string))?
            })
        })
    };
    let device = match (linked, chosen) {
        (Some(did), _) => node(&|o| id(o) == Some(did)),
        (None, Some(name)) => node(&|o| prop(o, "node.description") == name),
        (None, None) => {
            let name = default()?;
            node(&|o| prop(o, "node.name") == name.as_str())
        }
    }?;
    let format = device.pointer("/info/params/Format/0");
    let get = |k: &str| format.and_then(|f| f.get(k)).cloned().unwrap_or_default();
    let unity = |v: Option<&serde_json::Value>| {
        v.and_then(|v| v.as_array()).is_none_or(|a| {
            a.iter()
                .all(|x| x.as_f64().is_none_or(|x| (x - 1.0).abs() < 1e-6))
        })
    };
    let dev_props = device.pointer("/info/params/Props/0");
    let stream_props = stream.and_then(|s| s.pointer("/info/params/Props/0"));
    let scaled = !unity(dev_props.and_then(|p| p.get("softVolumes")))
        || dev_props
            .and_then(|p| p.get("softMute"))
            .and_then(|m| m.as_bool())
            == Some(true)
        || !unity(stream_props.and_then(|p| p.get("channelVolumes")))
        || stream_props
            .and_then(|p| p.get("volume"))
            .and_then(|v| v.as_f64())
            .is_some_and(|v| (v - 1.0).abs() >= 1e-6);
    Some(Route {
        device: prop(device, "node.description")
            .as_str()
            .or(prop(device, "node.name").as_str())
            .unwrap_or_default()
            .to_string(),
        format: get("format").as_str().unwrap_or_default().to_string(),
        rate: get("rate").as_i64().unwrap_or(0),
        channels: get("channels").as_i64().unwrap_or(0),
        scaled,
        bluetooth: prop(device, "device.api") == "bluez5"
            || prop(device, "node.name")
                .as_str()
                .is_some_and(|n| n.starts_with("bluez_")),
    })
}

fn request_rate_everywhere(playbin: &gst::Element, rate: u32) {
    if let Some(bin) = playbin.downcast_ref::<gst::Bin>() {
        for e in bin.iterate_recurse().into_iter().flatten() {
            request_rate(&e, rate);
        }
    }
}

impl Player {
    fn new() -> Rc<Player> {
        let playbin = gst::ElementFactory::make("playbin3")
            .build()
            .or_else(|_| gst::ElementFactory::make("playbin").build())
            .expect("GStreamer playbin");
        // Keeps the pitch when the speed changes.
        if let Ok(f) = gst::ElementFactory::make("scaletempo").build() {
            playbin.set_property("audio-filter", &f);
        }
        // Audio only: no video window for files with cover art streams.
        playbin.set_property_from_str("flags", "audio+soft-volume");
        let token: Arc<Mutex<String>> = Arc::default();
        let t2 = token.clone();
        playbin.connect("source-setup", false, move |args| {
            let src = args[1].get::<gst::Element>().ok()?;
            if src.has_property("extra-headers") {
                let headers = gst::Structure::builder("headers")
                    .field("Authorization", format!("Bearer {}", t2.lock().unwrap()))
                    .build();
                src.set_property("extra-headers", &headers);
            }
            None
        });
        let gapless_next: Arc<Mutex<Option<GaplessNext>>> = Arc::default();
        let wanted_rate: Arc<AtomicU32> = Arc::default();
        let (g2, w2) = (gapless_next.clone(), wanted_rate.clone());
        // Runs on a streaming thread: hands playbin the next song's URL before this one runs out.
        playbin.connect("about-to-finish", false, move |args| {
            let pb = args[0].get::<gst::Element>().ok()?;
            if let Some(next) = g2.lock().unwrap().as_mut() {
                pb.set_property("uri", &next.uri);
                next.handed = true;
                w2.store(next.rate, Ordering::Relaxed);
                request_rate_everywhere(&pb, next.rate);
            }
            None
        });
        let w2 = wanted_rate.clone();
        playbin.connect("deep-element-added", false, move |args| {
            let e = args[2].get::<gst::Element>().ok()?;
            request_rate(&e, w2.load(Ordering::Relaxed));
            None
        });
        let st = State {
            favs: HashSet::new(),
            queue: vec![],
            given: vec![],
            index: 0,
            hand_queued: 0,
            source: None,
            playing: false,
            elapsed: 0.0,
            duration: 0.0,
            counted: None,
            shuffle: false,
            repeat: Repeat::Off,
            autoplay: true,
            lyrics: vec![],
            selected_lyrics: 0,
            lyrics_loaded: false,
            lyrics_full: false,
            lyrics_full_loaded: false,
            lyrics_rev: 0,
            lyric_setting: LyricSetting::default(),
            aligning: false,
            gapless: true,
            match_rate: false,
            rate: 1.0,
            ab: (None, None),
            sleep_end: None,
            sleep_after: false,
            volume: 1.0,
            output: None,
            output_bluetooth: false,
            route: None,
            library: vec![],
        };
        let p = Rc::new(Player {
            st: RefCell::new(st),
            changed: Listeners::default(),
            tick: Listeners::default(),
            notify: RefCell::new(None),
            session: RefCell::new(None),
            playbin,
            token,
            gapless_next,
            wanted_rate,
            generation: Cell::new(0),
            _bus: RefCell::new(None),
        });
        let weak = Rc::downgrade(&p);
        let guard = p
            .playbin
            .bus()
            .expect("bus")
            .add_watch_local(move |_, msg| {
                if let Some(p) = weak.upgrade() {
                    p.on_message(msg);
                }
                glib::ControlFlow::Continue
            })
            .expect("bus watch");
        *p._bus.borrow_mut() = Some(guard);
        let weak = Rc::downgrade(&p);
        glib::timeout_add_local(Duration::from_millis(150), move || {
            let Some(p) = weak.upgrade() else {
                return glib::ControlFlow::Break;
            };
            p.on_tick();
            glib::ControlFlow::Continue
        });
        p
    }

    pub fn set_session(&self, s: &Session) {
        *self.token.lock().unwrap() = s.token.clone();
        *self.session.borrow_mut() = Some(s.clone());
    }

    pub(super) fn session(&self) -> Option<Session> {
        self.session.borrow().clone()
    }

    fn toast(&self, text: &str) {
        match self.notify.borrow().as_ref() {
            Some(f) => f(text),
            None => eprintln!("{text}"),
        }
    }

    // ---- GStreamer ----

    fn on_message(self: &Rc<Self>, msg: &gst::Message) {
        use gst::MessageView;
        match msg.view() {
            MessageView::Eos(_) => {
                if self.st.borrow().sleep_after {
                    return self.finish_sleep();
                }
                self.advance(true);
            }
            MessageView::Error(e) => {
                eprintln!("playback: {} ({:?})", e.error(), e.debug());
                self.playbin.set_state(gst::State::Null).ok();
                self.st.borrow_mut().playing = false;
                self.changed.emit();
                self.toast("無法播放這首歌曲。");
            }
            MessageView::StateChanged(s) if s.src() == Some(self.playbin.upcast_ref()) => {
                let on = s.current() == gst::State::Playing;
                if self.st.borrow().playing != on {
                    self.st.borrow_mut().playing = on;
                    self.changed.emit();
                }
            }
            MessageView::StreamStart(_) => {
                // GStreamer moved on to the preloaded song by itself. The first song's own
                // StreamStart arrives after the next one is lined up, so only a handed-over URL counts.
                let next = {
                    let mut g = self.gapless_next.lock().unwrap();
                    if g.as_ref().is_some_and(|n| n.handed) {
                        g.take()
                    } else {
                        None
                    }
                };
                if let Some(next) = next {
                    self.gapless_advanced(&next.id);
                }
            }
            MessageView::DurationChanged(_) => {
                if let Some(d) = self.playbin.query_duration::<gst::ClockTime>() {
                    self.st.borrow_mut().duration = d.seconds_f64();
                }
            }
            _ => {}
        }
    }

    fn on_tick(self: &Rc<Self>) {
        let (playing, sleep_end) = {
            let st = self.st.borrow();
            (st.playing, st.sleep_end)
        };
        if let Some(end) = sleep_end {
            if Instant::now() >= end {
                self.finish_sleep();
            } else {
                self.tick.emit();
            }
        }
        if !playing {
            return;
        }
        let Some(pos) = self.playbin.query_position::<gst::ClockTime>() else {
            return;
        };
        let sec = pos.seconds_f64();
        self.st.borrow_mut().elapsed = sec;
        self.count_play(sec);
        let ab = self.st.borrow().ab;
        if let (Some(a), Some(b)) = ab
            && b > a + 0.4
            && sec >= b
        {
            self.seek(a);
        }
        self.tick.emit();
    }

    /// Where the song is now, read from the pipeline while playing: finer than `elapsed`, which
    /// moves every 150 ms, for animations that follow the singing.
    pub fn position(&self) -> f64 {
        let (playing, elapsed) = {
            let st = self.st.borrow();
            (st.playing, st.elapsed)
        };
        if !playing {
            return elapsed;
        }
        self.playbin
            .query_position::<gst::ClockTime>()
            .map_or(elapsed, |p| p.seconds_f64())
    }

    /// A listen counts after 30 seconds, or halfway through a shorter song.
    fn count_play(&self, sec: f64) {
        let id = {
            let mut st = self.st.borrow_mut();
            let Some(t) = st.current() else { return };
            let id = t.id.clone();
            if st.counted.as_deref() == Some(id.as_str())
                || st.duration <= 0.0
                || sec < 30f64.min(st.duration / 2.0)
            {
                return;
            }
            st.counted = Some(id.clone());
            id
        };
        let Some(s) = self.session() else { return };
        // A lost count only thins 最近播放; not worth interrupting the music for.
        ui::spawn(
            move || s.send("POST", &api::paths::music_play(&id), &[], None),
            |r| {
                if let Err(e) = r {
                    eprintln!("play count: {e}");
                }
            },
        );
    }

    /// Plays the current song from the start.
    fn load(self: &Rc<Self>) {
        let Some(t) = self.st.borrow().current().cloned() else {
            return;
        };
        let Some(s) = self.session() else { return };
        {
            let mut st = self.st.borrow_mut();
            st.ab = (None, None);
            st.elapsed = 0.0;
            st.counted = None;
            st.duration = t.duration_ms as f64 / 1000.0;
            st.reset_lyrics();
        }
        *self.gapless_next.lock().unwrap() = None;
        self.generation.set(self.generation.get() + 1);
        let generation = self.generation.get();
        self.changed.emit();
        let p = self.clone();
        let id = t.id.clone();
        let rate = self.rate_for(&t);
        // The URL can mean a LAN probe, so it is worked out off the main thread.
        ui::spawn(
            move || s.url(&api::paths::music_stream(&id)),
            move |uri| {
                if p.generation.get() != generation {
                    return;
                }
                p.playbin.set_state(gst::State::Null).ok();
                p.request_rate(rate);
                p.playbin.set_property("uri", &uri);
                p.playbin.set_property("volume", p.st.borrow().volume);
                p.playbin.set_state(gst::State::Playing).ok();
                if p.st.borrow().rate != 1.0 {
                    p.apply_rate_when_ready();
                }
                p.sync_gapless();
            },
        );
        self.fetch_lyrics(&t.id, true);
    }

    // ---- favourites ----

    pub fn load_favs(self: &Rc<Self>) {
        let Some(s) = self.session() else { return };
        let p = self.clone();
        ui::spawn(
            move || s.get::<Vec<Track>>(api::paths::MUSIC_TRACKS, &[("fav", "1")]),
            move |r| match r {
                Ok(list) => {
                    let favs: HashSet<String> = list.into_iter().map(|t| t.id).collect();
                    if favs != p.st.borrow().favs {
                        p.st.borrow_mut().favs = favs;
                        p.changed.emit();
                    }
                }
                Err(e) => eprintln!("favourites: {e}"),
            },
        );
    }

    pub fn is_fav(&self, id: &str) -> bool {
        self.st.borrow().favs.contains(id)
    }

    pub fn toggle_fav(self: &Rc<Self>, id: &str) {
        let on = !self.is_fav(id);
        self.set_fav(id, on);
    }

    pub fn set_fav(self: &Rc<Self>, id: &str, on: bool) {
        let Some(s) = self.session() else { return };
        {
            let mut st = self.st.borrow_mut();
            if on {
                st.favs.insert(id.to_string())
            } else {
                st.favs.remove(id)
            };
        }
        self.changed.emit();
        let (p, id) = (self.clone(), id.to_string());
        let path = if on {
            api::paths::music_favorite_put(&id)
        } else {
            api::paths::music_favorite_delete(&id)
        };
        ui::spawn(
            move || s.send(if on { "PUT" } else { "DELETE" }, &path, &[], None),
            move |r| {
                if let Err(e) = r {
                    let mut st = p.st.borrow_mut();
                    if on {
                        st.favs.remove(&id)
                    } else {
                        st.favs.insert(id.clone())
                    };
                    drop(st);
                    p.changed.emit();
                    p.toast(&e);
                }
            },
        );
    }

    // ---- queue ----

    /// With `shuffled`, `at` (when given) still plays first: the song the user just picked.
    pub fn play(
        self: &Rc<Self>,
        tracks: &[Track],
        at: Option<usize>,
        shuffled: bool,
        source: Option<&str>,
    ) {
        if tracks.is_empty() {
            return;
        }
        {
            let mut st = self.st.borrow_mut();
            st.given = tracks.to_vec();
            st.source = source.map(str::to_string);
            st.hand_queued = 0;
            if shuffled {
                let mut q = tracks.to_vec();
                shuffle(&mut q);
                if let Some(id) = at.and_then(|i| tracks.get(i)).map(|t| t.id.clone())
                    && let Some(j) = q.iter().position(|t| t.id == id)
                {
                    q.swap(0, j);
                }
                st.queue = q;
                st.index = 0;
                st.shuffle = true;
            } else {
                st.queue = tracks.to_vec();
                st.index = at.unwrap_or(0).min(tracks.len() - 1);
                st.shuffle = false;
            }
        }
        self.load();
    }

    pub fn toggle(&self) {
        if self.st.borrow().current().is_none() {
            return;
        }
        let playing = self.st.borrow().playing;
        self.playbin
            .set_state(if playing {
                gst::State::Paused
            } else {
                gst::State::Playing
            })
            .ok();
    }

    pub fn next(self: &Rc<Self>) {
        self.advance(false);
    }

    /// Back to the start of the song, or to the one before when it has only just begun.
    pub fn previous(self: &Rc<Self>) {
        let (elapsed, index, repeat, len) = {
            let st = self.st.borrow();
            (st.elapsed, st.index, st.repeat, st.queue.len())
        };
        if len == 0 {
            return;
        }
        if elapsed > 3.0 || (index == 0 && repeat != Repeat::All) {
            return self.seek(0.0);
        }
        self.st
            .borrow_mut()
            .set_index(if index == 0 { len - 1 } else { index - 1 });
        self.load();
    }

    pub fn seek(&self, t: f64) {
        let clamped = t.clamp(0.0, self.st.borrow().duration.max(0.0));
        self.st.borrow_mut().elapsed = clamped;
        let rate = self.st.borrow().rate;
        let pos = gst::ClockTime::from_nseconds((clamped * 1e9) as u64);
        let flags = gst::SeekFlags::FLUSH | gst::SeekFlags::ACCURATE;
        let r = if rate == 1.0 {
            self.playbin.seek_simple(flags, pos)
        } else {
            self.playbin.seek(
                rate,
                flags,
                gst::SeekType::Set,
                pos,
                gst::SeekType::None,
                gst::ClockTime::NONE,
            )
        };
        if let Err(e) = r {
            eprintln!("seek: {e}");
        }
        self.tick.emit();
    }

    pub fn nudge(&self, by: f64) {
        let e = self.st.borrow().elapsed;
        self.seek(e + by);
    }

    pub fn set_volume(&self, v: f64) {
        self.st.borrow_mut().volume = v;
        self.playbin.set_property("volume", v);
    }

    pub fn set_rate(&self, rate: f64) {
        self.st.borrow_mut().rate = rate;
        let e = self.st.borrow().elapsed;
        self.seek(e);
        self.changed.emit();
    }

    /// A rate seek only takes once the stream is prerolled.
    fn apply_rate_when_ready(self: &Rc<Self>) {
        let p = self.clone();
        let generation = self.generation.get();
        glib::timeout_add_local(Duration::from_millis(100), move || {
            if p.generation.get() != generation {
                return glib::ControlFlow::Break;
            }
            let (_, cur, _) = p.playbin.state(gst::ClockTime::ZERO);
            if cur < gst::State::Paused {
                return glib::ControlFlow::Continue;
            }
            p.seek(p.st.borrow().elapsed);
            glib::ControlFlow::Break
        });
    }

    pub fn set_shuffle(&self, on: bool) {
        {
            let mut st = self.st.borrow_mut();
            let Some(cur) = st.current().cloned() else {
                return;
            };
            if on == st.shuffle {
                return;
            }
            st.shuffle = on;
            st.hand_queued = 0;
            if on {
                let index = st.index;
                let mut rest: Vec<Track> = st
                    .queue
                    .iter()
                    .enumerate()
                    .filter(|(i, _)| *i != index)
                    .map(|(_, t)| t.clone())
                    .collect();
                shuffle(&mut rest);
                st.queue = std::iter::once(cur).chain(rest).collect();
                st.index = 0;
            } else {
                // Back to the given order, without the songs removed meanwhile.
                let kept: HashSet<String> = st.queue.iter().map(|t| t.id.clone()).collect();
                st.queue = st
                    .given
                    .iter()
                    .filter(|t| kept.contains(&t.id))
                    .cloned()
                    .collect();
                st.index = st.queue.iter().position(|t| t.id == cur.id).unwrap_or(0);
            }
        }
        self.sync_gapless();
        self.changed.emit();
    }

    pub fn cycle_repeat(&self) {
        {
            let mut st = self.st.borrow_mut();
            st.repeat = match st.repeat {
                Repeat::Off => Repeat::All,
                Repeat::All => Repeat::One,
                Repeat::One => Repeat::Off,
            };
        }
        self.sync_gapless();
        self.changed.emit();
    }

    /// Inserts `t` right after the playing song.
    pub fn play_next(self: &Rc<Self>, t: &Track) {
        if self.st.borrow().queue.is_empty() {
            return self.play(std::slice::from_ref(t), None, false, None);
        }
        {
            let mut st = self.st.borrow_mut();
            let at = (st.index + 1).min(st.queue.len());
            st.queue.insert(at, t.clone());
            st.hand_queued += 1;
        }
        self.sync_gapless();
        self.changed.emit();
        self.toast("已設為下一首播放");
    }

    /// `offset` counts from the first song after the current one.
    pub fn remove_up_next(&self, offsets: std::ops::Range<usize>) {
        {
            let mut st = self.st.borrow_mut();
            let hand = st.hand_queued;
            st.hand_queued -= offsets.clone().filter(|o| *o < hand).count();
            let base = st.index + 1;
            st.queue.drain(base + offsets.start..base + offsets.end);
        }
        self.sync_gapless();
        self.changed.emit();
    }

    /// Moves one song of Up Next from `from` to `to` (both counted after the current song).
    pub fn move_up_next(&self, from: usize, to: usize) {
        {
            let mut st = self.st.borrow_mut();
            let base = st.index + 1;
            if base + from >= st.queue.len() || base + to >= st.queue.len() {
                return;
            }
            // Dropped inside the 插播下一首 group, a song joins it; moved out of it, it leaves.
            let hand = st.hand_queued;
            if from < hand && to >= hand {
                st.hand_queued -= 1;
            } else if from >= hand && to < hand {
                st.hand_queued += 1;
            }
            let t = st.queue.remove(base + from);
            st.queue.insert(base + to, t);
        }
        self.sync_gapless();
        self.changed.emit();
    }

    pub fn jump_up_next(self: &Rc<Self>, offset: usize) {
        let i = self.st.borrow().index + offset + 1;
        self.st.borrow_mut().set_index(i);
        self.load();
    }

    pub fn set_autoplay(&self, on: bool) {
        self.st.borrow_mut().autoplay = on;
        self.changed.emit();
    }

    pub fn stop(&self) {
        self.generation.set(self.generation.get() + 1);
        self.playbin.set_state(gst::State::Null).ok();
        *self.gapless_next.lock().unwrap() = None;
        {
            let mut st = self.st.borrow_mut();
            st.queue.clear();
            st.given.clear();
            st.index = 0;
            st.hand_queued = 0;
            st.source = None;
            st.elapsed = 0.0;
            st.duration = 0.0;
            st.playing = false;
            st.lyrics.clear();
            st.ab = (None, None);
            st.sleep_end = None;
            st.sleep_after = false;
            st.favs.clear();
            st.library.clear();
        }
        self.session.borrow_mut().take();
        self.token.lock().unwrap().clear();
        self.changed.emit();
    }

    fn advance(self: &Rc<Self>, auto: bool) {
        let (repeat, index, len, autoplay) = {
            let st = self.st.borrow();
            (st.repeat, st.index, st.queue.len(), st.autoplay)
        };
        if auto && repeat == Repeat::One {
            self.seek(0.0);
            self.playbin.set_state(gst::State::Playing).ok();
            return;
        }
        if index + 1 < len {
            self.st.borrow_mut().set_index(index + 1);
            return self.load();
        }
        if repeat != Repeat::Off && len > 0 {
            self.st.borrow_mut().set_index(0);
            return self.load();
        }
        if autoplay {
            let extra: Vec<Track> = {
                let st = self.st.borrow();
                let played: HashSet<&str> = st.queue.iter().map(|t| t.id.as_str()).collect();
                let mut pool: Vec<Track> = st
                    .library
                    .iter()
                    .filter(|t| !played.contains(t.id.as_str()))
                    .cloned()
                    .collect();
                shuffle(&mut pool);
                pool.truncate(15);
                pool
            };
            if !extra.is_empty() {
                {
                    let mut st = self.st.borrow_mut();
                    st.queue.extend(extra.iter().cloned());
                    st.given.extend(extra);
                    st.set_index(index + 1);
                }
                return self.load();
            }
        }
        self.playbin.set_state(gst::State::Paused).ok();
        self.seek(0.0);
    }

    // ---- gapless ----

    fn next_for_gapless(&self) -> Option<Track> {
        let st = self.st.borrow();
        if !st.gapless || st.sleep_after || st.repeat == Repeat::One {
            return None;
        }
        st.queue
            .get(st.index + 1)
            .or(if st.repeat == Repeat::All {
                st.queue.first()
            } else {
                None
            })
            .cloned()
    }

    /// Tells playbin's about-to-finish which song follows, whenever the queue or settings change.
    fn sync_gapless(&self) {
        {
            let mut g = self.gapless_next.lock().unwrap();
            // Already handed to playbin: it will play next whatever the queue says now.
            if g.as_ref().is_some_and(|n| n.handed) {
                return;
            }
            *g = None;
        }
        let (Some(next), Some(s)) = (self.next_for_gapless(), self.session()) else {
            return;
        };
        let slot = self.gapless_next.clone();
        let id = next.id.clone();
        let rate = self.rate_for(&next);
        let generation = self.generation.get();
        let me = player();
        ui::spawn(
            move || s.url(&api::paths::music_stream(&id)),
            move |uri| {
                if me.generation.get() == generation
                    && me.next_for_gapless().is_some_and(|t| t.id == next.id)
                {
                    *slot.lock().unwrap() = Some(GaplessNext {
                        id: next.id,
                        uri,
                        rate,
                        handed: false,
                    });
                }
            },
        );
    }

    /// The preloaded song started: move the queue along as if it had been picked.
    fn gapless_advanced(self: &Rc<Self>, id: &str) {
        {
            let mut st = self.st.borrow_mut();
            let next = if st.index + 1 < st.queue.len() {
                st.index + 1
            } else {
                0
            };
            if st.queue.get(next).map(|t| t.id.as_str()) != Some(id) {
                return;
            }
            st.set_index(next);
            st.elapsed = 0.0;
            st.counted = None;
            st.ab = (None, None);
            st.duration = st.queue[next].duration_ms as f64 / 1000.0;
            st.reset_lyrics();
        }
        self.generation.set(self.generation.get() + 1);
        self.changed.emit();
        self.sync_gapless();
        self.fetch_lyrics(id, true);
    }

    pub fn set_gapless(&self, on: bool) {
        self.st.borrow_mut().gapless = on;
        self.sync_gapless();
        self.changed.emit();
    }

    // ---- sample rate ----

    /// The song's own rate when 對齊外接 DAC 取樣率 is on; 0 holds the rate the sound server runs at.
    fn rate_for(&self, t: &Track) -> u32 {
        if self.st.borrow().match_rate && t.sample_rate > 0 {
            t.sample_rate as u32
        } else {
            0
        }
    }

    fn request_rate(&self, rate: u32) {
        self.wanted_rate.store(rate, Ordering::Relaxed);
        request_rate_everywhere(&self.playbin, rate);
    }

    /// The output is shared by every app, so like the Mac this is off until turned on.
    /// shortcut: takes effect from the next song (the sink reads it when it opens a stream); reopen the stream here if that matters.
    pub fn set_match_rate(&self, on: bool) {
        self.st.borrow_mut().match_rate = on;
        let rate = self.st.borrow().current().map_or(0, |t| self.rate_for(t));
        self.request_rate(rate);
        // The preloaded song carries its own rate; line it up again.
        let unhanded = self
            .gapless_next
            .lock()
            .unwrap()
            .as_ref()
            .is_some_and(|n| !n.handed);
        if unhanded {
            self.sync_gapless();
        }
        self.changed.emit();
    }

    // ---- A-B loop ----

    pub fn set_loop_a(&self) {
        let mut st = self.st.borrow_mut();
        let now = st.elapsed;
        st.ab.0 = Some(now);
        if st.ab.1.is_some_and(|b| b <= now + 0.4) {
            st.ab.1 = None;
        }
        drop(st);
        self.changed.emit();
    }

    pub fn set_loop_b(&self) {
        let (now, a) = {
            let st = self.st.borrow();
            (st.elapsed, st.ab.0)
        };
        match a {
            Some(a) if now > a + 0.4 => {
                self.st.borrow_mut().ab.1 = Some(now);
                self.seek(a);
            }
            _ => self.st.borrow_mut().ab = (Some(now), None),
        }
        self.changed.emit();
    }

    pub fn clear_loop(&self) {
        self.st.borrow_mut().ab = (None, None);
        self.changed.emit();
    }

    // ---- sleep timer ----

    pub fn set_sleep_minutes(&self, m: u64) {
        {
            let mut st = self.st.borrow_mut();
            st.sleep_after = false;
            st.sleep_end = Some(Instant::now() + Duration::from_secs(m * 60));
        }
        self.sync_gapless();
        self.changed.emit();
        self.toast(&format!("已設定在 {m} 分鐘後停止播放"));
    }

    pub fn set_sleep_after_track(&self) {
        {
            let mut st = self.st.borrow_mut();
            st.sleep_end = None;
            st.sleep_after = true;
        }
        self.sync_gapless();
        self.changed.emit();
        self.toast("已設定在這首歌播完後停止播放");
    }

    pub fn clear_sleep(&self) {
        {
            let mut st = self.st.borrow_mut();
            st.sleep_end = None;
            st.sleep_after = false;
        }
        self.sync_gapless();
        self.changed.emit();
    }

    fn finish_sleep(&self) {
        self.clear_sleep();
        self.playbin.set_state(gst::State::Paused).ok();
        self.toast("已依睡眠定時器停止播放");
    }

    // ---- output ----

    /// The sound outputs GStreamer can see, by name, with whether each is a Bluetooth device.
    pub fn outputs() -> Vec<(gst::Device, String, bool)> {
        let monitor = gst::DeviceMonitor::new();
        monitor.add_filter(Some("Audio/Sink"), None);
        if monitor.start().is_err() {
            return vec![];
        }
        let list = monitor
            .devices()
            .into_iter()
            .map(|d| {
                let props = d.properties().map(|p| p.to_string()).unwrap_or_default();
                let name = d.display_name().to_string();
                (
                    d,
                    name,
                    props.contains("bluez") || props.contains("bluetooth"),
                )
            })
            .collect();
        monitor.stop();
        list
    }

    /// Asks the sound server where the sound goes (`State::route`), off the main thread; `done`
    /// runs once it has answered.
    pub fn describe_output(self: &Rc<Self>, done: impl FnOnce() + 'static) {
        let chosen = self.st.borrow().output.clone();
        let p = self.clone();
        ui::spawn(
            move || {
                let out = std::process::Command::new("pw-dump").output().ok()?;
                let dump = serde_json::from_slice(&out.stdout).ok()?;
                route_from_dump(&dump, std::process::id(), chosen.as_deref())
            },
            move |route| {
                p.st.borrow_mut().route = route;
                done();
            },
        );
    }

    /// Switches the output; None is the system default. playbin takes a new sink only when stopped.
    pub fn set_output(self: &Rc<Self>, device: Option<(&gst::Device, &str, bool)>) {
        let sink = match device {
            Some((d, ..)) => match d.create_element(None) {
                Ok(e) => Some(e),
                Err(e) => return self.toast(&format!("無法切換輸出裝置：{e}")),
            },
            None => None,
        };
        let (was_playing, at) = {
            let st = self.st.borrow();
            (st.playing, st.elapsed)
        };
        let (_, cur, _) = self.playbin.state(gst::ClockTime::ZERO);
        self.playbin.set_state(gst::State::Null).ok();
        self.playbin.set_property("audio-sink", sink.as_ref());
        {
            let mut st = self.st.borrow_mut();
            st.output = device.map(|(_, n, _)| n.to_string());
            st.output_bluetooth = device.is_some_and(|(_, _, bt)| bt);
            st.route = None;
        }
        if cur >= gst::State::Paused {
            self.playbin
                .set_state(if was_playing {
                    gst::State::Playing
                } else {
                    gst::State::Paused
                })
                .ok();
            let p = self.clone();
            glib::timeout_add_local_once(Duration::from_millis(300), move || p.seek(at));
        }
        self.changed.emit();
    }

    // ---- lyrics ----

    /// `quick` asks only what the NAS already has; the full list (asking the providers) comes when
    /// the lyrics are shown.
    fn fetch_lyrics(self: &Rc<Self>, id: &str, quick: bool) {
        if quick && let Some((saved, set)) = lyrics_cache::read(id) {
            let mut st = self.st.borrow_mut();
            st.lyrics = vec![saved];
            st.lyric_setting = set;
            st.selected_lyrics = 0;
            st.lyrics_loaded = true;
            st.lyrics_rev += 1;
            drop(st);
            self.changed.emit();
            return;
        }
        let Some(s) = self.session() else { return };
        let (p, id) = (self.clone(), id.to_string());
        let path = api::paths::music_lyrics(&id);
        ui::spawn(
            move || {
                let mut q = vec![("kana", "1"), ("sources", "1"), ("takes", "1")];
                if quick {
                    q.push(("quick", "1"));
                }
                s.get::<LyricsReply>(&path, &q)
            },
            move |r| {
                if p.st.borrow().current().map(|t| t.id.as_str()) != Some(id.as_str()) {
                    return;
                }
                let mut st = p.st.borrow_mut();
                match r {
                    // The quick answer can land after the full one; it has nothing to add then.
                    Ok(reply) if reply.quick && st.lyrics_full_loaded => return,
                    Ok(reply) => {
                        let was_quick = reply.quick;
                        let mut versions = reply.versions();
                        if !was_quick {
                            // The version the user picked for this song stays, as it was set;
                            // otherwise word-by-word timing of this recording wins over line timing.
                            let saved = lyrics_cache::read(&id).filter(|(_, set)| set.chosen);
                            if let Some((saved, _)) = &saved
                                && !versions.iter().any(|v| v.same_take(saved))
                            {
                                versions.insert(0, saved.clone());
                            }
                            let length = st.length();
                            st.selected_lyrics = saved
                                .as_ref()
                                .and_then(|(s, _)| versions.iter().position(|v| v.same_take(s)))
                                .or_else(|| versions.iter().position(|v| v.words && v.fits(length)))
                                .unwrap_or(0);
                            st.lyric_setting = saved.map(|(_, set)| set).unwrap_or_default();
                            st.lyrics = versions;
                            st.lyrics_full_loaded = true;
                            st.lyrics_rev += 1;
                            if let Some(l) = st.lyrics() {
                                lyrics_cache::write(&id, l, &st.lyric_setting);
                            }
                        } else if versions.first().is_some_and(|v| !v.lines.is_empty()) {
                            st.selected_lyrics = 0;
                            st.lyrics = versions;
                            st.lyrics_rev += 1;
                        }
                        st.lyrics_loaded = !st.lyrics.is_empty() || !was_quick;
                    }
                    Err(e) => {
                        eprintln!("lyrics: {e}");
                        st.lyrics_loaded = true;
                    }
                }
                drop(st);
                p.changed.emit();
            },
        );
    }

    /// Every version of the playing song's lyrics, once something shows them.
    pub fn load_lyric_versions(self: &Rc<Self>) {
        let id = {
            let st = self.st.borrow();
            if st.lyrics_full {
                return;
            }
            let Some(t) = st.current() else { return };
            t.id.clone()
        };
        self.st.borrow_mut().lyrics_full = true;
        self.fetch_lyrics(&id, false);
    }

    /// Changes how the lyrics are set on this song, keeps it for next time and redraws them.
    pub fn set_lyrics(&self, f: impl FnOnce(&mut State)) {
        {
            let mut st = self.st.borrow_mut();
            f(&mut st);
            st.lyric_setting.chosen = true;
            st.lyrics_rev += 1;
            if let (Some(t), Some(l)) = (st.current(), st.lyrics()) {
                lyrics_cache::write(&t.id, l, &st.lyric_setting);
            }
        }
        self.changed.emit();
    }

    /// Another version of the lyrics; how the last one was set (its alignment) doesn't carry over.
    pub fn select_lyrics(&self, i: usize) {
        self.set_lyrics(|st| {
            if st.selected_lyrics != i {
                st.lyric_setting = LyricSetting::default();
            }
            st.selected_lyrics = i;
            st.lyric_setting.plain = false;
            st.aligning = false;
        });
    }

    /// A press on a lyric line at lyric time `t`: while aligning (or not yet aligned) it is the
    /// line heard now; otherwise the song plays from it.
    pub fn press_lyric(&self, t: f64) {
        let (mode, aligning, at) = {
            let st = self.st.borrow();
            (st.lyric_mode(), st.aligning, self.position())
        };
        let tap = |p: &Self| {
            p.set_lyrics(|st| {
                st.lyric_setting.tap(t, at);
                st.aligning = false;
            })
        };
        match mode {
            Some(LyricMode::Unaligned) => tap(self),
            Some(LyricMode::Aligned) if aligning => tap(self),
            Some(LyricMode::Synced | LyricMode::Aligned) => {
                let to = {
                    let st = self.st.borrow();
                    st.lyrics()
                        .map(|l| l.playback_time(t, st.length(), &st.lyric_setting))
                };
                if let Some(to) = to {
                    self.seek(to);
                }
            }
            _ => {}
        }
    }
}

/// The lyrics version kept for each song, as the Mac's LyricsCache: it shows at once next time
/// and stays chosen when every version comes in.
mod lyrics_cache {
    use super::{LyricSetting, Lyrics};
    use gtk::glib;
    use std::path::PathBuf;

    fn file(id: &str) -> Option<PathBuf> {
        // Track ids name the file, so anything that could leave the folder is not cached.
        if id.is_empty()
            || !id
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        {
            return None;
        }
        Some(
            glib::user_cache_dir()
                .join("neko-cloud")
                .join("lyrics")
                .join(id),
        )
    }

    /// The version kept, and how it was set; files from before settings were kept read as unset.
    #[derive(serde::Serialize, serde::Deserialize)]
    struct Kept {
        #[serde(flatten)]
        lyrics: Lyrics,
        #[serde(default)]
        setting: LyricSetting,
    }

    pub fn read(id: &str) -> Option<(Lyrics, LyricSetting)> {
        let bytes = std::fs::read(file(id)?).ok()?;
        let kept: Kept = serde_json::from_slice(&bytes).ok()?;
        Some((kept.lyrics, kept.setting))
    }

    pub fn write(id: &str, l: &Lyrics, setting: &LyricSetting) {
        let Some(path) = file(id) else { return };
        if l.lines.is_empty() {
            return;
        }
        let result = (|| -> std::io::Result<()> {
            std::fs::create_dir_all(path.parent().unwrap())?;
            let tmp = path.with_extension("tmp");
            let kept = Kept {
                lyrics: l.clone(),
                setting: setting.clone(),
            };
            std::fs::write(&tmp, serde_json::to_vec(&kept)?)?;
            std::fs::rename(tmp, &path)
        })();
        if let Err(e) = result {
            eprintln!("lyrics cache: {e}");
        }
    }
}

/// Fisher–Yates with GLib's random numbers.
pub fn shuffle<T>(v: &mut [T]) {
    for i in (1..v.len()).rev() {
        let j = glib::random_int_range(0, i as i32 + 1) as usize;
        v.swap(i, j);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A pw-dump with this process's stream linked to a USB DAC that runs at 192 kHz.
    fn dump(stream_volume: f64) -> serde_json::Value {
        serde_json::json!([
            {"id": 30, "type": "PipeWire:Interface:Metadata", "props": {"metadata.name": "default"},
             "metadata": [{"key": "default.audio.sink", "value": {"name": "hdmi"}}]},
            {"id": 40, "type": "PipeWire:Interface:Node", "info": {"props": {"node.name": "hdmi", "node.description": "HDMI", "media.class": "Audio/Sink"},
             "params": {"Format": [{"format": "S16LE", "rate": 48000, "channels": 2}]}}},
            {"id": 62, "type": "PipeWire:Interface:Node", "info": {"props": {"node.name": "alsa_output.usb", "node.description": "MiniFuse 1 Pro", "media.class": "Audio/Sink", "device.api": "alsa"},
             "params": {"Format": [{"format": "S32LE", "rate": 192000, "channels": 4}], "Props": [{"softVolumes": [1.0, 1.0, 1.0, 1.0], "softMute": false}]}}},
            {"id": 90, "type": "PipeWire:Interface:Node", "info": {"props": {"media.class": "Stream/Output/Audio", "application.process.id": 4242},
             "params": {"Props": [{"volume": stream_volume, "channelVolumes": [1.0, 1.0]}]}}},
            {"id": 91, "type": "PipeWire:Interface:Link", "info": {"output-node-id": 90, "input-node-id": 62}}
        ])
    }

    #[test]
    fn the_route_is_where_the_stream_goes() {
        let r = route_from_dump(&dump(1.0), 4242, None).unwrap();
        assert_eq!(r.spec(), "MiniFuse 1 Pro · 32-bit / 192 kHz · 4 聲道");
        assert!(!r.scaled && !r.bluetooth);
        assert!(route_from_dump(&dump(0.5), 4242, None).unwrap().scaled);
        // Nothing playing: the chosen device, else the default one.
        assert_eq!(
            route_from_dump(&dump(1.0), 1, Some("MiniFuse 1 Pro"))
                .unwrap()
                .rate,
            192000
        );
        assert_eq!(
            route_from_dump(&dump(1.0), 1, None).unwrap().spec(),
            "HDMI · 16-bit / 48 kHz · 立體聲"
        );
        assert_eq!(route_from_dump(&serde_json::json!([]), 1, None), None);
    }

    #[test]
    fn only_a_confirmed_route_is_bit_perfect() {
        let mut st = State {
            rate: 1.0,
            volume: 1.0,
            ..Default::default()
        };
        let t = Track {
            codec: "FLAC".into(),
            sample_rate: 48000,
            bit_depth: 24,
            ..Default::default()
        };
        let route = |rate, format: &str| Route {
            rate,
            format: format.into(),
            ..Default::default()
        };
        assert_eq!(st.quality(&t), (Quality::Lossless, None));
        st.route = Some(route(192000, "S32LE"));
        assert_eq!(
            st.quality(&t),
            (Quality::Lossless, Some("重新取樣 48 → 192 kHz".into()))
        );
        st.route = Some(route(48000, "S16LE"));
        assert_eq!(st.quality(&t).1.as_deref(), Some("降為 16-bit"));
        st.route = Some(route(48000, "S32LE"));
        assert_eq!(st.quality(&t), (Quality::BitPerfect, None));
        st.volume = 0.8;
        assert_eq!(st.quality(&t).1.as_deref(), Some("音量 80%"));
    }
}
