//! Neko Music, after the Mac app (apple/NekoCloud/MacMusic.swift): the sidebar on the left, the
//! page, the 正在播放 / 歌詞 / 待播清單 panel on the right and the transport bar along the bottom.
//! The parts that move with the song (time, lyrics) are their own components with their own clock
//! (live.rs), so the pages don't redraw four times a second.
//!
//! state and update here; pages.rs the pages; chrome.rs the sidebar, transport, panel and
//! full-screen lyrics; parts.rs the shared pieces (cards, song table, menus).

mod chrome;
mod live;
mod pages;
pub mod parts;

use crate::api::{self, R, Session};
use crate::model::*;
use crate::player::Player;
use live::Ev;
use std::collections::{HashMap, HashSet, VecDeque};
use std::rc::Rc;
use windows_reactor::*;

/// Tiles or rows built per page until 顯示更多; also bounds the covers held in memory.
const LIMIT: usize = 120;
const COVER_BATCH: usize = 8;
const SIDEBAR_W: f64 = 254.0; // the Mac's: rail and sidebar 350 together
const PANEL_W: f64 = 340.0;
/// Page margin, as the Mac's.
const PAGE: f64 = 32.0;

#[derive(Clone, Copy, PartialEq)]
pub enum List {
    All,
    Top,
    Recent,
    HiRes,
}

#[derive(Clone, PartialEq)]
pub enum Route {
    Home,
    Radio,
    Albums,
    Album(String),
    Artists,
    Artist(String),
    Songs(List),
    Favorites,
    Playlists,
    Playlist(String),
    Search,
}

#[derive(Clone, Copy, PartialEq)]
pub enum Pane {
    Now,
    Lyrics,
    Queue,
}

#[derive(Clone, Copy, PartialEq)]
enum Repeat {
    Off,
    All,
    One,
}

#[derive(Clone, Copy, PartialEq)]
pub enum AlbumSort {
    Added,
    Title,
    Artist,
    Year,
}

#[derive(Clone, Copy, PartialEq)]
pub enum ArtistSort {
    Name,
    Plays,
}

#[derive(Clone, Copy, PartialEq)]
pub enum SortCol {
    Title,
    Artist,
    Album,
    Added,
    Time,
}

/// Where a list being played comes from, resolved against the loaded library when played.
#[derive(Clone, PartialEq)]
pub enum Src {
    Album,
    Artist,
    Playlist,
    Songs(List),
    Favorites,
    Search,
    Queue,
    Mix(usize),
    Station(String),
    Genre(String),
    Slot(usize),
    Recs,
}

#[derive(Clone, Copy, PartialEq)]
enum Sleep {
    Off,
    EndOfTrack,
    /// Minutes set.
    Timer(u64),
}

#[derive(Clone, PartialEq)]
pub enum Dialog {
    None,
    NewPlaylist(Vec<String>),
    Rename(String),
    Delete(String),
}

/// The player, compared by identity so components that hold it only redraw for real changes.
#[derive(Clone)]
pub struct Shared(Rc<Player>);

impl PartialEq for Shared {
    fn eq(&self, o: &Self) -> bool {
        Rc::ptr_eq(&self.0, &o.0)
    }
}

/// The session, the space it has, whether it shows, and what to tell when full-screen starts or ends
/// (full-screen takes the whole window, the app rail too, as the Mac's).
pub type Props = (Session, WindowSize, bool, Callback<bool>);

pub struct Music {
    s: Session,
    on_full: Callback<bool>,
    player: Option<Shared>,
    route: Route,
    history: Vec<Route>,
    /// Pages left with 上一頁, for 下一頁.
    ahead: Vec<Route>,
    /// The song row under the pointer, which shows its heart (as the Mac's).
    hovered: Option<usize>,
    /// The queue row under the pointer, which shows its ⋯ (as the Mac's).
    queue_hovered: Option<usize>,
    /// 自動播放: when the queue runs out, go on with other songs from the library.
    autoplay: bool,
    limit: usize,
    width: f64,
    height: f64,
    query: String,
    query_gen: u64,
    search: Vec<Track>,
    error: Option<String>,
    // library
    summary: Option<Summary>,
    slots: Vec<(String, Vec<Track>)>,
    albums: Vec<Album>,
    artists: Vec<Artist>,
    tracks: Vec<Track>,
    playlists: Vec<Playlist>,
    recent: Vec<Track>,
    top: Vec<Track>,
    mixes: Vec<Mix>,
    album: Option<AlbumDetail>,
    artist: Option<ArtistDetail>,
    playlist: Option<PlaylistDetail>,
    album_sort: AlbumSort,
    album_format: Format,
    artist_sort: ArtistSort,
    song_format: Format,
    song_sort: Option<(SortCol, bool)>,
    covers: HashMap<String, EncodedImage>,
    /// Each cover's average colour, the full-screen room's tint (as the Mac's dominantColor).
    tints: HashMap<String, (u8, u8, u8)>,
    /// Each cover at 16×16, stretched behind the lyrics pane as the Mac's blurred cover.
    blurs: HashMap<String, EncodedImage>,
    asked: HashSet<String>,
    pending: VecDeque<String>,
    fetching: bool,
    // playback
    queue: Vec<Track>,
    at: usize,
    /// Songs right after the current one put there with 插播下一首 (接下來播放).
    next_n: usize,
    source: String,
    playing: bool,
    volume: f64,
    shuffle: bool,
    repeat: Repeat,
    lyrics: Option<(String, Option<Rc<Vec<Lyrics>>>)>, // track id, its versions once loaded
    lyric_pick: usize,
    reading: Reading,
    show_tr: bool,
    panel: Option<Pane>,
    panel_closed: bool,
    full: bool,
    rate: f64,
    sleep: Sleep,
    sleep_gen: u64,
    ab: Option<(f64, Option<f64>)>,
    /// 輸出裝置: the sound outputs as (id, name), and the one chosen (None is the system default).
    outputs: Vec<(String, String)>,
    output: Option<String>,
    dialog: Dialog,
    dialog_text: String,
}

