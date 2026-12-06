//! Neko Music, after design/windows-music: the nav on the left, the page, the 正在播放 / 歌詞 /
//! 待播清單 pane on the right and the transport bar along the bottom. The parts that move with the
//! song (time, lyrics) are their own components with their own clock, so the pages don't redraw.

use crate::api::{self, R, Session};
use crate::model::*;
use crate::model::Line; // not windows_reactor's
use crate::player::Player;
use crate::ui;
use std::collections::{HashMap, HashSet, VecDeque};
use std::rc::Rc;
use windows_reactor::*;

const PANE_W: f64 = 360.0;
/// Tiles or rows built per page until 顯示更多; also bounds the covers held in memory.
const LIMIT: usize = 120;
const COVER_BATCH: usize = 8;
const TICK_MS: u64 = 250;

#[derive(Clone, PartialEq)]
pub enum Route {
    Home,
    Radio,
    Albums,
    Album(String),
    Artists,
    Artist(String),
    Songs,
    Favorites,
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

/// Where a list being played comes from, resolved against the loaded library when played.
#[derive(Clone, PartialEq)]
pub enum Src {
    Album,
    Artist,
    Playlist,
    Songs,
    Favorites,
    Search,
    Queue,
    Mix(usize),
    Station(String),
    Genre(String),
}

/// The player, compared by identity so components that hold it only redraw for real changes.
#[derive(Clone)]
pub struct Shared(Rc<Player>);

impl PartialEq for Shared {
    fn eq(&self, o: &Self) -> bool {
        Rc::ptr_eq(&self.0, &o.0)
    }
}

pub type Props = (Session, Callback<()>);

pub struct Music {
    s: Session,
    logout: Callback<()>,
    player: Option<Shared>,
    route: Route,
    history: Vec<Route>,
    limit: usize,
    query: String,
    query_gen: u64,
    search: Vec<Track>,
    error: Option<String>,
    // library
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
    song_filter: String,
    album_filter: String,
    covers: HashMap<String, EncodedImage>,
    asked: HashSet<String>,
    pending: VecDeque<String>,
    fetching: bool,
    // playback
    queue: Vec<Track>,
    at: usize,
    playing: bool,
    volume: f64,
    shuffle: bool,
    repeat: Repeat,
    lyrics: Option<(String, Option<Rc<Lyrics>>)>, // track id, lyrics once loaded
    reading: Reading,
    pane: Option<Pane>,
    full: bool,
}

#[derive(Clone)]
pub enum Msg {
    Nav(Option<String>),
    Go(Route),
    Back,
    More,
    Query(String),
    RunQuery(u64),
    Searched(u64, R<Vec<Track>>),
    Albums(R<Vec<Album>>),
    Artists(R<Vec<Artist>>),
    Tracks(R<Vec<Track>>),
    Playlists(R<Vec<Playlist>>),
    Recent(R<Vec<Track>>),
    Top(R<Vec<Track>>),
    AlbumLoaded(String, R<AlbumDetail>),
    ArtistLoaded(String, R<ArtistDetail>),
    PlaylistLoaded(String, R<PlaylistDetail>),
    Covers(Vec<(String, Vec<u8>)>),
    SongFilter(Option<String>),
    AlbumFilter(Option<String>),
    Play(Src, usize, bool),
    RowMenu(String, Src, usize),
    Jump(usize),
    ClearQueue,
    Toggle,
    Next,
    Prev,
    Volume(f64),
    Shuffle,
    Repeat,
    Fav,
    FavDone(String, bool, R<()>),
    Clock(Ev),
    Lyrics(String, R<LyricsReply>),
    PaneTab(Option<String>),
    ShowPane(Pane),
    ClosePane,
    Reading,
    Full,
    Dismiss,
    Logout,
    Ignore,
}

impl Component for Music {
    type Input = Props;
    type Message = Msg;

    fn create(p: &Props, cx: &ComponentContext<Self>) -> Self {
        let (player, error) = match Player::new(p.0.clone()) {
            Ok(pl) => (Some(Shared(Rc::new(pl))), None),
            Err(e) => (None, Some(format!("無法啟動播放器：{e}"))),
        };
        let m = Music {
            s: p.0.clone(),
            logout: p.1.clone(),
            player,
            route: Route::Home,
            history: vec![],
            limit: LIMIT,
            query: String::new(),
            query_gen: 0,
            search: vec![],
            error,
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
            song_filter: "全部".into(),
            album_filter: "全部".into(),
            covers: HashMap::new(),
            asked: HashSet::new(),
            pending: VecDeque::new(),
            fetching: false,
            queue: vec![],
            at: 0,
            playing: false,
            volume: 1.0,
            shuffle: false,
            repeat: Repeat::Off,
            lyrics: None,
            reading: Reading::Hiragana,
            pane: Some(Pane::Now),
            full: false,
        };
        m.load_library(cx);
        m
    }

    fn input_changed(&mut self, p: &Props, _: &ComponentContext<Self>) {
        self.s = p.0.clone();
        self.logout = p.1.clone();
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        self.handle(msg, cx);
        self.want_visible(cx);
    }

    fn view(&self, _: &Props, cx: &mut ViewContext<Self>) -> View {
        let search = AutoSuggestBox::new()
            .width(480.0)
            .vertical_alignment(VerticalAlignment::Center)
            .placeholder_text("搜尋歌曲、專輯或演出者")
            .text(self.query.clone())
            .on_text_changed(cx.callback(Msg::Query));
        let title = TitleBar::new()
            .preferred_height(WindowTitleBarHeight::Tall)
            .title("Neko 音樂")
            .slots([SlotView::new(TitleBarSlot::Content, search)]);
        let body: View = if self.full {
            self.full_view(cx)
        } else {
            let pane: View = match self.pane {
                Some(p) => Border::new()
                    .grid_column(1)
                    .width(PANE_W)
                    .border_thickness(Thickness::new(1.0, 0.0, 0.0, 0.0))
                    .border_brush(ThemeBrush::CardStroke)
                    .content(self.pane_view(p, cx)),
                None => View::empty(),
            };
            Grid::new()
                .columns([GridLength::STAR, GridLength::Auto])
                .children((self.nav(cx), pane))
        };
        Grid::new()
            .rows([GridLength::Auto, GridLength::STAR, GridLength::Auto])
            .children((
                title,
                Border::new().grid_row(1).content(body),
                Border::new()
                    .grid_row(2)
                    .border_thickness(Thickness::new(0.0, 1.0, 0.0, 0.0))
                    .border_brush(ThemeBrush::CardStroke)
                    .content(self.transport(cx)),
            ))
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
        get(|s| Msg::Albums(s.get(api::paths::MUSIC_ALBUMS, &[])));
        get(|s| Msg::Artists(s.get(api::paths::MUSIC_ARTISTS, &[])));
        get(|s| Msg::Tracks(s.get(api::paths::MUSIC_TRACKS, &[]).map(distinct_songs)));
        get(|s| Msg::Playlists(s.get(api::paths::PLAYLISTS, &[])));
        get(|s| Msg::Recent(s.get(api::paths::MUSIC_TRACKS, &[("played", "recent")])));
        get(|s| Msg::Top(s.get(api::paths::MUSIC_TRACKS, &[("played", "top")])));
    }