#[derive(Clone)]
pub enum Msg {
    Size(WindowSize),
    Nav(Route),
    Go(Route),
    Back,
    Forward,
    Refresh,
    /// A song row the pointer entered (true) or left.
    Hover(usize, bool),
    QueueHover(usize, bool),
    AutoPlay(bool),
    More,
    Query(String),
    RunQuery(u64),
    Searched(u64, R<Vec<Track>>),
    Summary(R<Summary>),
    Slots(R<Vec<(String, Vec<Track>)>>),
    Albums(R<Vec<Album>>),
    Artists(R<Vec<Artist>>),
    Tracks(R<Vec<Track>>),
    Playlists(R<Vec<Playlist>>),
    Recent(R<Vec<Track>>),
    Top(R<Vec<Track>>),
    AlbumLoaded(String, R<AlbumDetail>),
    ArtistLoaded(String, R<ArtistDetail>),
    PlaylistLoaded(String, R<PlaylistDetail>),
    Covers(Vec<(String, Vec<u8>, Option<((u8, u8, u8), Vec<u8>)>)>),
    AlbumSort(AlbumSort),
    AlbumFormat(String),
    ArtistSort(ArtistSort),
    SongFormat(String),
    SongSort(SortCol),
    Play(Src, usize, bool),
    RowMenu(String, Src, usize),
    RowFav(Src, usize),
    ListMenu(String, Src),
    FavAll(Src),
    AddRec(usize),
    Jump(usize),
    ClearNext,
    Toggle,
    Next,
    Prev,
    Volume(f64),
    Shuffle,
    Repeat,
    Fav,
    FavDone(Vec<String>, bool, R<()>),
    Clock(Ev),
    Lyrics(String, R<LyricsReply>),
    LyricSource(String),
    ReadingSet(String),
    Translation,
    ShowPane(Pane),
    ClosePane,
    Full,
    Rate(f64),
    Sleep(String),
    SleepFire(u64),
    SetA,
    SetB,
    ClearAb,
    Skip(f64),
    /// 音樂來源: the menu's label; the choice is kept on the NAS for every device.
    Source(String),
    SourceSaved(R<()>),
    /// 上傳音樂: pick audio files and send them to the server's music folder.
    Upload,
    Uploaded(Vec<String>),
    Outputs(R<Vec<(String, String)>>),
    /// 輸出裝置: the menu's label, then the device once found (None for the system default).
    Output(String),
    OutputFound(Option<String>, R<Option<windows::Devices::Enumeration::DeviceInformation>>),
    Ask(Dialog),
    DialogText(String),
    DialogClosed(ContentDialogResult),
    Changed(Option<String>, R<()>),
    Dismiss,
    Ignore,
}

impl Component for Music {
    type Input = Props;
    type Message = Msg;

    fn create(p: &Props, cx: &ComponentContext<Self>) -> Self {
        let (player, error) = match Player::new(p.0.clone()) {
            Ok(pl) => (Some(Shared(Rc::new(pl))), None),
            Err(e) => (None, Some(t!("music.error.player", e = e))),
        };
        let m = Music {
            s: p.0.clone(),
            on_full: p.3.clone(),
            player,
            route: Route::Home,
            history: vec![],
            ahead: vec![],
            hovered: None,
            queue_hovered: None,
            autoplay: true,
            limit: LIMIT,
            width: p.1.width,
            height: p.1.height,
            query: String::new(),
            query_gen: 0,
            search: vec![],
            error,
            summary: None,
            slots: vec![],
            albums: vec![],
            artists: vec![],
            tracks: vec![],
            playlists: vec![],
            recent: vec![],
            top: vec![],
            mixes: vec![],
            album: None,
            artist: None,
            playlist: None,
            album_sort: AlbumSort::Added,
            album_format: Format::All,
            artist_sort: ArtistSort::Name,
            song_format: Format::All,
            song_sort: None,
            covers: HashMap::new(),
            tints: HashMap::new(),
            blurs: HashMap::new(),
            asked: HashSet::new(),
            pending: VecDeque::new(),
            fetching: false,
            queue: vec![],
            at: 0,
            next_n: 0,
            source: String::new(),
            playing: false,
            volume: 1.0,
            shuffle: false,
            repeat: Repeat::Off,
            lyrics: None,
            lyric_pick: 0,
            reading: Reading::Hiragana,
            show_tr: true,
            panel: None,
            panel_closed: false,
            full: false,
            rate: 1.0,
            sleep: Sleep::Off,
            sleep_gen: 0,
            ab: None,
            outputs: vec![],
            output: None,
            dialog: Dialog::None,
            dialog_text: String::new(),
        };
        m.load_library(cx);
        cx.spawn_background(|_| Msg::Outputs(crate::player::outputs()));
        m
    }

    fn input_changed(&mut self, p: &Props, cx: &ComponentContext<Self>) {
        self.s = p.0.clone();
        self.on_full = p.3.clone();
        if self.width != p.1.width || self.height != p.1.height {
            self.update(Msg::Size(p.1), cx);
        }
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        let was_full = self.full;
        self.handle(msg, cx);
        if self.full != was_full {
            let _ = self.on_full.call(self.full);
        }
        self.want_visible(cx);
    }

    fn view(&self, p: &Props, cx: &mut ViewContext<Self>) -> View {
        if !p.2 {
            // Behind another app: only the clock stays, so the song plays on to the next and media keys work.
            return Border::new().height(0.0).content(self.clock(Some(Color::transparent()), cx)).into();
        }
        self.shell(cx)
    }
}

// ---------------- state ----------------

impl Music {
    fn load_library(&self, cx: &ComponentContext<Self>) {
        let s = self.s.clone();
        let get = move |f: fn(&Session) -> Msg| {
            let s = s.clone();
            cx.spawn_background(move |_| f(&s));
        };
        get(|s| Msg::Summary(s.get(api::paths::MUSIC, &[])));
        get(|s| Msg::Albums(s.get(api::paths::MUSIC_ALBUMS, &[])));
        get(|s| Msg::Artists(s.get(api::paths::MUSIC_ARTISTS, &[])));
        get(|s| Msg::Tracks(s.get(api::paths::MUSIC_TRACKS, &[]).map(distinct_songs)));
        get(|s| Msg::Playlists(s.get(api::paths::PLAYLISTS, &[])));
        get(|s| Msg::Recent(s.get(api::paths::MUSIC_TRACKS, &[("played", "recent")]).map(distinct_songs)));
        get(|s| Msg::Top(s.get(api::paths::MUSIC_TRACKS, &[("played", "top")]).map(distinct_songs)));
    }

    /// 心情與時段: what was played in each part of the day, from servers that keep play times.
    fn load_slots(&self, cx: &ComponentContext<Self>) {
        let s = self.s.clone();
        cx.spawn_background(move |_| {
            let tz = parts::time_zone();
            let mut found = vec![];
            for key in parts::SLOTS {
                match s.get::<Vec<Track>>(api::paths::MUSIC_TRACKS, &[("played", "slot"), ("slot", key), ("tz", &tz)]) {
                    Ok(list) => {
                        let list = distinct_songs(list);
                        if list.len() >= 5 {
                            found.push((key.to_string(), list));
                        }
                    }
                    Err(e) => return Msg::Slots(Err(e)),
                }
            }
            Msg::Slots(Ok(found))
        });
    }

    fn reload_playlists(&self, cx: &ComponentContext<Self>) {
        let s = self.s.clone();
        cx.spawn_background(move |_| Msg::Playlists(s.get(api::paths::PLAYLISTS, &[])));
    }

    fn handle(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        let s = self.s.clone();
        match msg {
            Msg::Size(z) => (self.width, self.height) = (z.width, z.height),
            Msg::Nav(r) => {
                self.full = false;
                self.history.clear();
                self.ahead.clear();
                if r != self.route {
                    self.go(r, cx);
                }
            }
            Msg::Go(r) => {
                self.full = false;
                if r != self.route {
                    self.history.push(self.route.clone());
                    self.ahead.clear();
                    self.go(r, cx);
                }
            }
            Msg::Back => {
                if let Some(r) = self.history.pop() {
                    self.ahead.push(self.route.clone());
                    self.go(r, cx);
                }
            }
            Msg::Forward => {
                if let Some(r) = self.ahead.pop() {
                    self.history.push(self.route.clone());
                    self.go(r, cx);
                }
            }
            Msg::AutoPlay(on) => self.autoplay = on,
            Msg::Hover(i, true) => self.hovered = Some(i),
            Msg::Hover(i, false) => {
                if self.hovered == Some(i) {
                    self.hovered = None;
                }
            }
            Msg::QueueHover(i, true) => self.queue_hovered = Some(i),
            Msg::QueueHover(i, false) => {
                if self.queue_hovered == Some(i) {
                    self.queue_hovered = None;
                }
            }
            Msg::Refresh => {
                self.load_library(cx);
                self.go(self.route.clone(), cx);
                cx.spawn_background(|_| Msg::Outputs(crate::player::outputs()));
            }
            Msg::Source(label) => {
                let Some(sum) = &self.summary else { return };
                let libs = sum.libraries.clone().unwrap_or_default();
                let chosen = sum.music_libs.clone().unwrap_or_default();
                let label = label.trim_start_matches(parts::CHECK);
                let next: Vec<String> = if label == t!("music.source.all") {
                    vec![]
                } else if let Some(l) = libs.iter().find(|l| parts::source_label(l) == label) {
                    // From every library, a pick means that one alone; after that, picks add and remove.
                    let mut c = if chosen.is_empty() { vec![] } else { chosen.clone() };
                    match c.iter().position(|x| *x == l.id) {
                        Some(i) => _ = c.remove(i),
                        None => c.push(l.id.clone()),
                    }
                    c
                } else {
                    return;
                };
                // None left, or all of them, is every library.
                let next = if next.len() == libs.len() { vec![] } else { next };
                cx.spawn_background(move |_| Msg::SourceSaved(s.send("PUT", api::paths::MUSIC_SOURCES, &[], Some(serde_json::json!({ "libs": next })))));
            }
            Msg::SourceSaved(r) => {
                if self.ok(r).is_some() {
                    // Every list changes with the source: drop the open album or artist and read it all again.
                    self.album = None;
                    self.artist = None;
                    self.load_library(cx);
                    self.go(self.route.clone(), cx);
                }
            }
            Msg::Upload => {
                let Some(lib) = self.summary.as_ref().and_then(|s| s.upload_lib.clone()) else { return };
                let dir = self.summary.as_ref().and_then(|s| s.upload_dir.clone()).unwrap_or_default();
                let owner = crate::ui::foreground_window();
                cx.spawn_background(move |_| {
                    let files = crate::ui::pick_audio_files(owner, t!("music.upload.title"), t!("music.upload.kind"));
                    if files.is_empty() {
                        return Msg::Ignore;
                    }
                    let mut failed = vec![];
                    for p in &files {
                        let name = p.file_name().unwrap_or_default().to_string_lossy().to_string();
                        let remote = if dir.is_empty() { name.clone() } else { format!("{dir}/{name}") };
                        if let Err(e) = s.upload(&lib, &remote, p) {
                            failed.push(format!("{name}：{e}"));
                        }
                    }
                    // Look for the new files now rather than at the next scan, and give the scan a moment.
                    let _ = s.send("POST", api::paths::LIBRARIES_RESCAN, &[("lib", &lib)], None);
                    std::thread::sleep(std::time::Duration::from_secs(5));
                    Msg::Uploaded(failed)
                });
            }
            Msg::Uploaded(failed) => {
                if let Some(first) = failed.first() {
                    self.error = Some(t!("music.upload.failed", n = failed.len(), first = first));
                }
                self.load_library(cx);
            }
            Msg::Outputs(r) => {
                if let Ok(v) = r {
                    self.outputs = v;
                }
            }
            Msg::Output(label) => {
                let label = label.trim_start_matches(parts::CHECK);
                let id = self.outputs.iter().find(|(_, n)| n == label).map(|(id, _)| id.clone());
                if id.is_none() && label != t!("music.output.default") {
                    return;
                }
                cx.spawn_background(move |_| {
                    let found = match &id {
                        Some(i) => crate::player::output(i).map(Some),
                        None => Ok(None),
                    };
                    Msg::OutputFound(id, found)
                });
            }
            Msg::OutputFound(id, r) => {
                let Some(d) = self.ok(r) else { return };
                if let Some(p) = &self.player {
                    match p.0.set_output(d.as_ref()) {
                        Ok(()) => self.output = id,
                        Err(e) => self.error = Some(e),
                    }
                }
            }
            Msg::More => self.limit += LIMIT,
            Msg::Query(q) => {
                if q == self.query {
                    return;
                }
                self.query = q;
                self.query_gen += 1;
                let g = self.query_gen;
                cx.spawn_background(move |_| {
                    std::thread::sleep(std::time::Duration::from_millis(250)); // debounce typing
                    Msg::RunQuery(g)
                });
            }
            Msg::RunQuery(g) => {
                if g != self.query_gen {
                    return;
                }
                let q = self.query.trim().to_string();
                if q.is_empty() {
                    if self.route == Route::Search {
                        let back = self.history.pop().unwrap_or(Route::Home);
                        self.go(back, cx);
                    }
                    return;
                }
                if self.route != Route::Search {
                    self.history.push(self.route.clone());
                    self.go(Route::Search, cx);
                }
                cx.spawn_background(move |_| Msg::Searched(g, s.get(api::paths::MUSIC_TRACKS, &[("q", &q)]).map(distinct_songs)));
            }
            Msg::Searched(g, r) => {
                if g == self.query_gen {
                    self.search = self.ok(r).unwrap_or_default();
                }
            }
            Msg::Summary(r) => {
                self.summary = self.ok(r);
                if self.summary.as_ref().and_then(|s| s.play_slots) == Some(true) {
                    self.load_slots(cx);
                }
            }
            Msg::Slots(r) => self.slots = self.ok(r).unwrap_or_default(),
            Msg::Albums(r) => self.albums = self.ok(r).unwrap_or_default(),
            Msg::Artists(r) => self.artists = self.ok(r).unwrap_or_default(),
            Msg::Tracks(r) => {
                self.tracks = self.ok(r).unwrap_or_default();
                self.mixes = daily_mixes(&self.tracks, &mut DailyShuffle(parts::today() as u64));
            }
            Msg::Playlists(r) => self.playlists = self.ok(r).unwrap_or_default(),
            Msg::Recent(r) => self.recent = self.ok(r).unwrap_or_default(),
            Msg::Top(r) => self.top = self.ok(r).unwrap_or_default(),
            Msg::AlbumLoaded(id, r) => {
                if self.route == Route::Album(id) {
                    self.album = self.ok(r);
                }
            }
            Msg::ArtistLoaded(id, r) => {
                if self.route == Route::Artist(id) {
                    self.artist = self.ok(r);
                }
            }
            Msg::PlaylistLoaded(id, r) => {
                if self.route == Route::Playlist(id) {
                    self.playlist = self.ok(r);
                }
            }
            Msg::Covers(list) => {
                self.fetching = false;
                for (id, b, look) in list {
                    if let Some((c, small)) = look {
                        self.tints.insert(id.clone(), c);
                        self.blurs.insert(id.clone(), EncodedImage::new(small));
                    }
                    self.covers.insert(id, EncodedImage::new(b));
                }
                self.fetch_covers(cx);
            }
            Msg::AlbumSort(v) => self.album_sort = v,
            Msg::AlbumFormat(l) => self.album_format = parts::format_from(&l),
            Msg::ArtistSort(v) => self.artist_sort = v,
            Msg::SongFormat(l) => {
                self.song_format = parts::format_from(&l);
                self.limit = LIMIT;
            }
            Msg::SongSort(c) => {
                self.song_sort = match self.song_sort {
                    Some((x, true)) if x == c => Some((c, false)),
                    Some((x, false)) if x == c => None,
                    _ => Some((c, true)),
                }
            }
            Msg::Play(src, i, shuffle) => {
                let list = self.resolve(&src);
                if src == Src::Queue {
                    self.jump(i);
                } else {
                    self.source = self.src_name(&src);
                    self.start(list, i, shuffle || self.shuffle);
                }
                self.load_current(cx);
            }
            Msg::RowMenu(label, src, i) => {
                let Some(t) = self.resolve(&src).get(i).cloned() else { return };
                self.song_action(&label, vec![t], Some((src, i)), cx);
            }
            Msg::RowFav(src, i) => {
                if let Some(t) = self.resolve(&src).get(i).cloned() {
                    self.set_fav(vec![t.id.clone()], !t.fav, cx);
                }
            }
            Msg::ListMenu(label, src) => {
                let list = self.resolve(&src);
                if label == t!("music.playlist.rename") {
                    if let Some(p) = &self.playlist {
                        self.dialog_text = p.playlist.name.clone();
                        self.dialog = Dialog::Rename(p.playlist.id.clone());
                    }
                } else if label == t!("music.playlist.delete") {
                    if let Some(p) = &self.playlist {
                        self.dialog = Dialog::Delete(p.playlist.id.clone());
                    }
                } else {
                    self.song_action(&label, list, None, cx);
                }
            }
            Msg::FavAll(src) => {
                let list = self.resolve(&src);
                let on = !list.iter().all(|t| t.fav);
                self.set_fav(list.iter().map(|t| t.id.clone()).collect(), on, cx);
            }
            Msg::AddRec(i) => {
                let (Some(p), Some(t)) = (&self.playlist, self.recs().get(i).cloned()) else { return };
                let id = p.playlist.id.clone();
                self.add_to_playlist(id, vec![t.id], cx);
            }
            Msg::Jump(i) => {
                if i < self.queue.len() {
                    self.jump(i);
                    self.load_current(cx);
                }
            }
            Msg::ClearNext => {
                let from = (self.at + 1).min(self.queue.len());
                let to = (from + self.next_n).min(self.queue.len());
                self.queue.drain(from..to);
                self.next_n = 0;
            }
            Msg::Toggle => {
                let Some(p) = &self.player else { return };
                if self.queue.is_empty() {
                    let list = if self.recent.is_empty() { self.tracks.clone() } else { self.recent.clone() };
                    self.source = t!("music.recent.title").to_string();
                    self.start(list, 0, false);
                    return self.load_current(cx);
                }
                if self.playing {
                    p.0.pause();
                } else {
                    p.0.play();
                }
                self.playing = !self.playing;
            }
            Msg::Next => self.step(1, cx),
            Msg::Prev => {
                let pos = self.player.as_ref().map(|p| p.0.position()).unwrap_or(0.0);
                if pos > 3.0 || self.at == 0 {
                    if let Some(p) = &self.player {
                        p.0.seek(0.0);
                    }
                } else {
                    self.step(-1, cx);
                }
            }
            Msg::Volume(v) => {
                self.volume = v / 100.0;
                if let Some(p) = &self.player {
                    p.0.set_volume(self.volume);
                }
            }
            Msg::Shuffle => {
                self.shuffle = !self.shuffle;
                let from = self.at + 1 + self.next_n; // 接下來播放 keeps its order
                if self.shuffle && from < self.queue.len() {
                    let mut rest = self.queue.split_off(from);
                    rng().shuffle(&mut rest);
                    self.queue.extend(rest);
                }
            }
            Msg::Repeat => {
                self.repeat = match self.repeat {
                    Repeat::Off => Repeat::All,
                    Repeat::All => Repeat::One,
                    Repeat::One => Repeat::Off,
                }
            }
            Msg::Fav => {
                if let Some(t) = self.current().cloned() {
                    self.set_fav(vec![t.id], !t.fav, cx);
                }
            }
            Msg::FavDone(ids, on, r) => {
                if let Err(e) = r {
                    self.error = Some(e);
                    for id in &ids {
                        self.mark_fav(id, !on); // put it back
                    }
                }
            }
            Msg::Clock(ev) => match ev {
                Ev::Ended => {
                    if self.sleep == Sleep::EndOfTrack {
                        self.sleep = Sleep::Off;
                        self.playing = false;
                    } else if self.repeat == Repeat::One {
                        self.load_current(cx);
                    } else {
                        self.step(1, cx);
                    }
                }
                Ev::Next => self.step(1, cx),
                Ev::Prev => self.handle(Msg::Prev, cx),
                Ev::Playing(on) => self.playing = on,
                Ev::Failed(e) => {
                    let title = self.current().map(|t| t.title.clone()).unwrap_or_default();
                    self.error = Some(if e.is_empty() { t!("music.error.codec", title = title) } else { t!("music.error.play", title = title, e = e) });
                    self.playing = false;
                }
            },
            Msg::Lyrics(id, r) => {
                if self.lyrics.as_ref().is_some_and(|(i, _)| *i == id) {
                    let v: Vec<Lyrics> = r.ok().map(|reply| reply.versions()).unwrap_or_default().into_iter().filter(|l| !l.lines.is_empty()).collect();
                    // Word-timed first, as the Mac picks.
                    self.lyric_pick = v.iter().position(|l| l.words).unwrap_or(0);
                    self.lyrics = Some((id, Some(Rc::new(v))));
                }
            }
            Msg::LyricSource(label) => {
                if let Some((_, Some(v))) = &self.lyrics {
                    if let Some(i) = v.iter().position(|l| parts::lyric_source(l) == label) {
                        self.lyric_pick = i;
                    }
                }
            }
            Msg::ReadingSet(label) => {
                if let Some(r) = Reading::ALL.into_iter().find(|r| parts::reading_title(*r) == label) {
                    self.reading = r;
                }
            }
            Msg::Translation => self.show_tr = !self.show_tr,
            Msg::ShowPane(p) => {
                self.full = false;
                if self.panel == Some(p) {
                    self.panel = None;
                    self.panel_closed = true;
                } else {
                    self.panel = Some(p);
                }
            }
            Msg::ClosePane => {
                self.panel = None;
                self.panel_closed = true;
            }
            Msg::Full => self.full = !self.full,
            Msg::Rate(r) => {
                self.rate = r;
                if let Some(p) = &self.player {
                    p.0.set_rate(r);
                }
            }
            Msg::Sleep(label) => {
                self.sleep_gen += 1;
                let minutes = [(t!("music.sleep.m15"), 15), (t!("music.sleep.m30"), 30), (t!("music.sleep.m60"), 60)].into_iter().find(|(l, _)| *l == label).map(|(_, m)| m);
                self.sleep = if label == t!("music.sleep.end_of_track") {
                    Sleep::EndOfTrack
                } else if let Some(m) = minutes {
                    let g = self.sleep_gen;
                    cx.spawn_background(move |_| {
                        std::thread::sleep(std::time::Duration::from_secs(m * 60));
                        Msg::SleepFire(g)
                    });
                    Sleep::Timer(m)
                } else {
                    Sleep::Off
                };
            }
            Msg::SleepFire(g) => {
                if g == self.sleep_gen && matches!(self.sleep, Sleep::Timer(_)) {
                    self.sleep = Sleep::Off;
                    if let Some(p) = &self.player {
                        p.0.pause();
                    }
                    self.playing = false;
                }
            }
            Msg::SetA => self.ab = self.player.as_ref().map(|p| (p.0.position(), None)),
            Msg::SetB => {
                if let (Some((a, _)), Some(p)) = (self.ab, &self.player) {
                    let b = p.0.position();
                    self.ab = (b > a + 1.0).then_some((a, Some(b)));
                }
            }
            Msg::ClearAb => self.ab = None,
            Msg::Skip(d) => {
                if let Some(p) = &self.player {
                    p.0.seek(p.0.position() + d);
                }
            }
            Msg::Ask(d) => {
                self.dialog_text.clear();
                self.dialog = d;
            }
            Msg::DialogText(t) => self.dialog_text = t,
            Msg::DialogClosed(r) => {
                let d = std::mem::replace(&mut self.dialog, Dialog::None);
                let name = self.dialog_text.trim().to_string();
                if r != ContentDialogResult::Primary {
                    return;
                }
                match d {
                    Dialog::NewPlaylist(ids) if !name.is_empty() => cx.spawn_background(move |_| {
                        let body = serde_json::json!({ "name": name, "trackIds": ids });
                        Msg::Changed(None, s.send("POST", api::paths::PLAYLIST_CREATE, &[], Some(body)))
                    }),
                    Dialog::Rename(id) if !name.is_empty() => cx.spawn_background(move |_| {
                        let r = s.send("PUT", &api::paths::playlist_rename(&id), &[], Some(serde_json::json!({ "name": name })));
                        Msg::Changed(Some(id.clone()), r)
                    }),
                    Dialog::Delete(id) => {
                        self.playlists.retain(|p| p.id != id);
                        if self.route == Route::Playlist(id.clone()) {
                            self.history.clear();
                            self.go(Route::Playlists, cx);
                        }
                        cx.spawn_background(move |_| Msg::Changed(None, s.send("DELETE", &api::paths::playlist_delete(&id), &[], None)))
                    }
                    _ => return,
                };
            }
            Msg::Changed(id, r) => {
                if self.ok(r).is_some() {
                    if let Some(id) = id.filter(|id| self.route == Route::Playlist(id.clone())) {
                        cx.spawn_background(move |_| Msg::PlaylistLoaded(id.clone(), s.get(&api::paths::playlist(&id), &[])));
                    }
                }
                self.reload_playlists(cx);
            }
            Msg::Dismiss => self.error = None,
            Msg::Ignore => {}
        }
    }