    fn handle(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        let s = self.s.clone();
        match msg {
            Msg::Nav(Some(tag)) => {
                let r = match tag.as_str() {
                    "radio" => Route::Radio,
                    "albums" => Route::Albums,
                    "artists" => Route::Artists,
                    "songs" => Route::Songs,
                    "favorites" => Route::Favorites,
                    "playlists" => return,
                    t if t.starts_with("pl:") => Route::Playlist(t[3..].to_string()),
                    _ => Route::Home,
                };
                if r != self.route {
                    self.history.clear();
                    self.go(r, cx);
                }
            }
            Msg::Nav(None) | Msg::Ignore => {}
            Msg::Go(r) => {
                self.history.push(self.route.clone());
                self.go(r, cx);
            }
            Msg::Back => {
                if let Some(r) = self.history.pop() {
                    self.go(r, cx);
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
                    std::thread::sleep(std::time::Duration::from_millis(300)); // debounce typing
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
            Msg::Albums(r) => self.albums = self.ok(r).unwrap_or_default(),
            Msg::Artists(r) => self.artists = self.ok(r).unwrap_or_default(),
            Msg::Tracks(r) => {
                self.tracks = self.ok(r).unwrap_or_default();
                let today = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0) / 86400;
                // shortcut: the day turns at UTC midnight, not local; fine until someone notices 為你製作 changing at 08:00.
                self.mixes = daily_mixes(&self.tracks, &mut DailyShuffle(today));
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
                for (id, b) in list {
                    self.covers.insert(id, EncodedImage::new(b));
                }
                self.fetch_covers(cx);
            }
            Msg::SongFilter(f) => {
                self.song_filter = f.unwrap_or_else(|| "全部".into());
                self.limit = LIMIT;
            }
            Msg::AlbumFilter(f) => {
                self.album_filter = f.unwrap_or_else(|| "全部".into());
                self.limit = LIMIT;
            }
            Msg::Play(src, i, shuffle) => {
                let list = self.resolve(&src);
                if src == Src::Queue {
                    self.at = i.min(list.len().saturating_sub(1));
                } else {
                    self.start(list, i, shuffle || self.shuffle);
                }
                self.load_current(cx);
            }
            Msg::RowMenu(label, src, i) => {
                let Some(t) = self.resolve(&src).get(i).cloned() else { return };
                match label.as_str() {
                    "播放" => return self.handle(Msg::Play(src, i, false), cx),
                    "接著播放" => {
                        if self.queue.is_empty() {
                            self.queue = vec![t];
                            self.at = 0;
                            self.load_current(cx);
                        } else {
                            self.queue.insert(self.at + 1, t);
                        }
                    }
                    "加入待播清單" => {
                        self.queue.push(t);
                        if self.queue.len() == 1 {
                            self.at = 0;
                            self.load_current(cx);
                        }
                    }
                    "加入喜好項目" | "從喜好項目移除" => self.set_fav(&t, label == "加入喜好項目", cx),
                    "前往專輯" => self.handle(Msg::Go(Route::Album(t.album_id)), cx),
                    "前往演出者" => self.handle(Msg::Go(Route::Artist(t.artist_id)), cx),
                    _ => {}
                }
            }
            Msg::Jump(i) => {
                if i < self.queue.len() {
                    self.at = i;
                    self.load_current(cx);
                }
            }
            Msg::ClearQueue => {
                // Keep what's playing; drop everything after it.
                if let Some(t) = self.current().cloned() {
                    self.queue = vec![t];
                    self.at = 0;
                }
            }
            Msg::Toggle => {
                let Some(p) = &self.player else { return };
                if self.queue.is_empty() {
                    let list = if self.recent.is_empty() { self.tracks.clone() } else { self.recent.clone() };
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
                if self.shuffle && self.at + 1 < self.queue.len() {
                    let mut rest = self.queue.split_off(self.at + 1);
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
                    self.set_fav(&t, !t.fav, cx);
                }
            }
            Msg::FavDone(id, on, r) => {
                if let Err(e) = r {
                    self.error = Some(e);
                    self.mark_fav(&id, !on); // put it back
                }
            }
            Msg::Clock(ev) => match ev {
                Ev::Ended => {
                    if self.repeat == Repeat::One {
                        self.load_current(cx);
                    } else {
                        self.step(1, cx);
                    }
                }
                Ev::Next => self.step(1, cx),
                Ev::Prev => self.handle(Msg::Prev, cx),
                Ev::Playing(on) => self.playing = on,
                Ev::Failed(e) => {
                    let t = self.current().map(|t| t.title.clone()).unwrap_or_default();
                    self.error = Some(if e.is_empty() { format!("無法播放「{t}」：Windows 沒有這個格式的解碼器") } else { format!("無法播放「{t}」：{e}") });
                    self.playing = false;
                }
            },
            Msg::Lyrics(id, r) => {
                if self.lyrics.as_ref().is_some_and(|(i, _)| *i == id) {
                    let l = r.ok().and_then(|reply| {
                        let v = reply.versions();
                        let i = v.iter().position(|l| l.words && !l.lines.is_empty()).or_else(|| v.iter().position(|l| !l.lines.is_empty()))?;
                        v.into_iter().nth(i)
                    });
                    self.lyrics = Some((id, Some(Rc::new(l.unwrap_or_default()))));
                }
            }
            Msg::PaneTab(t) => {
                self.pane = Some(match t.as_deref() {
                    Some("歌詞") => Pane::Lyrics,
                    Some("待播清單") => Pane::Queue,
                    _ => Pane::Now,
                })
            }
            Msg::ShowPane(p) => {
                self.full = false;
                self.pane = if self.pane == Some(p) { None } else { Some(p) };
            }
            Msg::ClosePane => self.pane = None,
            Msg::Reading => {
                self.reading = match self.reading {
                    Reading::Hiragana => Reading::Katakana,
                    Reading::Katakana => Reading::Off,
                    Reading::Off => Reading::Hiragana,
                }
            }
            Msg::Full => self.full = !self.full,
            Msg::Dismiss => self.error = None,
            Msg::Logout => {
                if let Some(p) = &self.player {
                    p.0.pause();
                }
                let _ = self.logout.call(());
            }
        }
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
                cx.spawn_background(move |_| Msg::AlbumLoaded(id.clone(), s.get(&api::paths::music_album(&id), &[])));
            }
            Route::Artist(id) if self.artist.as_ref().is_none_or(|a| a.artist.id != *id) => {
                self.artist = None;
                let id = id.clone();
                cx.spawn_background(move |_| Msg::ArtistLoaded(id.clone(), s.get(&api::paths::music_artist(&id), &[])));
            }
            Route::Playlist(id) => {
                let id = id.clone();
                cx.spawn_background(move |_| Msg::PlaylistLoaded(id.clone(), s.get(&api::paths::playlist(&id), &[])));
            }
            Route::Home => {
                cx.spawn_background(move |_| Msg::Recent(s.get(api::paths::MUSIC_TRACKS, &[("played", "recent")])));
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
    }

    fn step(&mut self, d: isize, cx: &ComponentContext<Self>) {
        let n = self.queue.len() as isize;
        if n == 0 {
            return;
        }
        let mut i = self.at as isize + d;
        if i >= n {
            if self.repeat == Repeat::Off {
                self.playing = false;
                if let Some(p) = &self.player {
                    p.0.pause();
                    p.0.seek(0.0);
                }
                return;
            }
            i = 0;
        }
        self.at = i.clamp(0, n - 1) as usize;
        self.load_current(cx);
    }

    fn load_current(&mut self, cx: &ComponentContext<Self>) {
        let Some(t) = self.current().cloned() else { return };
        if let Some(p) = &self.player {
            p.0.set_volume(self.volume);
            p.0.load(&t.id, &t.title, &t.artist, &t.album);
            self.playing = true;
        }
        self.error = None;
        let s = self.s.clone();
        let id = t.id.clone();
        cx.spawn_background(move |_| {
            let _ = s.send("POST", &api::paths::music_play(&id), &[], None); // counts toward 最近播放 / 最常播放
            Msg::Ignore
        });
        if self.lyrics.as_ref().is_none_or(|(i, _)| *i != t.id) {
            self.lyrics = Some((t.id.clone(), None));
            let (s, id) = (self.s.clone(), t.id.clone());
            cx.spawn_background(move |_| Msg::Lyrics(id.clone(), s.get(&api::paths::music_lyrics(&id), &[("kana", "1")])));
        }
    }

    fn set_fav(&mut self, t: &Track, on: bool, cx: &ComponentContext<Self>) {
        self.mark_fav(&t.id, on);
        let (s, id) = (self.s.clone(), t.id.clone());
        cx.spawn_background(move |_| {
            let r = if on {
                s.send("PUT", &api::paths::music_favorite_put(&id), &[], None)
            } else {
                s.send("DELETE", &api::paths::music_favorite_delete(&id), &[], None)
            };
            Msg::FavDone(id.clone(), on, r)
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
            Src::Songs => self.song_list(),
            Src::Favorites => self.tracks.iter().filter(|t| t.fav).cloned().collect(),
            Src::Search => self.search.clone(),
            Src::Queue => self.queue.clone(),
            Src::Mix(i) => self.mixes.get(*i).map(|m| m.tracks.clone()).unwrap_or_default(),
            Src::Station(id) => artist_station(id, &self.tracks),
            Src::Genre(g) => self.tracks.iter().filter(|t| t.genre.trim().to_lowercase() == *g).cloned().collect(),
        }
    }

    fn artist_tracks(&self) -> Vec<Track> {
        let Some(a) = &self.artist else { return vec![] };
        let mut v: Vec<Track> = self.tracks.iter().filter(|t| t.artist_id == a.artist.id).cloned().collect();
        v.sort_by(|x, y| (y.plays(), &x.album, x.disc, x.track).cmp(&(x.plays(), &y.album, y.disc, y.track)));
        v
    }

    fn song_list(&self) -> Vec<Track> {
        match self.song_filter.as_str() {
            "高解析度與無損" => self.tracks.iter().filter(|t| is_lossless(&t.codec)).cloned().collect(),
            "最近播放" => self.recent.clone(),
            "最常播放" => self.top.clone(),
            _ => self.tracks.clone(),
        }
    }

    fn shown_albums(&self) -> Vec<&Album> {
        self.albums
            .iter()
            .filter(|a| match self.album_filter.as_str() {
                "高解析度" => is_hires(&a.codec, a.bit_depth, a.sample_rate),
                "無損" => is_lossless(&a.codec),
                _ => true,
            })
            .collect()
    }

    /// Asks for the covers the current screen shows.
    fn want_visible(&mut self, cx: &ComponentContext<Self>) {
        let mut ids: Vec<String> = vec![];
        let n = self.limit;
        let tracks = |v: &[Track], ids: &mut Vec<String>| ids.extend(v.iter().take(n).filter_map(|t| t.cover_id().map(String::from)));
        if let Some(c) = self.current().and_then(|t| t.cover_id()) {
            ids.push(c.to_string());
        }
        match &self.route {
            Route::Home => {
                tracks(&unique_albums(&self.recent).into_iter().take(6).collect::<Vec<_>>(), &mut ids);
                ids.extend(self.recently_added().iter().filter_map(|a| a.cover_id.clone()));
                for m in &self.mixes {
                    tracks(&m.tracks[..m.tracks.len().min(1)], &mut ids);
                }
            }
            Route::Albums => ids.extend(self.shown_albums().iter().take(n).filter_map(|a| a.cover_id.clone())),
            Route::Album(_) => ids.extend(self.album.as_ref().and_then(|a| a.album.cover_id.clone())),
            Route::Artists => ids.extend(self.artists.iter().take(n).filter_map(|a| a.cover_id.clone())),
            Route::Radio => ids.extend(self.stations().iter().filter_map(|a| a.cover_id.clone())),
            Route::Artist(_) => {
                if let Some(a) = &self.artist {
                    ids.extend(a.artist.cover_id.clone());
                    ids.extend(a.albums.iter().filter_map(|a| a.cover_id.clone()));
                }
            }
            Route::Songs => tracks(&self.song_list(), &mut ids),
            Route::Favorites => tracks(&self.resolve(&Src::Favorites), &mut ids),
            Route::Playlist(_) => {
                if let Some(p) = &self.playlist {
                    tracks(&p.tracks, &mut ids);
                }
            }
            Route::Search => {
                tracks(&self.search, &mut ids);
                ids.extend(self.found_albums().iter().filter_map(|a| a.cover_id.clone()));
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
            Msg::Covers(batch.into_iter().filter_map(|id| s.bytes(&api::paths::music_cover(&id)).ok().map(|b| (id, b))).collect())
        });
    }

    fn recently_added(&self) -> Vec<&Album> {
        let mut v: Vec<&Album> = self.albums.iter().collect();
        v.sort_by(|a, b| b.added_at.cmp(&a.added_at));
        v.truncate(12);
        v
    }

    /// 演出者電台: the most played artists, else the first ones.
    fn stations(&self) -> Vec<&Artist> {
        let plays = artist_plays(&self.tracks);
        let mut v: Vec<&Artist> = self.artists.iter().collect();
        v.sort_by_key(|a| std::cmp::Reverse(plays.get(&a.id).copied().unwrap_or(0)));
        v.truncate(8);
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
        v.truncate(8);
        v
    }

    fn found_albums(&self) -> Vec<&Album> {
        let q = self.query.trim().to_lowercase();
        self.albums.iter().filter(|a| a.title.to_lowercase().contains(&q) || a.artist.to_lowercase().contains(&q)).take(12).collect()
    }

    fn found_artists(&self) -> Vec<&Artist> {
        let q = self.query.trim().to_lowercase();
        self.artists.iter().filter(|a| a.name.to_lowercase().contains(&q)).take(12).collect()
    }
}

fn rng() -> DailyShuffle {
    DailyShuffle(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(1))
}

fn mmss(secs: f64) -> String {
    let s = secs.max(0.0) as i64;
    format!("{}:{:02}", s / 60, s % 60)
}

/// 無損 / 高解析度無損 / 標準音質, as the transport's quality button says it.
fn quality(t: &Track) -> &'static str {
    if is_hires(&t.codec, t.bit_depth, t.sample_rate) {
        "高解析度無損"
    } else if is_lossless(&t.codec) {
        "無損"
    } else {
        "標準音質"
    }
}

fn icon(glyph: &str) -> FontIcon {
    FontIcon::new().glyph(glyph.to_string())
}

fn dim(text: impl Into<String>) -> TextBlock {
    TextBlock::new().text(text.into()).opacity(0.7).text_trimming(TextTrimming::CharacterEllipsis)
}

fn h1(text: impl Into<String>) -> TextBlock {
    TextBlock::new().text(text.into()).font_size(28.0).font_weight(FontWeight::SEMI_BOLD).text_trimming(TextTrimming::CharacterEllipsis)
}

fn h2(text: impl Into<String>) -> View {
    TextBlock::new().text(text.into()).font_size(20.0).font_weight(FontWeight::SEMI_BOLD).margin(Thickness::new(0.0, 24.0, 0.0, 8.0)).into()
}

fn badge(text: String) -> View {
    Border::new()
        .corner_radius(CornerRadius::uniform(4.0))
        .border_thickness(Thickness::uniform(1.0))
        .border_brush(ThemeBrush::CardStroke)
        .padding(Thickness::xy(5.0, 1.0))
        .horizontal_alignment(HorizontalAlignment::Left)
        .vertical_alignment(VerticalAlignment::Center)
        .content(TextBlock::new().text(text).font_size(11.0).opacity(0.8))
}

/// A tile's button: no chrome until hovered, content edge to edge.
fn tile_button() -> Button {
    Button::new()
        .style(ButtonStyle::Subtle)
        .resource_overrides(ResourceOverrides::new().set("ButtonPadding", Thickness::uniform(6.0)))
        .horizontal_content_alignment(HorizontalAlignment::Stretch)
        .vertical_content_alignment(VerticalAlignment::Top)
}

const MIX_TINTS: [(&str, Color); 4] = [
    ("pink", Color::rgb(0xb4, 0x3b, 0x6e)),
    ("orange", Color::rgb(0xb8, 0x5a, 0x1c)),
    ("teal", Color::rgb(0x1f, 0x7a, 0x78)),
    ("green", Color::rgb(0x3d, 0x7a, 0x2e)),
];

// ---------------- views ----------------

impl Music {
    fn cover(&self, id: Option<&str>, size: f64, radius: f64) -> View {
        let inner: View = match id.and_then(|c| self.covers.get(c)) {
            Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).into(),
            None => icon("\u{E8D6}").opacity(0.35).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center).into(),
        };
        Border::new()
            .width(size)
            .height(size)
            .corner_radius(CornerRadius::uniform(radius))
            .background(ThemeBrush::CardBackground)
            .border_thickness(Thickness::uniform(1.0))
            .border_brush(ThemeBrush::CardStroke)
            .content(inner)
    }

    fn nav(&self, cx: &ViewContext<Self>) -> View {
        let tag = match &self.route {
            Route::Home | Route::Search => "home".to_string(),
            Route::Radio => "radio".into(),
            Route::Albums | Route::Album(_) => "albums".into(),
            Route::Artists | Route::Artist(_) => "artists".into(),
            Route::Songs => "songs".into(),
            Route::Favorites => "favorites".into(),
            Route::Playlist(id) => format!("pl:{id}"),
        };
        let item = |t: &str, label: &str, glyph: &str| -> KeyedView {
            KeyedView::new(
                t.to_string(),
                NavigationViewItem::new().tag(t).is_selected(tag == t).slots([
                    SlotView::new(NavigationViewItemSlot::Content, label.to_string()),
                    SlotView::new(NavigationViewItemSlot::Icon, icon(glyph)),
                ]),
            )
        };
        let lists: Vec<KeyedView> = self
            .playlists
            .iter()
            .map(|p| {
                let t = format!("pl:{}", p.id);
                KeyedView::new(t.clone(), NavigationViewItem::new().tag(t.clone()).is_selected(tag == t).slots([SlotView::new(NavigationViewItemSlot::Content, p.name.clone())]))
            })
            .collect();
        let lists_root = KeyedView::new(
            "playlists",
            NavigationViewItem::new().tag("playlists").selects_on_invoked(false).is_expanded(true).slots([
                SlotView::new(NavigationViewItemSlot::Content, "播放清單".to_string()),
                SlotView::new(NavigationViewItemSlot::Icon, icon("\u{E90B}")),
                SlotView::collection(NavigationViewItemSlot::MenuItems, lists),
            ]),
        );
        let footer = StackPanel::new().spacing(6.0).margin(Thickness::new(ui::INSET, 8.0, ui::INSET, ui::INSET)).children((
            TextBlock::new().text(format!("{} · {}", self.s.username, self.s.server.trim_start_matches("http://"))).text_trimming(TextTrimming::CharacterEllipsis).opacity(0.8),
            View::component::<crate::updates::UpdateButton>(self.s.clone()),
            Button::new().style(ButtonStyle::Subtle).on_click(cx.message(Msg::Logout)).content("登出"),
        ));
        NavigationView::new()
            .pane_display_mode(NavigationViewPaneDisplayMode::Left)
            .is_settings_visible(false)
            .is_back_button_visible(NavigationViewBackButtonVisible::Collapsed)
            .is_pane_toggle_button_visible(false)
            .open_pane_length(240.0)
            .on_selected_tag_changed(cx.callback(Msg::Nav))
            .slots([
                SlotView::collection(
                    NavigationViewSlot::MenuItems,
                    [
                        item("home", "首頁", "\u{E80F}"),
                        item("radio", "電台", "\u{EC05}"),
                        item("albums", "專輯", "\u{E93C}"),
                        item("artists", "演出者", "\u{E77B}"),
                        item("songs", "歌曲", "\u{EC4F}"),
                        item("favorites", "喜好項目", "\u{EB51}"),
                        lists_root,
                    ],
                ),
                SlotView::new(NavigationViewSlot::PaneFooter, footer),
                SlotView::new(NavigationViewSlot::Content, self.page(cx)),
            ])
    }