    /// What a song's ⋯ menu (or a list's ⋯ menu, for all of its songs) does.
    fn song_action(&mut self, label: &str, songs: Vec<Track>, row: Option<(Src, usize)>, cx: &ComponentContext<Self>) {
        let Some(first) = songs.first().cloned() else { return };
        let ids: Vec<String> = songs.iter().map(|t| t.id.clone()).collect();
        if label == t!("music.menu.fav_add") || label == t!("music.menu.fav_remove") {
            self.set_fav(ids, label == t!("music.menu.fav_add"), cx);
        } else if label == t!("music.menu.play_next") {
            if self.queue.is_empty() {
                self.source = first.title.clone();
                self.start(songs, 0, false);
                self.load_current(cx);
            } else {
                let at = (self.at + 1 + self.next_n).min(self.queue.len());
                self.next_n += songs.len();
                self.queue.splice(at..at, songs);
            }
        } else if label == t!("music.menu.new_playlist") {
            self.dialog_text.clear();
            self.dialog = Dialog::NewPlaylist(ids);
        } else if label == t!("music.menu.go_album") {
            self.handle(Msg::Go(Route::Album(first.album_id)), cx);
        } else if label == t!("music.menu.go_artist") {
            self.handle(Msg::Go(Route::Artist(first.artist_id)), cx);
        } else if label == t!("music.menu.remove_queue") {
            if let Some((Src::Queue, i)) = row {
                self.remove_from_queue(i);
            }
        } else if label == t!("music.menu.remove_playlist") {
            let (Some(p), Some(item)) = (&self.playlist, first.item_id) else { return };
            let (s, id) = (self.s.clone(), p.playlist.id.clone());
            if let Some(p) = &mut self.playlist {
                p.tracks.retain(|t| t.item_id != Some(item));
            }
            cx.spawn_background(move |_| {
                let r = s.send("DELETE", &api::paths::playlist_remove_item(&id, &item.to_string()), &[], None);
                Msg::Changed(Some(id.clone()), r)
            });
        } else if let Some(p) = self.playlists.iter().find(|p| p.name == label) {
            // 加入播放清單 ▸ <name>
            let id = p.id.clone();
            self.add_to_playlist(id, ids, cx);
        }
    }