    fn page(&self, cx: &ViewContext<Self>) -> View {
        let notice = InfoBar::new()
            .is_open(self.error.is_some())
            .severity(InfoBarSeverity::Error)
            .title("出了點問題")
            .message(self.error.clone().unwrap_or_default())
            .on_closed(cx.message(Msg::Dismiss));
        let back: View = if self.history.is_empty() {
            View::empty()
        } else {
            Button::new()
                .style(ButtonStyle::Subtle)
                .automation_name("返回")
                .on_click(cx.message(Msg::Back))
                .content(SymbolIcon::new().symbol(Symbol::Back))
                .tooltip("返回")
        };
        let body = match &self.route {
            Route::Home => self.home(cx),
            Route::Radio => self.radio(cx),
            Route::Albums => self.albums_page(cx),
            Route::Album(_) => self.album_page(cx),
            Route::Artists => self.artists_page(cx),
            Route::Artist(_) => self.artist_page(cx),
            Route::Songs => self.songs_page(cx),
            Route::Favorites => {
                let favs = self.resolve(&Src::Favorites);
                let sub = if favs.is_empty() { "在歌曲上按右鍵，選「加入喜好項目」。".to_string() } else { format!("{} 首歌", favs.len()) };
                StackPanel::new().children((h1("喜好項目"), dim(sub).margin(Thickness::new(0.0, 4.0, 0.0, 12.0)), self.rows(&favs, Src::Favorites, true, cx))).into()
            }
            Route::Playlist(_) => self.playlist_page(cx),
            Route::Search => self.search_page(cx),
        };
        ScrollViewer::new().content(
            StackPanel::new()
                .margin(Thickness::new(ui::EDGE, 12.0, ui::EDGE, ui::BOTTOM))
                .children((Border::new().horizontal_alignment(HorizontalAlignment::Left).margin(Thickness::new(-8.0, 0.0, 0.0, 4.0)).content(back), notice, body)),
        )
    }

    fn more(&self, total: usize, cx: &ViewContext<Self>) -> View {
        if total <= self.limit {
            return View::empty();
        }
        Button::new().margin(Thickness::new(0.0, 12.0, 0.0, 0.0)).on_click(cx.message(Msg::More)).content(format!("顯示更多（還有 {} 項）", total - self.limit)).into()
    }

    fn album_tile(&self, a: &Album, cx: &ViewContext<Self>) -> KeyedView {
        let mut meta = vec![dim(if a.artist.is_empty() { "未知演出者".to_string() } else { a.artist.clone() }).into()];
        if is_hires(&a.codec, a.bit_depth, a.sample_rate) {
            meta.push(badge("Hi-Res".into()));
        }
        let card = tile_button()
            .width(196.0)
            .automation_name(format!("{}，{}", a.title, a.artist))
            .on_click(cx.message(Msg::Go(Route::Album(a.id.clone()))))
            .content(StackPanel::new().spacing(4.0).children((
                self.cover(a.cover_id.as_deref(), 182.0, 8.0),
                TextBlock::new().text(a.title.clone()).font_weight(FontWeight::SEMI_BOLD).text_trimming(TextTrimming::CharacterEllipsis).margin(Thickness::new(0.0, 4.0, 0.0, 0.0)),
                StackPanel::new().spacing(2.0).keyed_children(meta.into_iter().enumerate().map(|(i, v)| KeyedView::new(i.to_string(), v))),
            )));
        KeyedView::new(a.id.clone(), card)
    }

    fn artist_tile(&self, a: &Artist, sub: String, play: Option<Msg>, cx: &ViewContext<Self>) -> KeyedView {
        let msg = play.unwrap_or_else(|| Msg::Go(Route::Artist(a.id.clone())));
        let card = tile_button()
            .width(196.0)
            .automation_name(a.name.clone())
            .on_click(cx.message(msg))
            .content(StackPanel::new().spacing(4.0).children((
                Border::new().horizontal_alignment(HorizontalAlignment::Center).content(self.cover(a.cover_id.as_deref(), 164.0, 82.0)),
                TextBlock::new().text(a.name.clone()).font_weight(FontWeight::SEMI_BOLD).text_trimming(TextTrimming::CharacterEllipsis).horizontal_alignment(HorizontalAlignment::Center).margin(Thickness::new(0.0, 6.0, 0.0, 0.0)),
                dim(sub).horizontal_alignment(HorizontalAlignment::Center),
            )));
        KeyedView::new(a.id.clone(), card)
    }

    fn grid(tiles: Vec<KeyedView>, h: f64) -> View {
        VariableSizedWrapGrid::new()
            .orientation(Orientation::Horizontal)
            .item_width(208.0)
            .item_height(h)
            .margin(Thickness::new(-12.0, 0.0, 0.0, 0.0)) // the buttons' own padding, so covers sit on the page edge
            .keyed_children(tiles)
    }

    fn mix_card(&self, key: String, kind: &str, name: &str, sub: &str, tint: Color, cover: Option<&str>, msg: Msg, cx: &ViewContext<Self>) -> KeyedView {
        let card = Button::new()
            .style(ButtonStyle::Subtle)
            .width(196.0)
            .height(232.0)
            .resource_overrides(ResourceOverrides::new().set("ButtonPadding", Thickness::uniform(0.0)))
            .horizontal_content_alignment(HorizontalAlignment::Stretch)
            .vertical_content_alignment(VerticalAlignment::Stretch)
            .automation_name(format!("{kind} {name}"))
            .on_click(cx.message(msg))
            .content(
                Border::new().margin(Thickness::new(-11.0, -5.0, -11.0, -6.0)).corner_radius(CornerRadius::uniform(8.0)).background(tint).content(
                    Grid::new().rows([GridLength::STAR, GridLength::Auto]).children((
                        Border::new().opacity(0.55).content(self.cover(cover, 196.0, 8.0)),
                        Border::new().grid_row(1).padding(Thickness::uniform(12.0)).content(StackPanel::new().children((
                            TextBlock::new().text(kind.to_string()).font_size(12.0).foreground(Color::rgb(255, 255, 255)).opacity(0.85),
                            TextBlock::new().text(name.to_string()).font_size(20.0).font_weight(FontWeight::SEMI_BOLD).foreground(Color::rgb(255, 255, 255)).text_trimming(TextTrimming::CharacterEllipsis),
                            TextBlock::new().text(sub.to_string()).font_size(12.0).foreground(Color::rgb(255, 255, 255)).opacity(0.85).text_trimming(TextTrimming::CharacterEllipsis),
                        ))),
                    )),
                ),
            );
        KeyedView::new(key, card)
    }

    fn home(&self, cx: &ViewContext<Self>) -> View {
        let mut parts: Vec<KeyedView> = vec![KeyedView::new("h", h1("首頁"))];
        if self.tracks.is_empty() && self.albums.is_empty() {
            parts.push(KeyedView::new("empty", dim("正在載入音樂庫…").margin(Thickness::new(0.0, 12.0, 0.0, 0.0))));
        }
        let resume: Vec<KeyedView> = unique_albums(&self.recent)
            .into_iter()
            .take(6)
            .map(|t| {
                let a = Album { id: t.album_id.clone(), title: t.album.clone(), artist: if t.album_artist.is_empty() { t.artist.clone() } else { t.album_artist.clone() }, cover_id: t.cover_id().map(String::from), codec: t.codec.clone(), bit_depth: t.bit_depth, sample_rate: t.sample_rate, ..Default::default() };
                self.album_tile(&a, cx)
            })
            .collect();
        if !resume.is_empty() {
            parts.push(KeyedView::new("rh", h2("最近播放")));
            parts.push(KeyedView::new("r", Self::grid(resume, 262.0)));
        }
        let mixes: Vec<KeyedView> = self
            .mixes
            .iter()
            .enumerate()
            .map(|(i, m)| {
                let tint = MIX_TINTS.iter().find(|(k, _)| *k == m.tint).map(|(_, c)| *c).unwrap_or(MIX_TINTS[0].1);
                self.mix_card(format!("m{i}"), &m.kind, &m.name, &m.subtitle, tint, m.tracks.first().and_then(|t| t.cover_id()), Msg::Play(Src::Mix(i), 0, false), cx)
            })
            .collect();
        if !mixes.is_empty() {
            parts.push(KeyedView::new("mh", h2("為你製作")));
            parts.push(KeyedView::new("m", Self::grid(mixes, 244.0)));
        }
        let added: Vec<KeyedView> = self.recently_added().into_iter().map(|a| self.album_tile(a, cx)).collect();
        if !added.is_empty() {
            parts.push(KeyedView::new("ah", h2("最近加入")));
            parts.push(KeyedView::new("a", Self::grid(added, 262.0)));
        }
        StackPanel::new().keyed_children(parts).into()
    }

    fn radio(&self, cx: &ViewContext<Self>) -> View {
        let plays = artist_plays(&self.tracks);
        let stations: Vec<KeyedView> = self
            .stations()
            .into_iter()
            .map(|a| {
                let n = plays.get(&a.id).copied().unwrap_or(0);
                let sub = if n > 0 { format!("聽過 {n} 次") } else { format!("{} 首歌", a.tracks) };
                self.artist_tile(a, sub, Some(Msg::Play(Src::Station(a.id.clone()), 0, true)), cx)
            })
            .collect();
        let genres: Vec<KeyedView> = self
            .genres()
            .into_iter()
            .enumerate()
            .map(|(i, (g, n))| {
                let cover = self.tracks.iter().find(|t| t.genre.trim().to_lowercase() == g).and_then(|t| t.cover_id());
                self.mix_card(format!("g-{g}"), "曲風電台", &g, &format!("{n} 首歌"), MIX_TINTS[i % 4].1, cover, Msg::Play(Src::Genre(g.clone()), 0, true), cx)
            })
            .collect();
        let mut parts = vec![KeyedView::new("h", h1("電台")), KeyedView::new("s", dim("從你的音樂庫隨機排出的不間斷播放。").margin(Thickness::new(0.0, 4.0, 0.0, 0.0)))];
        if !stations.is_empty() {
            parts.push(KeyedView::new("ah", h2("演出者電台")));
            parts.push(KeyedView::new("a", Self::grid(stations, 250.0)));
        }
        if !genres.is_empty() {
            parts.push(KeyedView::new("gh", h2("曲風電台")));
            parts.push(KeyedView::new("g", Self::grid(genres, 244.0)));
        }
        StackPanel::new().keyed_children(parts).into()
    }