    fn add_to_playlist(&self, id: String, ids: Vec<String>, cx: &ComponentContext<Self>) {
        let s = self.s.clone();
        cx.spawn_background(move |_| {
            let r = s.send("POST", &api::paths::playlist_add_items(&id), &[], Some(serde_json::json!({ "trackIds": ids })));
            Msg::Changed(Some(id.clone()), r)
        });
    }

    fn ok<T>(&mut self, r: R<T>) -> Option<T> {
        r.map_err(|e| self.error = Some(e)).ok()
    }

    fn go(&mut self, r: Route, cx: &ComponentContext<Self>) {
        let s = self.s.clone();
        self.limit = LIMIT;
        match &r {
            Route::Album(id) if self.album.as_ref().is_none_or(|a| a.album.id != *id) => {
                self.album = None;
                let id = id.clone();
                cx.spawn_background(move |_| {
                    // One of each song, as the Mac's: the same file in two libraries is listed once.
                    let r = s.get::<AlbumDetail>(&api::paths::music_album(&id), &[]).map(|mut d| {
                        d.tracks = distinct_songs(d.tracks);
                        d
                    });
                    Msg::AlbumLoaded(id.clone(), r)
                });
            }
            Route::Artist(id) if self.artist.as_ref().is_none_or(|a| a.artist.id != *id) => {
                self.artist = None;
                let id = id.clone();
                cx.spawn_background(move |_| Msg::ArtistLoaded(id.clone(), s.get(&api::paths::music_artist(&id), &[])));
            }
            Route::Playlist(id) => {
                if self.playlist.as_ref().is_some_and(|p| p.playlist.id != *id) {
                    self.playlist = None;
                }
                let id = id.clone();
                cx.spawn_background(move |_| Msg::PlaylistLoaded(id.clone(), s.get(&api::paths::playlist(&id), &[])));
            }
            Route::Home | Route::Songs(List::Recent) => {
                cx.spawn_background(move |_| Msg::Recent(s.get(api::paths::MUSIC_TRACKS, &[("played", "recent")]).map(distinct_songs)));
            }
            Route::Songs(List::Top) => {
                cx.spawn_background(move |_| Msg::Top(s.get(api::paths::MUSIC_TRACKS, &[("played", "top")]).map(distinct_songs)));
            }
            Route::Songs(_) => {
                self.song_format = Format::All;
                self.song_sort = None;
            }
            _ => {}
        }
        self.route = r;
    }