    fn albums_page(&self, cx: &ViewContext<Self>) -> View {
        let list = self.shown_albums();
        let tiles: Vec<KeyedView> = list.iter().take(self.limit).map(|a| self.album_tile(a, cx)).collect();
        let filters = SelectorBar::new().on_selected_text_changed(cx.callback(Msg::AlbumFilter)).slots([SlotView::collection(
            SelectorBarSlot::Items,
            ["全部", "高解析度", "無損"].map(|f| KeyedView::new(f, SelectorBarItem::new().text(f).is_selected(self.album_filter == f))),
        )]);
        StackPanel::new()
            .children((
                h1("專輯"),
                Border::new().margin(Thickness::new(-12.0, 8.0, 0.0, 12.0)).content(filters),
                Self::grid(tiles, 262.0),
                self.more(list.len(), cx),
            ))
            .into()
    }

    fn album_page(&self, cx: &ViewContext<Self>) -> View {
        let Some(d) = &self.album else {
            return ProgressRing::new().is_indeterminate(true).width(40.0).height(40.0).horizontal_alignment(HorizontalAlignment::Left).into();
        };
        let a = &d.album;
        let mut meta = vec![];
        if a.year > 0 {
            meta.push(a.year.to_string());
        }
        meta.push(format!("{} 首歌", d.tracks.len()));
        meta.push(total_length(d.tracks.iter().map(|t| t.duration_ms).sum()));
        let spec = d.tracks.first().map(|t| format_badge(&t.codec, t.bit_depth, t.sample_rate)).unwrap_or_default();
        let info = StackPanel::new().spacing(6.0).vertical_alignment(VerticalAlignment::Bottom).grid_column(1).margin(Thickness::new(24.0, 0.0, 0.0, 0.0)).children((
            dim("專輯").font_size(12.0),
            TextBlock::new().text(a.title.clone()).font_size(32.0).font_weight(FontWeight::BOLD).text_wrapping(TextWrapping::Wrap).max_lines(2),
            HyperlinkButton::new().margin(Thickness::new(-11.0, 0.0, 0.0, 0.0)).on_click(cx.message(Msg::Go(Route::Artist(a.artist_id.clone())))).content(a.artist.clone()),
            dim(meta.join(" · ")),
            badge(spec),
            StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).margin(Thickness::new(0.0, 8.0, 0.0, 0.0)).children((
                Button::new().style(ButtonStyle::Accent).on_click(cx.message(Msg::Play(Src::Album, 0, false))).content(StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((SymbolIcon::new().symbol(Symbol::Play), TextBlock::new().text("播放")))),
                Button::new().on_click(cx.message(Msg::Play(Src::Album, 0, true))).content(StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((SymbolIcon::new().symbol(Symbol::Shuffle), TextBlock::new().text("隨機播放")))),
            )),
        ));
        let head = Grid::new().columns([GridLength::Auto, GridLength::STAR]).margin(Thickness::new(0.0, 0.0, 0.0, 20.0)).children((self.cover(a.cover_id.as_deref(), 220.0, 8.0), info));
        let released = release_date(&a.released).map(|r| format!("發行日期：{r}")).unwrap_or_default();
        StackPanel::new().children((head, self.rows(&d.tracks, Src::Album, false, cx), dim(released).margin(Thickness::new(0.0, 16.0, 0.0, 0.0)))).into()
    }

    fn artists_page(&self, cx: &ViewContext<Self>) -> View {
        let tiles: Vec<KeyedView> = self.artists.iter().take(self.limit).map(|a| self.artist_tile(a, format!("{} 張專輯", a.albums), None, cx)).collect();
        StackPanel::new().children((h1("演出者"), dim(format!("{} 位演出者", self.artists.len())).margin(Thickness::new(0.0, 4.0, 0.0, 12.0)), Self::grid(tiles, 250.0), self.more(self.artists.len(), cx))).into()
    }