    fn current(&self) -> Option<&Track> {
        self.queue.get(self.at)
    }

    /// Replaces the queue with `list`, playing item `i` first.
    fn start(&mut self, mut list: Vec<Track>, i: usize, shuffle: bool) {
        if list.is_empty() {
            return;
        }
        let i = i.min(list.len() - 1);
        if shuffle {
            let first = list.remove(i);
            rng().shuffle(&mut list);
            list.insert(0, first);
            self.at = 0;
        } else {
            self.at = i;
        }
        self.queue = list;
        self.next_n = 0;
        if self.panel.is_none() && !self.panel_closed {
            self.panel = Some(Pane::Now);
        }
    }

    fn jump(&mut self, i: usize) {
        let i = i.min(self.queue.len().saturating_sub(1));
        if i > self.at {
            self.next_n = self.next_n.saturating_sub(i - self.at);
        }
        self.at = i;
    }

    fn remove_from_queue(&mut self, i: usize) {
        if i == self.at || i >= self.queue.len() {
            return;
        }
        self.queue.remove(i);
        if i < self.at {
            self.at -= 1;
        } else if i <= self.at + self.next_n {
            self.next_n -= 1;
        }
    }

    fn step(&mut self, d: isize, cx: &ComponentContext<Self>) {
        let n = self.queue.len() as isize;
        if n == 0 {
            return;
        }
        let i = self.at as isize + d;
        if i >= n && self.repeat == Repeat::Off && self.autoplay {
            // 自動播放, as the Mac and Linux apps: up to 15 songs not yet in the queue, in random order.
            let queued: HashSet<&str> = self.queue.iter().map(|t| t.id.as_str()).collect();
            let mut more: Vec<Track> = self.tracks.iter().filter(|t| !queued.contains(t.id.as_str())).cloned().collect();
            rng().shuffle(&mut more);
            more.truncate(15);
            if !more.is_empty() {
                self.queue.extend(more);
                self.jump(i as usize);
                self.load_current(cx);
                return;
            }
        }
        if i >= n && self.repeat == Repeat::Off {
            // The end of the list: stop, and put the panel away as the Mac does.
            self.playing = false;
            if let Some(p) = &self.player {
                p.0.pause();
                p.0.seek(0.0);
            }
            self.panel = None;
            return;
        }
        self.jump(if i >= n { 0 } else { i.clamp(0, n - 1) as usize });
        self.load_current(cx);
    }

    fn load_current(&mut self, cx: &ComponentContext<Self>) {
        let Some(t) = self.current().cloned() else { return };
        if let Some(p) = &self.player {
            p.0.set_volume(self.volume);
            p.0.load(&t.id, &t.title, &t.artist, &t.album);
            p.0.set_rate(self.rate);
            self.playing = true;
        }
        self.ab = None;
        self.error = None;
        let s = self.s.clone();
        let id = t.id.clone();
        cx.spawn_background(move |_| {
            let _ = s.send("POST", &api::paths::music_play(&id), &[], None); // counts toward 最近播放 / 最常播放
            Msg::Ignore
        });
        if self.lyrics.as_ref().is_none_or(|(i, _)| *i != t.id) {
            self.lyrics = Some((t.id.clone(), None));
            self.lyric_pick = 0;
            let (s, id) = (self.s.clone(), t.id.clone());
            cx.spawn_background(move |_| Msg::Lyrics(id.clone(), s.get(&api::paths::music_lyrics(&id), &[("kana", "1"), ("sources", "1")])));
        }
    }

    fn set_fav(&mut self, ids: Vec<String>, on: bool, cx: &ComponentContext<Self>) {
        for id in &ids {
            self.mark_fav(id, on);
        }
        let s = self.s.clone();
        cx.spawn_background(move |_| {
            let mut r = Ok(());
            for id in &ids {
                let path = if on { api::paths::music_favorite_put(id) } else { api::paths::music_favorite_delete(id) };
                if let Err(e) = s.send(if on { "PUT" } else { "DELETE" }, &path, &[], None) {
                    r = Err(e);
                }
            }
            Msg::FavDone(ids.clone(), on, r)
        });
    }

    fn mark_fav(&mut self, id: &str, on: bool) {
        let lists = [
            Some(&mut self.tracks),
            Some(&mut self.queue),
            Some(&mut self.search),
            Some(&mut self.recent),
            Some(&mut self.top),
            self.album.as_mut().map(|a| &mut a.tracks),
            self.playlist.as_mut().map(|p| &mut p.tracks),
        ];
        for t in lists.into_iter().flatten().flat_map(|l| l.iter_mut()).filter(|t| t.id == id) {
            t.fav = on;
        }
    }

    fn resolve(&self, src: &Src) -> Vec<Track> {
        match src {
            Src::Album => self.album.as_ref().map(|a| a.tracks.clone()).unwrap_or_default(),
            Src::Artist => self.artist_tracks(),
            Src::Playlist => self.playlist.as_ref().map(|p| p.tracks.clone()).unwrap_or_default(),
            Src::Songs(l) => self.song_list(*l),
            Src::Favorites => self.tracks.iter().filter(|t| t.fav).cloned().collect(),
            Src::Search => self.search.clone(),
            Src::Queue => self.queue.clone(),
            Src::Mix(i) => self.mixes.get(*i).map(|m| m.tracks.clone()).unwrap_or_default(),
            Src::Station(id) => artist_station(id, &self.tracks),
            Src::Genre(g) => self.tracks.iter().filter(|t| t.genre.trim().to_lowercase() == *g).cloned().collect(),
            Src::Slot(i) => self.slots.get(*i).map(|(_, v)| v.clone()).unwrap_or_default(),
            Src::Recs => self.recs(),
        }
    }

    /// 來自「…」 in 待播清單.
    fn src_name(&self, src: &Src) -> String {
        match src {
            Src::Album => self.album.as_ref().map(|a| a.album.title.clone()).unwrap_or_default(),
            Src::Artist => self.artist.as_ref().map(|a| a.artist.name.clone()).unwrap_or_default(),
            Src::Playlist => self.playlist.as_ref().map(|p| p.playlist.name.clone()).unwrap_or_default(),
            Src::Songs(l) => parts::list_title(*l).to_string(),
            Src::Favorites => t!("music.favorites.title").to_string(),
            Src::Search => t!("music.search.results").to_string(),
            Src::Queue => self.source.clone(),
            Src::Mix(i) => self.mixes.get(*i).map(|m| parts::mix_text(m).1).unwrap_or_default(),
            Src::Station(id) => {
                let name = self.artists.iter().find(|a| a.id == *id).map(|a| a.name.clone()).unwrap_or_default();
                t!("music.radio.station_of", name = name)
            }
            Src::Genre(g) => g.clone(),
            Src::Slot(i) => self.slots.get(*i).map(|(k, _)| parts::slot_title(k).to_string()).unwrap_or_default(),
            Src::Recs => t!("music.playlist.recs").to_string(),
        }
    }

    fn artist_tracks(&self) -> Vec<Track> {
        let Some(a) = &self.artist else { return vec![] };
        let mut v: Vec<Track> = self.tracks.iter().filter(|t| t.artist_id == a.artist.id).cloned().collect();
        v.sort_by(|x, y| (y.plays(), &x.album, x.disc, x.track).cmp(&(x.plays(), &y.album, y.disc, y.track)));
        v
    }

    /// 歌曲 / 高解析度與無損 as filtered and sorted on screen; 最常播放 and 最近播放 as the server ranks them.
    fn song_list(&self, l: List) -> Vec<Track> {
        let mut v: Vec<Track> = match l {
            List::Top => return self.top.clone(),
            List::Recent => return self.recent.clone(),
            List::All => self.tracks.iter().filter(|t| self.song_format.matches(&t.codec, t.bit_depth, t.sample_rate)).cloned().collect(),
            List::HiRes => self.tracks.iter().filter(|t| is_lossless(&t.codec) && self.song_format.matches(&t.codec, t.bit_depth, t.sample_rate)).cloned().collect(),
        };
        if let Some((col, asc)) = self.song_sort {
            let key = |t: &Track| -> String {
                match col {
                    SortCol::Title => t.title.to_lowercase(),
                    SortCol::Artist => t.artist.to_lowercase(),
                    SortCol::Album => t.album.to_lowercase(),
                    SortCol::Added => t.added_at.clone(),
                    SortCol::Time => format!("{:012}", t.duration_ms),
                }
            };
            v.sort_by_key(key);
            if !asc {
                v.reverse();
            }
        }
        v
    }

    fn shown_albums(&self) -> Vec<&Album> {
        let mut v: Vec<&Album> = self.albums.iter().filter(|a| self.album_format.matches(&a.codec, a.bit_depth, a.sample_rate)).collect();
        match self.album_sort {
            AlbumSort::Added => v.sort_by(|a, b| b.added_at.cmp(&a.added_at)),
            AlbumSort::Title => v.sort_by_key(|a| a.title.to_lowercase()),
            AlbumSort::Artist => v.sort_by_key(|a| (a.artist.to_lowercase(), a.year)),
            AlbumSort::Year => v.sort_by(|a, b| b.year.cmp(&a.year)),
        }
        v
    }

    fn shown_artists(&self) -> Vec<&Artist> {
        let mut v: Vec<&Artist> = self.artists.iter().collect();
        if self.artist_sort == ArtistSort::Plays {
            let plays = artist_plays(&self.tracks);
            v.sort_by_key(|a| std::cmp::Reverse(plays.get(&a.id).copied().unwrap_or(0)));
        }
        v
    }

    /// 推薦歌曲 for the open playlist.
    fn recs(&self) -> Vec<Track> {
        self.playlist.as_ref().map(|p| recommendations(&p.tracks, &self.tracks)).unwrap_or_default()
    }

    /// Asks for the covers the current screen shows.
    fn want_visible(&mut self, cx: &ComponentContext<Self>) {
        let mut ids: Vec<String> = vec![];
        let n = self.limit;
        let tracks = |v: &[Track], ids: &mut Vec<String>| ids.extend(v.iter().take(n).filter_map(|t| t.cover_id().map(String::from)));
        if let Some(t) = self.current() {
            ids.extend(t.cover_id().map(String::from));
            // the 關於演出者 card's picture
            if self.panel == Some(Pane::Now) {
                ids.extend(self.artists.iter().find(|a| a.id == t.artist_id).and_then(|a| a.cover_id.clone()));
            }
        }
        if self.panel == Some(Pane::Queue) {
            tracks(&self.queue[self.at.min(self.queue.len())..], &mut ids);
        }
        ids.extend(self.playlists.iter().filter_map(|p| p.cover_id.clone()));
        match &self.route {
            Route::Home => {
                tracks(&unique_albums(&self.recent), &mut ids);
                tracks(&self.top[..self.top.len().min(9)], &mut ids);
                ids.extend(self.recently_added().iter().filter_map(|a| a.cover_id.clone()));
                for m in &self.mixes {
                    tracks(&m.tracks[..m.tracks.len().min(1)], &mut ids);
                }
            }
            Route::Albums => ids.extend(self.shown_albums().iter().take(n).filter_map(|a| a.cover_id.clone())),
            Route::Album(_) => {
                if let Some(a) = &self.album {
                    ids.extend(a.album.cover_id.clone());
                    ids.extend(self.albums.iter().filter(|x| x.artist_id == a.album.artist_id).filter_map(|a| a.cover_id.clone()));
                }
            }
            Route::Artists => ids.extend(self.shown_artists().iter().take(n).filter_map(|a| a.cover_id.clone())),
            Route::Radio => {
                ids.extend(self.stations().iter().filter_map(|a| a.cover_id.clone()));
                for (g, _) in self.genres() {
                    ids.extend(self.tracks.iter().find(|t| t.genre.trim().to_lowercase() == g).and_then(|t| t.cover_id().map(String::from)));
                }
                for (_, v) in &self.slots {
                    tracks(&v[..v.len().min(1)], &mut ids);
                }
            }
            Route::Artist(_) => {
                if let Some(a) = &self.artist {
                    ids.extend(a.artist.cover_id.clone());
                    ids.extend(a.albums.iter().filter_map(|a| a.cover_id.clone()));
                    ids.extend(self.similar_artists().iter().filter_map(|a| a.cover_id.clone()));
                }
                tracks(&self.artist_tracks(), &mut ids);
            }
            Route::Songs(l) => tracks(&self.song_list(*l), &mut ids),
            Route::Favorites => tracks(&self.resolve(&Src::Favorites), &mut ids),
            Route::Playlists => {}
            Route::Playlist(_) => {
                if let Some(p) = &self.playlist {
                    tracks(&p.tracks, &mut ids);
                }
                tracks(&self.recs(), &mut ids);
            }
            Route::Search => {
                tracks(&self.search, &mut ids);
                ids.extend(self.found_albums().iter().filter_map(|a| a.cover_id.clone()));
                ids.extend(self.found_artists().iter().filter_map(|a| a.cover_id.clone()));
            }
        }
        for id in ids {
            if self.asked.insert(id.clone()) {
                self.pending.push_back(id);
            }
        }
        self.fetch_covers(cx);
    }

    fn fetch_covers(&mut self, cx: &ComponentContext<Self>) {
        if self.fetching || self.pending.is_empty() {
            return;
        }
        self.fetching = true;
        let batch: Vec<String> = self.pending.drain(..self.pending.len().min(COVER_BATCH)).collect();
        let s = self.s.clone();
        cx.spawn_background(move |_| {
            // A cover that fails to load just stays a placeholder.
            Msg::Covers(batch.into_iter().filter_map(|id| s.bytes(&api::paths::music_cover(&id)).ok().map(|b| {
                let look = cover_look(&b).ok();
                (id, b, look)
            })).collect())
        });
    }

    fn recently_added(&self) -> Vec<&Album> {
        let mut v: Vec<&Album> = self.albums.iter().collect();
        v.sort_by(|a, b| b.added_at.cmp(&a.added_at));
        v.truncate(12);
        v
    }