    fn artist_page(&self, cx: &ViewContext<Self>) -> View {
        let Some(d) = &self.artist else {
            return ProgressRing::new().is_indeterminate(true).width(40.0).height(40.0).horizontal_alignment(HorizontalAlignment::Left).into();
        };
        let a = &d.artist;
        let songs = self.artist_tracks();
        let info = StackPanel::new().spacing(6.0).vertical_alignment(VerticalAlignment::Center).grid_column(1).margin(Thickness::new(24.0, 0.0, 0.0, 0.0)).children((
            dim("演出者").font_size(12.0),
            TextBlock::new().text(a.name.clone()).font_size(32.0).font_weight(FontWeight::BOLD).text_trimming(TextTrimming::CharacterEllipsis),
            dim(format!("{} 張專輯 · {} 首歌", d.albums.len(), a.tracks)),
            StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).margin(Thickness::new(0.0, 8.0, 0.0, 0.0)).children((
                Button::new().style(ButtonStyle::Accent).on_click(cx.message(Msg::Play(Src::Artist, 0, true))).content(StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((SymbolIcon::new().symbol(Symbol::Shuffle), TextBlock::new().text("隨機播放")))),
                Button::new().on_click(cx.message(Msg::Play(Src::Station(a.id.clone()), 0, true))).content(StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((icon("\u{EC05}"), TextBlock::new().text("演出者電台")))),
            )),
        ));
        let head = Grid::new().columns([GridLength::Auto, GridLength::STAR]).children((self.cover(a.cover_id.as_deref(), 180.0, 90.0), info));
        let top: Vec<Track> = songs.into_iter().take(5).collect();
        let albums: Vec<KeyedView> = d.albums.iter().map(|al| self.album_tile(al, cx)).collect();
        StackPanel::new().children((head, h2("熱門歌曲"), self.rows(&top, Src::Artist, true, cx), h2("專輯"), Self::grid(albums, 262.0))).into()
    }

    fn songs_page(&self, cx: &ViewContext<Self>) -> View {
        let list = self.song_list();
        let filters = SelectorBar::new().on_selected_text_changed(cx.callback(Msg::SongFilter)).slots([SlotView::collection(
            SelectorBarSlot::Items,
            ["全部", "高解析度與無損", "最近播放", "最常播放"].map(|f| KeyedView::new(f, SelectorBarItem::new().text(f).is_selected(self.song_filter == f))),
        )]);
        StackPanel::new()
            .children((
                Grid::new().columns([GridLength::STAR, GridLength::Auto]).children((
                    h1("歌曲"),
                    Button::new().grid_column(1).vertical_alignment(VerticalAlignment::Center).is_enabled(!list.is_empty()).on_click(cx.message(Msg::Play(Src::Songs, 0, true))).content(StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((SymbolIcon::new().symbol(Symbol::Shuffle), TextBlock::new().text("隨機播放")))),
                )),
                Border::new().margin(Thickness::new(-12.0, 8.0, 0.0, 12.0)).content(filters),
                self.rows(&list, Src::Songs, true, cx),
            ))
            .into()
    }

    fn playlist_page(&self, cx: &ViewContext<Self>) -> View {
        let Some(d) = &self.playlist else {
            return ProgressRing::new().is_indeterminate(true).width(40.0).height(40.0).horizontal_alignment(HorizontalAlignment::Left).into();
        };
        let len = total_length(d.tracks.iter().map(|t| t.duration_ms).sum());
        StackPanel::new()
            .children((
                dim("播放清單").font_size(12.0),
                h1(d.playlist.name.clone()),
                dim(format!("{} 首歌 · {len}", d.tracks.len())).margin(Thickness::new(0.0, 4.0, 0.0, 0.0)),
                StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).margin(Thickness::new(0.0, 12.0, 0.0, 16.0)).children((
                    Button::new().style(ButtonStyle::Accent).is_enabled(!d.tracks.is_empty()).on_click(cx.message(Msg::Play(Src::Playlist, 0, false))).content(StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((SymbolIcon::new().symbol(Symbol::Play), TextBlock::new().text("播放")))),
                    Button::new().is_enabled(!d.tracks.is_empty()).on_click(cx.message(Msg::Play(Src::Playlist, 0, true))).content(StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((SymbolIcon::new().symbol(Symbol::Shuffle), TextBlock::new().text("隨機播放")))),
                )),
                self.rows(&d.tracks, Src::Playlist, true, cx),
            ))
            .into()
    }

    fn search_page(&self, cx: &ViewContext<Self>) -> View {
        let albums: Vec<KeyedView> = self.found_albums().into_iter().map(|a| self.album_tile(a, cx)).collect();
        let artists: Vec<KeyedView> = self.found_artists().into_iter().map(|a| self.artist_tile(a, format!("{} 張專輯", a.albums), None, cx)).collect();
        let mut parts = vec![KeyedView::new("h", h1(format!("搜尋「{}」", self.query.trim())))];
        if self.search.is_empty() && albums.is_empty() && artists.is_empty() {
            parts.push(KeyedView::new("none", dim("沒有找到符合的歌曲、專輯或演出者。").margin(Thickness::new(0.0, 12.0, 0.0, 0.0))));
        }
        if !self.search.is_empty() {
            parts.push(KeyedView::new("sh", h2("歌曲")));
            parts.push(KeyedView::new("s", self.rows(&self.search, Src::Search, true, cx)));
        }
        if !albums.is_empty() {
            parts.push(KeyedView::new("ah", h2("專輯")));
            parts.push(KeyedView::new("a", Self::grid(albums, 262.0)));
        }
        if !artists.is_empty() {
            parts.push(KeyedView::new("rh", h2("演出者")));
            parts.push(KeyedView::new("r", Self::grid(artists, 250.0)));
        }
        StackPanel::new().keyed_children(parts).into()
    }

    /// A song list: click plays from that song, right-click for 接著播放 and the rest.
    fn rows(&self, list: &[Track], src: Src, with_cover: bool, cx: &ViewContext<Self>) -> View {
        let now = self.current().map(|t| t.id.as_str());
        let mut rows: Vec<KeyedView> = list
            .iter()
            .take(self.limit)
            .enumerate()
            .map(|(i, t)| {
                let on = now == Some(t.id.as_str());
                let lead: View = if with_cover {
                    self.cover(t.cover_id(), 40.0, 4.0)
                } else if on {
                    TextBlock::new().text("♪").font_size(16.0).foreground(ThemeBrush::AccentText).into()
                } else {
                    dim(if t.track > 0 { t.track.to_string() } else { (i + 1).to_string() }).into()
                };
                let mut title = TextBlock::new().text(t.title.clone()).text_trimming(TextTrimming::CharacterEllipsis);
                if on {
                    title = title.foreground(ThemeBrush::AccentText).font_weight(FontWeight::SEMI_BOLD);
                }
                let fav: View = if t.fav { icon("\u{EB52}").opacity(0.8).into() } else { View::empty() };
                let row = Grid::new()
                    .columns([GridLength::Pixel(52.0), GridLength::STAR, GridLength::Pixel(240.0), GridLength::Pixel(120.0), GridLength::Pixel(28.0), GridLength::Pixel(52.0)])
                    .margin(Thickness::new(-3.0, 1.0, -3.0, 0.0))
                    .children((
                        Border::new().vertical_alignment(VerticalAlignment::Center).content(lead),
                        StackPanel::new().grid_column(1).vertical_alignment(VerticalAlignment::Center).children((title, dim(t.artist.clone()).font_size(12.0))),
                        dim(t.album.clone()).grid_column(2).vertical_alignment(VerticalAlignment::Center).margin(Thickness::new(12.0, 0.0, 12.0, 0.0)),
                        Border::new().grid_column(3).content(if is_lossless(&t.codec) { badge(format_badge(&t.codec, t.bit_depth, t.sample_rate)) } else { View::empty() }),
                        Border::new().grid_column(4).vertical_alignment(VerticalAlignment::Center).content(fav),
                        dim(mmss(t.duration_ms as f64 / 1000.0)).grid_column(5).vertical_alignment(VerticalAlignment::Center).horizontal_alignment(HorizontalAlignment::Right),
                    ));
                let fav_label = if t.fav { "從喜好項目移除" } else { "加入喜好項目" };
                let menu_src = src.clone();
                let menu = Menu::new(
                    [
                        MenuItem::item("play", "播放"),
                        MenuItem::item("next", "接著播放"),
                        MenuItem::item("queue", "加入待播清單"),
                        MenuItem::separator("s1"),
                        MenuItem::item("fav", fav_label),
                        MenuItem::separator("s2"),
                        MenuItem::item("album", "前往專輯"),
                        MenuItem::item("artist", "前往演出者"),
                    ],
                    cx.callback(move |label: String| Msg::RowMenu(label, menu_src.clone(), i)),
                );
                let b = Button::new()
                    .style(ButtonStyle::Subtle)
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .horizontal_content_alignment(HorizontalAlignment::Stretch)
                    .automation_name(format!("{}，{}", t.title, t.artist))
                    .on_click(cx.message(Msg::Play(src.clone(), i, false)))
                    .content(row)
                    .menu(menu);
                KeyedView::new(format!("{i}-{}", t.id), b)
            })
            .collect();
        if list.len() > self.limit {
            rows.push(KeyedView::new("more", self.more(list.len(), cx)));
        }
        StackPanel::new().margin(Thickness::new(-8.0, 0.0, 0.0, 0.0)).keyed_children(rows).into()
    }

    // ---- transport bar ----

    fn transport(&self, cx: &ViewContext<Self>) -> View {
        let t = self.current();
        let toggle = |on: bool, glyph: &str, name: &str, msg: Msg| -> View {
            ToggleButton::new()
                .is_checked(on)
                .automation_name(name.to_string())
                .on_is_checked_changed(cx.callback(move |_: bool| msg.clone()))
                .content(icon(glyph))
                .tooltip(name.to_string())
        };
        let plain = |sym: Symbol, name: &str, msg: Msg| -> View {
            Button::new().style(ButtonStyle::Subtle).height(36.0).automation_name(name.to_string()).on_click(cx.message(msg)).content(SymbolIcon::new().symbol(sym)).tooltip(name.to_string())
        };
        // Left: the song.
        let now: View = match t {
            Some(t) => Grid::new()
                .columns([GridLength::Auto, GridLength::STAR, GridLength::Auto])
                .column_spacing(12.0)
                .children((
                    Button::new()
                        .style(ButtonStyle::Subtle)
                        .resource_overrides(ResourceOverrides::new().set("ButtonPadding", Thickness::uniform(0.0)))
                        .automation_name("正在播放")
                        .on_click(cx.message(Msg::ShowPane(Pane::Now)))
                        .content(self.cover(t.cover_id(), 56.0, 4.0)),
                    StackPanel::new().grid_column(1).vertical_alignment(VerticalAlignment::Center).children((
                        TextBlock::new().text(t.title.clone()).font_weight(FontWeight::SEMI_BOLD).text_trimming(TextTrimming::CharacterEllipsis),
                        dim(format!("{} — {}", t.artist, t.album)).font_size(12.0),
                    )),
                    Button::new()
                        .grid_column(2)
                        .style(ButtonStyle::Subtle)
                        .vertical_alignment(VerticalAlignment::Center)
                        .automation_name(if t.fav { "從喜好項目移除" } else { "加入喜好項目" })
                        .on_click(cx.message(Msg::Fav))
                        .content(icon(if t.fav { "\u{EB52}" } else { "\u{EB51}" }))
                        .tooltip(if t.fav { "從喜好項目移除" } else { "加入喜好項目" }),
                ))
                .into(),
            None => dim("挑一首歌開始播放").vertical_alignment(VerticalAlignment::Center).into(),
        };
        // Middle: the controls and the clock.
        let play = Button::new()
            .style(ButtonStyle::Accent)
            .width(44.0)
            .height(44.0)
            .automation_name(if self.playing { "暫停" } else { "播放" })
            .on_click(cx.message(Msg::Toggle))
            .content(icon(if self.playing { "\u{E769}" } else { "\u{E768}" }))
            .tooltip(if self.playing { "暫停" } else { "播放" });
        let repeat_glyph = if self.repeat == Repeat::One { "\u{E8ED}" } else { "\u{E8EE}" };
        let repeat_name = match self.repeat {
            Repeat::Off => "重複播放：關閉",
            Repeat::All => "重複播放：全部",
            Repeat::One => "重複播放：單曲",
        };
        let buttons = StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).horizontal_alignment(HorizontalAlignment::Center).children((
            toggle(self.shuffle, "\u{E8B1}", "隨機播放", Msg::Shuffle),
            plain(Symbol::Previous, "上一首", Msg::Prev),
            play,
            plain(Symbol::Next, "下一首", Msg::Next),
            toggle(self.repeat != Repeat::Off, repeat_glyph, repeat_name, Msg::Repeat),
        ));
        let clock: View = match (&self.player, t) {
            (Some(p), Some(t)) => View::component::<Clock>((p.clone(), t.id.clone(), t.duration_ms, cx.callback(Msg::Clock))),
            _ => View::empty(),
        };
        let middle = StackPanel::new().grid_column(1).width(560.0).spacing(2.0).vertical_alignment(VerticalAlignment::Center).children((buttons, clock));
        // Right: quality, volume, panes.
        let chip: View = match t {
            Some(t) => {
                let lossy = !is_lossless(&t.codec);
                Button::new()
                    .style(ButtonStyle::Subtle)
                    .automation_name(format!("訊號路徑：{}", quality(t)))
                    .content(StackPanel::new().orientation(Orientation::Horizontal).spacing(6.0).children((
                        Border::new().width(8.0).height(8.0).corner_radius(CornerRadius::uniform(4.0)).background(if lossy { Color::rgb(0x8a, 0x8a, 0x8a) } else { Color::rgb(0x6c, 0xcb, 0x5f) }).vertical_alignment(VerticalAlignment::Center),
                        TextBlock::new().text(quality(t)).font_size(12.0),
                    )))
                    .flyout_with(Flyout::rich(signal_path(t)).placement(FlyoutPlacement::Top))
            }
            None => View::empty(),
        };
        let right = StackPanel::new().grid_column(2).orientation(Orientation::Horizontal).spacing(4.0).horizontal_alignment(HorizontalAlignment::Right).vertical_alignment(VerticalAlignment::Center).children((
            chip,
            icon(if self.volume <= 0.0 { "\u{E74F}" } else { "\u{E767}" }).margin(Thickness::new(8.0, 0.0, 4.0, 0.0)).vertical_alignment(VerticalAlignment::Center),
            Slider::new().width(110.0).minimum(0.0).maximum(100.0).value(self.volume * 100.0).on_value_changed(cx.callback(Msg::Volume)).vertical_alignment(VerticalAlignment::Center),
            toggle(self.pane == Some(Pane::Lyrics) && !self.full, "\u{E8BD}", "歌詞", Msg::ShowPane(Pane::Lyrics)),
            toggle(self.pane == Some(Pane::Queue) && !self.full, "\u{E8FD}", "待播清單", Msg::ShowPane(Pane::Queue)),
            toggle(self.full, "\u{E740}", "全螢幕歌詞", Msg::Full),
        ));
        Grid::new()
            .height(92.0)
            .columns([GridLength::STAR, GridLength::Auto, GridLength::STAR])
            .column_spacing(16.0)
            .margin(Thickness::xy(16.0, 0.0))
            .children((Border::new().vertical_alignment(VerticalAlignment::Center).content(now), middle, right))
            .into()
    }

    // ---- pane ----

    fn pane_view(&self, p: Pane, cx: &ViewContext<Self>) -> View {
        let tabs = SelectorBar::new().on_selected_text_changed(cx.callback(Msg::PaneTab)).slots([SlotView::collection(
            SelectorBarSlot::Items,
            [("正在播放", Pane::Now), ("歌詞", Pane::Lyrics), ("待播清單", Pane::Queue)].map(|(n, k)| KeyedView::new(n, SelectorBarItem::new().text(n).is_selected(p == k))),
        )]);
        let head = Grid::new().columns([GridLength::STAR, GridLength::Auto]).margin(Thickness::new(8.0, 8.0, 8.0, 0.0)).children((
            tabs,
            Button::new().grid_column(1).style(ButtonStyle::Subtle).vertical_alignment(VerticalAlignment::Center).automation_name("關閉面板").on_click(cx.message(Msg::ClosePane)).content(SymbolIcon::new().symbol(Symbol::Cancel)).tooltip("關閉面板"),
        ));
        let body: View = match p {
            Pane::Now => self.now_view(),
            Pane::Lyrics => self.lyrics_view(false, cx),
            Pane::Queue => self.queue_view(cx),
        };
        Grid::new().rows([GridLength::Auto, GridLength::STAR]).children((head, Border::new().grid_row(1).content(body))).into()
    }

    fn now_view(&self) -> View {
        let Some(t) = self.current() else {
            return dim("還沒有播放任何歌曲").margin(Thickness::uniform(ui::PANEL)).into();
        };
        let next: View = match self.queue.get(self.at + 1) {
            Some(n) => StackPanel::new().margin(Thickness::new(0.0, 20.0, 0.0, 0.0)).children((dim("下一首").font_size(12.0), TextBlock::new().text(n.title.clone()).text_trimming(TextTrimming::CharacterEllipsis), dim(n.artist.clone()).font_size(12.0))).into(),
            None => View::empty(),
        };
        ScrollViewer::new().content(
            StackPanel::new().spacing(4.0).margin(Thickness::uniform(ui::PANEL)).children((
                self.cover(t.cover_id(), PANE_W - 2.0 * ui::PANEL - 1.0, 8.0),
                TextBlock::new().text(t.title.clone()).font_size(20.0).font_weight(FontWeight::SEMI_BOLD).text_wrapping(TextWrapping::Wrap).margin(Thickness::new(0.0, 16.0, 0.0, 0.0)),
                dim(t.artist.clone()),
                dim(t.album.clone()).font_size(12.0),
                dim(detailed_spec(t)).font_size(12.0).margin(Thickness::new(0.0, 8.0, 0.0, 0.0)),
                next,
            )),
        )
    }

    fn lyrics_view(&self, big: bool, cx: &ViewContext<Self>) -> View {
        let (Some(p), Some(t)) = (&self.player, self.current()) else {
            return dim("還沒有播放任何歌曲").margin(Thickness::uniform(ui::PANEL)).into();
        };
        let lyrics = self.lyrics.as_ref().filter(|(id, _)| *id == t.id).and_then(|(_, l)| l.clone());
        let loading = lyrics.is_none();
        let has = lyrics.as_ref().is_some_and(|l| !l.lines.is_empty());
        // Only songs that have lyrics get the source and reading row (design: no footer on an empty pane).
        let foot: View = if has {
            let l = lyrics.as_ref().unwrap();
            let src = l.source_name().map(|n| format!("歌詞來源：{n}")).unwrap_or_default();
            let kana = l.lines.iter().any(|x| !x.kana.is_empty());
            Grid::new()
                .grid_row(1)
                .columns([GridLength::STAR, GridLength::Auto])
                .margin(Thickness::xy(ui::PANEL, 8.0))
                .children((
                    dim(src).font_size(12.0).vertical_alignment(VerticalAlignment::Center),
                    if kana { Button::new().grid_column(1).style(ButtonStyle::Subtle).on_click(cx.message(Msg::Reading)).content(format!("讀音：{}", self.reading.title())).into() } else { View::empty() },
                ))
                .into()
        } else {
            View::empty()
        };
        Grid::new()
            .rows([GridLength::STAR, GridLength::Auto])
            .children((Border::new().content(View::component::<LyricsView>((p.clone(), lyrics, loading, big, self.reading))), foot))
            .into()
    }

    fn queue_view(&self, cx: &ViewContext<Self>) -> View {
        if self.queue.is_empty() {
            return dim("待播清單是空的").margin(Thickness::uniform(ui::PANEL)).into();
        }
        let rows: Vec<KeyedView> = self
            .queue
            .iter()
            .enumerate()
            .skip(self.at)
            .take(LIMIT)
            .map(|(i, t)| {
                let on = i == self.at;
                let mut title = TextBlock::new().text(t.title.clone()).text_trimming(TextTrimming::CharacterEllipsis);
                if on {
                    title = title.foreground(ThemeBrush::AccentText).font_weight(FontWeight::SEMI_BOLD);
                }
                let b = Button::new()
                    .style(ButtonStyle::Subtle)
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .horizontal_content_alignment(HorizontalAlignment::Stretch)
                    .automation_name(format!("{}，{}", t.title, t.artist))
                    .on_click(cx.message(Msg::Jump(i)))
                    .content(
                        Grid::new().columns([GridLength::Auto, GridLength::STAR, GridLength::Auto]).column_spacing(10.0).children((
                            self.cover(t.cover_id(), 40.0, 4.0),
                            StackPanel::new().grid_column(1).vertical_alignment(VerticalAlignment::Center).children((title, dim(t.artist.clone()).font_size(12.0))),
                            dim(mmss(t.duration_ms as f64 / 1000.0)).grid_column(2).font_size(12.0).vertical_alignment(VerticalAlignment::Center),
                        )),
                    );
                KeyedView::new(format!("{i}-{}", t.id), b)
            })
            .collect();
        let head = Grid::new().columns([GridLength::STAR, GridLength::Auto]).margin(Thickness::new(ui::PANEL, 12.0, 12.0, 4.0)).children((
            dim(format!("接下來 {} 首", self.queue.len() - self.at - 1)).vertical_alignment(VerticalAlignment::Center),
            Button::new().grid_column(1).style(ButtonStyle::Subtle).is_enabled(self.queue.len() > self.at + 1).on_click(cx.message(Msg::ClearQueue)).content("清除"),
        ));
        Grid::new()
            .rows([GridLength::Auto, GridLength::STAR])
            .children((head, ScrollViewer::new().grid_row(1).content(StackPanel::new().margin(Thickness::new(12.0, 0.0, 12.0, 12.0)).keyed_children(rows))))
            .into()
    }

    fn full_view(&self, cx: &ViewContext<Self>) -> View {
        let left: View = match self.current() {
            Some(t) => StackPanel::new()
                .spacing(6.0)
                .vertical_alignment(VerticalAlignment::Center)
                .horizontal_alignment(HorizontalAlignment::Center)
                .children((
                    self.cover(t.cover_id(), 400.0, 12.0),
                    TextBlock::new().text(t.title.clone()).font_size(24.0).font_weight(FontWeight::SEMI_BOLD).margin(Thickness::new(0.0, 16.0, 0.0, 0.0)).max_width(400.0).text_trimming(TextTrimming::CharacterEllipsis),
                    dim(format!("{} — {}", t.artist, t.album)).max_width(400.0),
                ))
                .into(),
            None => View::empty(),
        };
        Grid::new()
            .columns([GridLength::STAR, GridLength::STAR])
            .children((
                Border::new().content(left),
                Border::new().grid_column(1).margin(Thickness::new(0.0, 24.0, 48.0, 24.0)).content(self.lyrics_view(true, cx)),
            ))
            .into()
    }
}

/// The 訊號路徑 flyout: what happens to the sound between the file and the speakers, said plainly.
fn signal_path(t: &Track) -> View {
    let dsd = t.codec.to_uppercase().contains("DSD") || t.codec.to_uppercase().contains("DSF");
    let lossless = is_lossless(&t.codec);
    let decode = if dsd {
        "Windows 沒有 DSD 解碼器，這首歌無法播放".to_string()
    } else if lossless {
        format!("{} PCM，未經壓縮", if t.bit_depth > 0 { format!("{}-bit", t.bit_depth) } else { "無損".into() })
    } else {
        "有損壓縮，已失去的細節無法還原".to_string()
    };
    let step = |k: &str, v: String, ok: bool| -> KeyedView {
        KeyedView::new(
            k.to_string(),
            Grid::new().columns([GridLength::Auto, GridLength::STAR]).column_spacing(10.0).children((
                TextBlock::new().text(if ok { "✓" } else { "!" }).font_weight(FontWeight::BOLD).foreground(if ok { Color::rgb(0x6c, 0xcb, 0x5f) } else { Color::rgb(0x9a, 0x9a, 0x9a) }).vertical_alignment(VerticalAlignment::Top).margin(Thickness::new(0.0, 2.0, 0.0, 0.0)),
                StackPanel::new().grid_column(1).children((dim(k.to_string()).font_size(12.0), TextBlock::new().text(v).text_wrapping(TextWrapping::Wrap))),
            )),
        )
    };
    let note = if lossless { "檔案原樣從 NAS 串流過來，沒有轉檔。" } else { "來源是有損壓縮；串流時沒有再轉檔。" };
    StackPanel::new()
        .width(320.0)
        .spacing(10.0)
        .children((
            TextBlock::new().text("訊號路徑與音質").font_weight(FontWeight::SEMI_BOLD),
            dim(note).font_size(12.0).text_wrapping(TextWrapping::Wrap),
            StackPanel::new().spacing(10.0).keyed_children([
                step("來源檔案", format!("{} ・NAS", detailed_spec(t)), lossless),
                step("解碼", decode, !dsd),
                step("輸出", "Windows 共用模式・由系統混音器依輸出裝置的設定送出".into(), true),
            ]),
        ))
        .into()
}