    /// 演出者電台: the five most played artists, else the first ones.
    fn stations(&self) -> Vec<&Artist> {
        let plays = artist_plays(&self.tracks);
        let mut v: Vec<&Artist> = self.artists.iter().collect();
        v.sort_by_key(|a| std::cmp::Reverse(plays.get(&a.id).copied().unwrap_or(0)));
        v.truncate(5);
        v
    }

    /// 曲風電台: the genres with the most songs.
    fn genres(&self) -> Vec<(String, usize)> {
        let mut counts: HashMap<String, usize> = HashMap::new();
        for t in &self.tracks {
            let g = t.genre.trim().to_lowercase();
            if !g.is_empty() {
                *counts.entry(g).or_default() += 1;
            }
        }
        let mut v: Vec<(String, usize)> = counts.into_iter().filter(|(_, n)| *n >= 3).collect();
        v.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
        v.truncate(10);
        v
    }

    /// 相似的演出者: those whose main genre is the open artist's.
    fn similar_artists(&self) -> Vec<&Artist> {
        let Some(a) = &self.artist else { return vec![] };
        let mut by_artist: HashMap<&str, Vec<&Track>> = HashMap::new();
        for t in &self.tracks {
            by_artist.entry(t.artist_id.as_str()).or_default().push(t);
        }
        let Some(g) = main_genre(by_artist.get(a.artist.id.as_str()).cloned().unwrap_or_default()) else { return vec![] };
        self.artists
            .iter()
            .filter(|x| x.id != a.artist.id && main_genre(by_artist.get(x.id.as_str()).cloned().unwrap_or_default()).as_deref() == Some(g.as_str()))
            .take(10)
            .collect()
    }

    fn found_albums(&self) -> Vec<&Album> {
        let q = self.query.trim().to_lowercase();
        self.albums.iter().filter(|a| a.title.to_lowercase().contains(&q) || a.artist.to_lowercase().contains(&q)).take(10).collect()
    }

    fn found_artists(&self) -> Vec<&Artist> {
        let q = self.query.trim().to_lowercase();
        self.artists.iter().filter(|a| a.name.to_lowercase().contains(&q)).take(10).collect()
    }

    /// The width the page has between the sidebar and the panel.
    fn page_width(&self) -> f64 {
        let panel = if self.panel.is_some() && !self.full { PANEL_W } else { 0.0 };
        (self.width - SIDEBAR_W - panel - 2.0 * PAGE - 16.0).max(320.0)
    }

    /// Columns and tile width for card grids: five as on the Mac, fewer when tiles would get
    /// smaller than 150, more when they would pass 240.
    fn tiles(&self) -> (usize, f64) {
        let w = self.page_width();
        let n = ((w + 18.0) / 168.0).floor().clamp(2.0, 5.0).max(((w + 18.0) / 258.0).ceil()) as usize;
        (n, ((w - 18.0 * (n - 1) as f64) / n as f64).floor())
    }
}

fn rng() -> DailyShuffle {
    DailyShuffle(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(1))
}
/// What the lyrics need from a cover, as the Mac's: its centre colour (full-screen's room) and a
/// 16×16 PNG of it, which shown stretched is the blurred cover behind the lyrics pane (the reactor
/// has no blur). Windows decodes it small; blocks, so it runs in the background with the download.
fn cover_look(bytes: &[u8]) -> windows::core::Result<((u8, u8, u8), Vec<u8>)> {
    use windows::Graphics::Imaging::*;
    use windows::Storage::Streams::{DataReader, DataWriter, InMemoryRandomAccessStream};
    const SIDE: u32 = 16;
    let stream = InMemoryRandomAccessStream::new()?;
    let w = DataWriter::CreateDataWriter(&stream)?;
    w.WriteBytes(bytes)?;
    w.StoreAsync()?.join()?;
    w.DetachStream()?;
    stream.Seek(0)?;
    let d = BitmapDecoder::CreateAsync(&stream)?.join()?;
    let pixels = |side: u32| -> windows::core::Result<windows::core::Array<u8>> {
        let t = BitmapTransform::new()?;
        t.SetScaledWidth(side)?;
        t.SetScaledHeight(side)?;
        t.SetInterpolationMode(BitmapInterpolationMode::Fant)?; // averages, so the small copy is smooth
        d.GetPixelDataTransformedAsync(BitmapPixelFormat::Rgba8, BitmapAlphaMode::Ignore, &t, ExifOrientationMode::IgnoreExifOrientation, ColorManagementMode::DoNotColorManage)?.join()?.DetachPixelData()
    };
    // The Mac draws a 120px copy into one pixel at low quality, which keeps the colour at the centre
    // rather than the whole cover's: the middle 8×8 of a 120px copy comes out the same.
    let big = pixels(120)?;
    let mut sum = [0u32; 3];
    for y in 56..64 {
        for x in 56..64 {
            let p = &big[(y * 120 + x) * 4..][..3];
            for i in 0..3 {
                sum[i] += p[i] as u32;
            }
        }
    }
    let tint = ((sum[0] / 64) as u8, (sum[1] / 64) as u8, (sum[2] / 64) as u8);
    let px = pixels(SIDE)?;
    let out = InMemoryRandomAccessStream::new()?;
    let e = BitmapEncoder::CreateAsync(BitmapEncoder::PngEncoderId()?, &out)?.join()?;
    e.SetPixelData(BitmapPixelFormat::Rgba8, BitmapAlphaMode::Ignore, SIDE, SIDE, 96.0, 96.0, &px)?;
    e.FlushAsync()?.join()?;
    let size = out.Size()? as u32;
    let r = DataReader::CreateDataReader(&out.GetInputStreamAt(0)?)?;
    r.LoadAsync(size)?.join()?;
    let mut png = vec![0u8; size as usize];
    r.ReadBytes(&mut png)?;
    Ok((tint, png))
}
#[cfg(test)]
mod tests {
    #[test]
    fn cover_look_of_a_solid_png() {
        // A 2×2 PNG of rgb(32, 96, 160).
        let png: &[u8] = &[
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 0x08, 0x06, 0x00, 0x00, 0x00, 0x72, 0xB6, 0x0D,
            0x24, 0x00, 0x00, 0x00, 0x01, 0x73, 0x52, 0x47, 0x42, 0x00, 0xAE, 0xCE, 0x1C, 0xE9, 0x00, 0x00, 0x00, 0x04, 0x67, 0x41, 0x4D, 0x41, 0x00, 0x00, 0xB1, 0x8F, 0x0B, 0xFC, 0x61, 0x05, 0x00, 0x00,
            0x00, 0x09, 0x70, 0x48, 0x59, 0x73, 0x00, 0x00, 0x16, 0x25, 0x00, 0x00, 0x16, 0x25, 0x01, 0x49, 0x52, 0x24, 0xF0, 0x00, 0x00, 0x00, 0x11, 0x49, 0x44, 0x41, 0x54, 0x18, 0x57, 0x63, 0x50, 0x48,
            0x58, 0xF0, 0x1F, 0x84, 0x19, 0x60, 0x0C, 0x00, 0x46, 0xB4, 0x08, 0x7D, 0x7D, 0xFE, 0x2E, 0x62, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
        ];
        let (tint, small) = super::cover_look(png).unwrap();
        assert_eq!(tint, (32, 96, 160));
        assert!(small.starts_with(&[0x89, b'P', b'N', b'G']), "the small copy is a PNG");
    }
}