// ---------------- clock: time and seek bar ----------------

#[derive(Clone)]
pub enum Ev {
    Ended,
    Next,
    Prev,
    Playing(bool),
    Failed(String),
}

type ClockProps = (Shared, String, i64, Callback<Ev>);

pub struct Clock {
    p: Shared,
    on: Callback<Ev>,
    pos: f64,
    dur: f64,
    playing: bool,
}

#[derive(Clone)]
pub enum ClockMsg {
    Tick,
    Seek(f64),
}

impl Component for Clock {
    type Input = ClockProps;
    type Message = ClockMsg;

    fn create(p: &ClockProps, cx: &ComponentContext<Self>) -> Self {
        tick(cx, || ClockMsg::Tick);
        Clock { p: p.0.clone(), on: p.3.clone(), pos: 0.0, dur: p.2 as f64 / 1000.0, playing: false }
    }

    fn input_changed(&mut self, p: &ClockProps, _: &ComponentContext<Self>) {
        self.p = p.0.clone();
        self.on = p.3.clone();
        self.dur = p.2 as f64 / 1000.0;
    }

    fn update(&mut self, msg: ClockMsg, cx: &ComponentContext<Self>) {
        let pl = &self.p.0;
        match msg {
            ClockMsg::Tick => {
                tick(cx, || ClockMsg::Tick);
                self.pos = pl.position();
                let d = pl.duration();
                if d > 0.0 {
                    self.dur = d;
                }
                let playing = pl.is_playing();
                if playing != self.playing {
                    self.playing = playing;
                    let _ = self.on.call(Ev::Playing(playing));
                }
                if let Some(e) = pl.take_error() {
                    let _ = self.on.call(Ev::Failed(e));
                }
                match pl.take_command() {
                    1 => _ = self.on.call(Ev::Next),
                    -1 => _ = self.on.call(Ev::Prev),
                    _ => {}
                }
                if pl.take_ended() {
                    let _ = self.on.call(Ev::Ended);
                }
            }
            // The bar also reports the value set from the clock; only a real drag moves this far.
            ClockMsg::Seek(v) => {
                if (v - self.pos).abs() > 1.0 {
                    pl.seek(v);
                    self.pos = v;
                }
            }
        }
    }

    fn view(&self, _: &ClockProps, cx: &mut ViewContext<Self>) -> View {
        Grid::new()
            .columns([GridLength::Pixel(48.0), GridLength::STAR, GridLength::Pixel(48.0)])
            .column_spacing(8.0)
            .children((
                dim(mmss(self.pos)).font_size(12.0).vertical_alignment(VerticalAlignment::Center).horizontal_alignment(HorizontalAlignment::Right),
                Slider::new().grid_column(1).minimum(0.0).maximum(self.dur.max(1.0)).value(self.pos.min(self.dur.max(1.0))).on_value_changed(cx.callback(ClockMsg::Seek)),
                dim(mmss(self.dur)).grid_column(2).font_size(12.0).vertical_alignment(VerticalAlignment::Center),
            ))
            .into()
    }
}

fn tick<C: Component>(cx: &ComponentContext<C>, msg: fn() -> C::Message)
where
    C::Message: Send,
{
    cx.spawn_background(move |_| {
        std::thread::sleep(std::time::Duration::from_millis(TICK_MS));
        msg()
    });
}

// ---------------- lyrics ----------------

type LyricsProps = (Shared, Option<Rc<Lyrics>>, bool, bool, Reading); // player, lyrics, loading, big, reading

pub struct LyricsView {
    props: LyricsProps,
    cur: Option<usize>,
}

#[derive(Clone)]
pub enum LyricsMsg {
    Tick,
    SeekTo(f64),
}

impl Component for LyricsView {
    type Input = LyricsProps;
    type Message = LyricsMsg;

    fn create(p: &LyricsProps, cx: &ComponentContext<Self>) -> Self {
        tick(cx, || LyricsMsg::Tick);
        LyricsView { props: p.clone(), cur: None }
    }

    fn input_changed(&mut self, p: &LyricsProps, _: &ComponentContext<Self>) {
        self.props = p.clone();
    }

    fn update(&mut self, msg: LyricsMsg, cx: &ComponentContext<Self>) {
        match msg {
            LyricsMsg::Tick => {
                tick(cx, || LyricsMsg::Tick);
                self.cur = self.props.1.as_ref().and_then(|l| l.current(self.props.0 .0.position() + 0.2));
            }
            LyricsMsg::SeekTo(t) => self.props.0 .0.seek(t),
        }
    }

    fn view(&self, p: &LyricsProps, cx: &mut ViewContext<Self>) -> View {
        let (_, lyrics, loading, big, reading) = p;
        let empty = |text: &str| -> View { dim(text.to_string()).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center).into() };
        let Some(l) = lyrics.as_ref().filter(|l| !l.lines.is_empty()) else {
            return empty(if *loading { "正在找歌詞…" } else { "這首歌沒有歌詞" });
        };
        let (size, gap) = if *big { (30.0, 20.0) } else { (18.0, 12.0) };
        let line = |i: usize, x: &Line| -> KeyedView {
            let on = self.cur == Some(i) || !l.synced;
            let mut parts: Vec<KeyedView> = vec![];
            if *reading != Reading::Off && !x.kana.is_empty() {
                parts.push(KeyedView::new("k", TextBlock::new().text(reading.text(&x.kana)).font_size(size * 0.5).opacity(0.75).text_wrapping(TextWrapping::Wrap)));
            }
            parts.push(KeyedView::new("t", TextBlock::new().text(if x.text.is_empty() { "♪".to_string() } else { x.text.clone() }).font_size(size).font_weight(FontWeight::BOLD).text_wrapping(TextWrapping::Wrap)));
            if !x.translation.is_empty() {
                parts.push(KeyedView::new("tr", TextBlock::new().text(x.translation.clone()).font_size(size * 0.6).opacity(0.8).text_wrapping(TextWrapping::Wrap)));
            }
            let body = StackPanel::new().opacity(if on { 1.0 } else { 0.4 }).keyed_children(parts);
            let v: View = match x.time {
                Some(t) => Button::new()
                    .style(ButtonStyle::Subtle)
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .horizontal_content_alignment(HorizontalAlignment::Left)
                    .on_click(cx.message(LyricsMsg::SeekTo(t)))
                    .content(body),
                None => Border::new().padding(Thickness::xy(11.0, 5.0)).content(body),
            };
            KeyedView::new(i.to_string(), Border::new().margin(Thickness::new(0.0, 0.0, 0.0, gap - 8.0)).content(v))
        };
        if l.synced {
            // The sung line sits a third of the way down; a window of lines scrolls past it.
            let cur = self.cur.unwrap_or(0);
            let from = cur.saturating_sub(if *big { 3 } else { 2 });
            let rows: Vec<KeyedView> = l.lines.iter().enumerate().skip(from).take(if *big { 8 } else { 9 }).map(|(i, x)| line(i, x)).collect();
            StackPanel::new().margin(Thickness::new(ui::PANEL - 11.0, if *big { 80.0 } else { 48.0 }, ui::PANEL, 0.0)).keyed_children(rows).into()
        } else {
            let rows: Vec<KeyedView> = l.lines.iter().enumerate().map(|(i, x)| line(i, x)).collect();
            ScrollViewer::new().content(StackPanel::new().margin(Thickness::new(ui::PANEL - 11.0, 16.0, ui::PANEL, 16.0)).keyed_children(rows)).into()
        }
    }
}
