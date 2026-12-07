//! Neko Photos, layout B: the library grouped by day in justified rows, with
//! favorites, albums, folders (the NAS's real folders) and recently deleted.

use crate::api::{self, Album, Asset, Entry, Library, Listing, Month, R, Session, Timeline};
use crate::geo;
use crate::ui::{self, band};
use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use windows_reactor::*;

const PANE: f64 = 260.0;
const RAIL: f64 = 76.0;
const GAP: f64 = 4.0;
const THUMB_BATCH: usize = 24;
const IMPORT_DIR: &str = "匯入";
const PLACE_PANEL: f64 = 392.0;
const MAP_TOP: f64 = 48.0 + ui::TOP + 36.0 + ui::GAP; // title bar + page header, so the map knows its height
const CLUSTER_PX: f64 = 64.0;
const ACCENT: Color = Color::rgb(0x60, 0xcd, 0xff);

#[derive(Clone, PartialEq)]
enum Section {
    Library,
    Favorites,
    Places,
    Albums,
    Album(String, String),     // id, name
    Folder(Library, String),   // library, dir inside it ("" = root)
    Deleted,
}

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    All,
    Image,
    Video,
}

/// Session, the size this app gets (the window less Neko Cloud's app rail), and whether it shows.
pub type Props = (Session, WindowSize, bool);

pub struct Gallery {
    s: Session,
    section: Section,
    kind: Kind,
    query: String,
    query_gen: u64,
    assets: Vec<Asset>,
    next: String,
    loading: bool,
    load_gen: u64,
    error: Option<String>,
    info: Option<String>,
    thumbs: HashMap<String, EncodedImage>,
    pending: VecDeque<String>,
    fetching: bool,
    favs: HashSet<String>,
    albums: Vec<Album>,
    libs: Vec<Library>,
    months: Vec<Month>,
    subdirs: Vec<Entry>,
    width: f64,
    row_h: f64,
    viewer: Option<usize>,
    original: Option<(String, EncodedImage)>,
    pick_album: Option<usize>,
    new_album: Option<String>,
    confirm_purge: bool,
    // Places map
    height: f64,
    geo: Vec<Asset>,
    geo_pts: Vec<(f64, f64)>,
    clusters: Vec<geo::Cluster>,
    zoom: u32,
    center: (f64, f64),
    fitted: bool,
    drag: Option<(f64, f64, (f64, f64))>, // pointer start (window px), center at start
    tiles: HashMap<(u32, u32, u32), EncodedImage>,
    tile_req: HashSet<(u32, u32, u32)>,
    place: Option<String>, // newest asset id of the selected place; its photos are in `assets`
}

#[derive(Clone)]
pub enum Msg {
    Size(WindowSize),
    Nav(Option<String>),
    Kind(Option<String>),
    Query(String),
    RunQuery(u64),
    RowHeight(f64),
    Timeline(u64, bool, R<Timeline>), // g, append, result
    LoadMore,
    Jump(String),
    Refresh,
    Thumbs(Vec<(String, Vec<u8>)>),
    Favs(R<Vec<String>>),
    Albums(R<Vec<Album>>),
    Libs(R<Vec<Library>>),
    Months(R<Vec<Month>>),
    Subdirs(String, R<Listing>),
    OpenDir(String),
    Crumb(String),
    Open(usize),
    Close,
    Step(isize),
    Original(String, R<Vec<u8>>),
    ToggleFav,
    FavDone(String, bool, R<()>),
    PickAlbum(Option<usize>),
    AddToAlbum,
    Delete,
    Restore,
    Removed(String, R<String>), // asset left this view (deleted/restored/purged)
    AskPurge,
    PurgeClosed(ContentDialogResult),
    AskNewAlbum,
    NewAlbumName(String),
    NewAlbumClosed(ContentDialogResult),
    Info(R<String>),
    PlayVideo,
    Drop(DroppedData),
    DismissInfo,
    Places(R<Timeline>),
    Tile((u32, u32, u32), R<Vec<u8>>),
    MapDown(PointerEventInfo),
    MapMove(PointerEventInfo),
    MapUp,
    Zoom(i32),
    FitAll,
    PickPlace(usize),
    ClosePlace,
}

impl Component for Gallery {
    type Input = Props;
    type Message = Msg;

    fn create(p: &Props, cx: &ComponentContext<Self>) -> Self {
        let mut g = Gallery {
            s: p.0.clone(),
            section: Section::Library,
            kind: Kind::All,
            query: String::new(),
            query_gen: 0,
            assets: vec![],
            next: String::new(),
            loading: false,
            load_gen: 0,
            error: None,
            info: None,
            thumbs: HashMap::new(),
            pending: VecDeque::new(),
            fetching: false,
            favs: HashSet::new(),
            albums: vec![],
            libs: vec![],
            months: vec![],
            subdirs: vec![],
            width: p.1.width,
            row_h: 190.0,
            viewer: None,
            original: None,
            pick_album: None,
            new_album: None,
            confirm_purge: false,
            height: p.1.height,
            geo: vec![],
            geo_pts: vec![],
            clusters: vec![],
            zoom: geo::MIN_ZOOM,
            center: (0.5, 0.42),
            fitted: false,
            drag: None,
            tiles: HashMap::new(),
            tile_req: HashSet::new(),
            place: None,
        };
        let s = g.s.clone();
        let s2 = s.clone();
        let s3 = s.clone();
        let s4 = s.clone();
        cx.spawn_background(move |_| Msg::Favs(s.get("/photos/favorites", &[])));
        cx.spawn_background(move |_| Msg::Libs(s2.get("/libraries", &[])));
        cx.spawn_background(move |_| Msg::Months(s3.get("/photos/months", &[])));
        cx.spawn_background(move |_| Msg::Albums(s4.get("/albums", &[])));
        g.load("", cx);
        g
    }

    fn input_changed(&mut self, p: &Props, cx: &ComponentContext<Self>) {
        self.s = p.0.clone();
        if (self.width, self.height) != (p.1.width, p.1.height) {
            self.update(Msg::Size(p.1), cx);
        }
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        let s = self.s.clone();
        if matches!(msg, Msg::Zoom(_) | Msg::FitAll | Msg::PickPlace(_)) {
            self.drag = None; // a button press ends any drag whose release we missed
        }
        match msg {
            Msg::Size(sz) => {
                (self.width, self.height) = (sz.width, sz.height);
                self.request_tiles(cx);
            }
            Msg::Nav(Some(tag)) => {
                self.section = match tag.as_str() {
                    "favorites" => Section::Favorites,
                    "places" => Section::Places,
                    "albums" => Section::Albums,
                    "deleted" => Section::Deleted,
                    t if t.starts_with("album:") => {
                        let id = &t[6..];
                        let name = self.albums.iter().find(|a| a.id == id).map(|a| a.name.clone()).unwrap_or_default();
                        Section::Album(id.to_string(), name)
                    }
                    t if t.starts_with("lib:") => match self.libs.iter().find(|l| l.id == t[4..]) {
                        Some(l) => Section::Folder(l.clone(), String::new()),
                        None => return,
                    },
                    _ => Section::Library,
                };
                self.viewer = None;
                self.info = None;
                self.error = None;
                self.enter(cx);
            }
            Msg::Nav(None) => {}
            Msg::Kind(t) => {
                self.kind = match t.as_deref() {
                    Some(k) if k == t!("gallery.kind.image") => Kind::Image,
                    Some(k) if k == t!("gallery.kind.video") => Kind::Video,
                    _ => Kind::All,
                };
                self.load("", cx);
            }
            Msg::Query(q) => {
                if q == self.query {
                    return;
                }
                self.query = q;
                self.query_gen += 1;
                let g = self.query_gen;
                cx.spawn_background(move |_| {
                    std::thread::sleep(std::time::Duration::from_millis(350)); // debounce typing
                    Msg::RunQuery(g)
                });
            }
            Msg::RunQuery(g) => {
                if g == self.query_gen {
                    if !matches!(self.section, Section::Library | Section::Favorites | Section::Folder(..)) {
                        self.section = Section::Library;
                    }
                    self.viewer = None;
                    self.load("", cx);
                }
            }
            Msg::RowHeight(h) => self.row_h = h,
            Msg::Timeline(g, append, r) => {
                if g != self.load_gen {
                    return; // a newer load replaced this one
                }
                self.loading = false;
                match r {
                    Ok(t) => {
                        if !append {
                            self.assets.clear();
                        }
                        self.next = t.next;
                        self.assets.extend(t.assets);
                        self.queue_thumbs(cx);
                    }
                    Err(e) => self.error = Some(e),
                }
            }
            Msg::LoadMore => {
                let next = self.next.clone();
                if !next.is_empty() && !self.loading {
                    self.load(&next, cx);
                }
            }
            Msg::Jump(cursor) => self.load(&cursor, cx),
            Msg::Refresh => {
                let s2 = s.clone();
                cx.spawn_background(move |_| Msg::Months(s2.get("/photos/months", &[])));
                self.enter(cx);
            }
            Msg::Thumbs(list) => {
                self.fetching = false;
                for (id, b) in list {
                    self.thumbs.insert(id, EncodedImage::new(b));
                }
                self.fetch_thumbs(cx);
            }
            Msg::Favs(r) => match r {
                Ok(ids) => self.favs = ids.into_iter().collect(),
                Err(e) => self.error = Some(e),
            },
            Msg::Albums(r) => match r {
                Ok(a) => {
                    self.albums = a;
                    self.queue_thumbs(cx);
                }
                Err(e) => self.error = Some(e),
            },
            Msg::Libs(r) => match r {
                Ok(l) => self.libs = l.into_iter().filter(|l| l.photos).collect(),
                Err(e) => self.error = Some(e),
            },
            Msg::Months(r) => {
                if let Ok(m) = r {
                    self.months = m;
                }
            }
            Msg::Subdirs(dir, r) => {
                if matches!(&self.section, Section::Folder(_, d) if *d == dir) {
                    self.subdirs = r.map(|l| l.entries.into_iter().filter(|e| e.dir && !e.name.starts_with(".neko")).collect()).unwrap_or_default();
                }
            }
            Msg::OpenDir(dir) => {
                if let Section::Folder(l, _) = &self.section {
                    self.section = Section::Folder(l.clone(), dir);
                    self.enter(cx);
                }
            }
            Msg::Crumb(label) => {
                if let Section::Folder(l, dir) = &self.section {
                    let parts: Vec<&str> = dir.split('/').filter(|p| !p.is_empty()).collect();
                    // shortcut: a folder named like an ancestor resolves to the first match; fine until BreadcrumbBar reports indices.
                    let target = match parts.iter().position(|p| *p == label) {
                        Some(i) => parts[..=i].join("/"),
                        None => String::new(),
                    };
                    self.section = Section::Folder(l.clone(), target);
                    self.enter(cx);
                }
            }
            Msg::Open(i) => self.open(i, cx),
            Msg::Close => {
                self.viewer = None;
                self.original = None;
            }
            Msg::Step(d) => {
                if let Some(i) = self.viewer {
                    let j = i as isize + d;
                    if j >= 0 && (j as usize) < self.assets.len() {
                        self.open(j as usize, cx);
                    }
                }
            }
            Msg::Original(id, r) => {
                if self.current().is_some_and(|a| a.id == id) {
                    match r {
                        Ok(b) => self.original = Some((id, EncodedImage::new(b))),
                        Err(e) => self.info = Some(e),
                    }
                }
            }
            Msg::ToggleFav => {
                let Some(a) = self.current() else { return };
                let (id, on) = (a.id.clone(), !self.favs.contains(&a.id));
                let s2 = s.clone();
                cx.spawn_background(move |_| {
                    let r = s2.send(if on { "PUT" } else { "DELETE" }, &format!("/photos/{id}/favorite"), &[], None);
                    Msg::FavDone(id, on, r)
                });
            }
            Msg::FavDone(id, on, r) => match r {
                Ok(()) => {
                    if on {
                        self.favs.insert(id);
                    } else {
                        self.favs.remove(&id);
                    }
                }
                Err(e) => self.error = Some(e),
            },
            Msg::PickAlbum(i) => self.pick_album = i,
            Msg::AddToAlbum => {
                let (Some(a), Some(al)) = (self.current(), self.pick_album.and_then(|i| self.albums.get(i))) else { return };
                let (aid, alid, alname) = (a.id.clone(), al.id.clone(), al.name.clone());
                let s2 = s.clone();
                cx.spawn_background(move |_| {
                    Msg::Info(s2.send("POST", &format!("/albums/{alid}/assets"), &[], Some(serde_json::json!({ "ids": [aid] }))).map(|_| t!("gallery.album.added", album = alname)))
                });
            }
            Msg::Delete | Msg::Restore => {
                let Some(a) = self.current() else { return };
                let (id, restore) = (a.id.clone(), matches!(msg, Msg::Restore));
                let s2 = s.clone();
                cx.spawn_background(move |_| {
                    let r = if restore {
                        s2.send("POST", &format!("/photos/{id}/restore"), &[], None).map(|_| t!("gallery.viewer.restored").to_string())
                    } else {
                        s2.send("DELETE", &format!("/photos/{id}"), &[], None).map(|_| t!("gallery.viewer.deleted").to_string())
                    };
                    Msg::Removed(id, r)
                });
            }
            Msg::AskPurge => self.confirm_purge = true,
            Msg::PurgeClosed(res) => {
                self.confirm_purge = false;
                let Some(a) = self.current() else { return };
                if res != ContentDialogResult::Primary {
                    return;
                }
                let id = a.id.clone();
                let s2 = s.clone();
                cx.spawn_background(move |_| {
                    Msg::Removed(id.clone(), s2.send("DELETE", &format!("/photos/{id}"), &[("permanent", "1")], None).map(|_| t!("gallery.viewer.purged").to_string()))
                });
            }
            Msg::Removed(id, r) => match r {
                Ok(text) => {
                    self.info = Some(text);
                    if let Some(i) = self.assets.iter().position(|a| a.id == id) {
                        self.assets.remove(i);
                        self.original = None;
                        self.viewer = match self.viewer {
                            Some(_) if self.assets.is_empty() => None,
                            Some(v) => Some(v.min(self.assets.len() - 1)),
                            None => None,
                        };
                        if let Some(v) = self.viewer {
                            self.open(v, cx);
                        }
                    }
                    let s2 = s.clone();
                    cx.spawn_background(move |_| Msg::Months(s2.get("/photos/months", &[])));
                    if let Some(i) = self.geo.iter().position(|a| a.id == id) {
                        self.geo.remove(i);
                        self.geo_pts.remove(i);
                        self.recluster();
                    }
                }
                Err(e) => self.error = Some(e),
            },
            Msg::AskNewAlbum => self.new_album = Some(String::new()),
            Msg::NewAlbumName(v) => self.new_album = Some(v),
            Msg::NewAlbumClosed(res) => {
                let name = self.new_album.take().unwrap_or_default().trim().to_string();
                if res != ContentDialogResult::Primary || name.is_empty() {
                    return;
                }
                let s2 = s.clone();
                cx.spawn_background(move |_| match s2.send("POST", "/albums", &[], Some(serde_json::json!({ "name": name }))) {
                    Ok(()) => Msg::Albums(s2.get("/albums", &[])),
                    Err(e) => Msg::Albums(Err(e)),
                });
            }
            Msg::Info(r) => match r {
                Ok(t) => {
                    self.info = Some(t);
                    let s2 = s.clone();
                    cx.spawn_background(move |_| Msg::Albums(s2.get("/albums", &[])));
                }
                Err(e) => self.error = Some(e),
            },
            Msg::PlayVideo => {
                let Some(a) = self.current().cloned() else { return };
                self.info = Some(t!("gallery.video.downloading").into());
                let s2 = s.clone();
                cx.spawn_background(move |_| {
                    let dest = std::env::temp_dir().join("NekoCloud").join(a.name());
                    let _ = std::fs::create_dir_all(dest.parent().unwrap());
                    let r = s2.bytes(&format!("/photos/{}/original", a.id)).and_then(|b| std::fs::write(&dest, b).map_err(|e| e.to_string()));
                    if r.is_ok() {
                        // explorer.exe opens a file with its default app.
                        let _ = std::process::Command::new("explorer.exe").arg(&dest).spawn();
                    }
                    Msg::Info(r.map(|_| t!("gallery.video.opened").to_string()))
                });
            }
            Msg::Drop(DroppedData::StorageItems(items)) => {
                let (lib, dir) = match &self.section {
                    Section::Folder(l, d) => (l.clone(), d.clone()),
                    _ => match self.libs.first() {
                        Some(l) => (l.clone(), IMPORT_DIR.to_string()),
                        None => {
                            self.error = Some(t!("gallery.import.no_library").into());
                            return;
                        }
                    },
                };
                let files: Vec<PathBuf> = items.into_iter().map(|i| PathBuf::from(i.path)).filter(|p| p.is_file()).collect();
                if files.is_empty() {
                    self.error = Some(t!("gallery.import.files_only").into());
                    return;
                }
                self.info = Some(t!("gallery.import.started", n = files.len()));
                let s2 = s.clone();
                cx.spawn_background(move |_| {
                    let (mut ok, mut same) = (0, 0);
                    for f in &files {
                        let name = f.file_name().unwrap().to_string_lossy();
                        let remote = if dir.is_empty() { name.to_string() } else { format!("{dir}/{name}") };
                        match s2.upload(&lib.id, &remote, f) {
                            Ok(true) => ok += 1,
                            Ok(false) => same += 1,
                            Err(e) => return Msg::Info(Err(t!("gallery.import.failed", name = name, error = e))),
                        }
                    }
                    let place = if dir.is_empty() { lib.name.clone() } else { format!("{}/{}", lib.name, dir) };
                    Msg::Info(Ok(if same > 0 {
                        t!("gallery.import.done_with_skipped", n = ok, place = place, skipped = same)
                    } else {
                        t!("gallery.import.done", n = ok, place = place)
                    }))
                });
            }
            Msg::Drop(_) => {}
            Msg::DismissInfo => {
                self.info = None;
                self.error = None;
            }
            Msg::Places(r) => {
                self.loading = false;
                match r {
                    Ok(t) => {
                        self.geo_pts = t.assets.iter().map(|a| geo::project(a.lat.unwrap_or(0.0), a.lon.unwrap_or(0.0))).collect();
                        self.geo = t.assets;
                        if !self.fitted && !self.geo.is_empty() {
                            self.fitted = true;
                            (self.zoom, self.center) = geo::fit(&self.geo_pts, self.map_size().0, self.map_size().1);
                        }
                        self.recluster();
                        self.queue_thumbs(cx);
                        self.request_tiles(cx);
                    }
                    Err(e) => self.error = Some(e),
                }
            }
            Msg::Tile(key, r) => {
                // shortcut: a failed tile (offline) is not retried until the app restarts; the pins still work without it.
                if let Ok(b) = r {
                    self.tiles.insert(key, EncodedImage::new(b));
                }
            }
            Msg::MapDown(p) => self.drag = Some((p.window_x, p.window_y, self.center)),
            Msg::MapMove(p) => {
                // Press/release bracket the drag; is_left_button_pressed reads false on moves, so it is not checked.
                if let Some((x0, y0, c0)) = self.drag {
                    let w = geo::world(self.zoom);
                    self.center = ((c0.0 - (p.window_x - x0) / w).rem_euclid(1.0), (c0.1 - (p.window_y - y0) / w).clamp(0.0, 1.0));
                    self.request_tiles(cx);
                }
            }
            Msg::MapUp => self.drag = None,
            Msg::Zoom(d) => {
                self.zoom = (self.zoom as i32 + d).clamp(geo::MIN_ZOOM as i32, geo::MAX_ZOOM as i32) as u32;
                self.recluster();
                self.queue_thumbs(cx);
                self.request_tiles(cx);
            }
            Msg::FitAll => {
                (self.zoom, self.center) = geo::fit(&self.geo_pts, self.map_size().0, self.map_size().1);
                self.recluster();
                self.queue_thumbs(cx);
                self.request_tiles(cx);
            }
            Msg::PickPlace(ci) => {
                let Some(c) = self.clusters.get(ci) else { return };
                self.assets = c.members.iter().map(|&i| self.geo[i].clone()).collect();
                self.place = self.assets.first().map(|a| a.id.clone());
                self.center = (c.x, c.y); // so zooming in stays on this place
                self.request_tiles(cx);
                self.queue_thumbs(cx);
            }
            Msg::ClosePlace => {
                self.place = None;
                self.assets.clear();
            }
        }
    }

    fn view(&self, p: &Props, cx: &mut ViewContext<Self>) -> View {
        if !p.2 {
            return View::empty(); // behind another app in Neko Cloud; the state stays
        }
        // Search heads the sidebar, as in the music app; the window's title bar belongs to Neko Cloud.
        let search = AutoSuggestBox::new()
            .width(PANE - 2.0 * ui::INSET)
            .horizontal_alignment(HorizontalAlignment::Left)
            .margin(Thickness::new(ui::INSET, 10.0, 0.0, 6.0))
            .placeholder_text(t!("gallery.search.placeholder"))
            .text(self.query.clone())
            .on_text_changed(cx.callback(Msg::Query));
        Grid::new()
            .rows([GridLength::Auto, GridLength::STAR])
            .children((search, Border::new().grid_row(1).content(self.nav(cx))))
            .into()
    }
}

impl Gallery {
    fn current(&self) -> Option<&Asset> {
        self.viewer.and_then(|i| self.assets.get(i))
    }

    /// Reload whatever the current section shows.
    fn enter(&mut self, cx: &ComponentContext<Self>) {
        self.subdirs.clear();
        if let Section::Folder(l, dir) = &self.section {
            let (s, id, dir) = (self.s.clone(), l.id.clone(), dir.clone());
            cx.spawn_background(move |_| Msg::Subdirs(dir.clone(), s.get("/files", &[("lib", &id), ("path", &dir)])));
        }
        if self.section == Section::Albums {
            let s = self.s.clone();
            cx.spawn_background(move |_| Msg::Albums(s.get("/albums", &[])));
        }
        if self.section == Section::Places {
            self.assets.clear();
            self.place = None;
            self.loading = true;
            let s = self.s.clone();
            cx.spawn_background(move |_| Msg::Places(s.get("/photos/places", &[])));
            return;
        }
        self.load("", cx);
    }

    /// Map viewport size in pixels (window minus nav pane, side panel, title bar and header).
    fn map_size(&self) -> (f64, f64) {
        ((self.width - PANE - PLACE_PANEL).max(200.0), (self.height - MAP_TOP).max(200.0))
    }

    fn recluster(&mut self) {
        self.clusters = geo::cluster(&self.geo_pts, self.zoom, CLUSTER_PX);
    }

    fn request_tiles(&mut self, cx: &ComponentContext<Self>) {
        if self.section != Section::Places {
            return;
        }
        let (w, h) = self.map_size();
        for (x, _, y, _, _) in geo::tiles(self.zoom, self.center, w, h) {
            let key = (self.zoom, x, y);
            if !self.tiles.contains_key(&key) && self.tile_req.insert(key) {
                cx.spawn_background(move |_| Msg::Tile(key, api::map_tile(key.0, key.1, key.2)));
            }
        }
    }

    fn load(&mut self, cursor: &str, cx: &ComponentContext<Self>) {
        self.load_gen += 1;
        self.loading = true;
        self.error = None;
        let (g, append) = (self.load_gen, !cursor.is_empty() && cursor == self.next);
        let s = self.s.clone();
        let (path, mut q): (String, Vec<(String, String)>) = match &self.section {
            Section::Albums | Section::Places => {
                self.loading = false;
                return;
            }
            Section::Album(id, _) => (format!("/albums/{id}"), vec![]),
            Section::Deleted => ("/photos/deleted".into(), vec![]),
            sec => {
                let mut q = vec![("cursor".into(), cursor.to_string()), ("limit".into(), "300".into()), ("q".into(), self.query.clone())];
                match self.kind {
                    Kind::Image => q.push(("kind".into(), "image".into())),
                    Kind::Video => q.push(("kind".into(), "video".into())),
                    Kind::All => {}
                }
                match sec {
                    Section::Favorites => q.push(("fav".into(), "1".into())),
                    Section::Folder(l, d) => {
                        q.push(("lib".into(), l.id.clone()));
                        q.push(("dir".into(), d.clone()));
                    }
                    _ => {}
                }
                ("/photos/timeline".into(), q)
            }
        };
        q.retain(|(_, v)| !v.is_empty());
        cx.spawn_background(move |_| {
            let qs: Vec<(&str, &str)> = q.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
            Msg::Timeline(g, append, s.get(&path, &qs))
        });
    }

    fn open(&mut self, i: usize, cx: &ComponentContext<Self>) {
        let Some(a) = self.assets.get(i) else { return };
        self.viewer = Some(i);
        self.info = None;
        if a.kind == "image" && self.original.as_ref().is_none_or(|(id, _)| *id != a.id) {
            self.original = None;
            let (s, id) = (self.s.clone(), a.id.clone());
            cx.spawn_background(move |_| Msg::Original(id.clone(), s.bytes(&format!("/photos/{id}/original"))));
        }
    }

    fn queue_thumbs(&mut self, cx: &ComponentContext<Self>) {
        let wanted: Vec<String> = self
            .assets
            .iter()
            .filter(|a| a.thumb_ready)
            .map(|a| a.id.clone())
            .chain(self.albums.iter().filter_map(|a| a.cover_id.clone()))
            .chain(self.clusters.iter().map(|c| self.geo[c.members[0]].id.clone()))
            .collect();
        for id in wanted {
            if !self.thumbs.contains_key(&id) && !self.pending.contains(&id) {
                self.pending.push_back(id);
            }
        }
        self.fetch_thumbs(cx);
    }

    fn fetch_thumbs(&mut self, cx: &ComponentContext<Self>) {
        if self.fetching || self.pending.is_empty() {
            return;
        }
        self.fetching = true;
        let batch: Vec<String> = self.pending.drain(..self.pending.len().min(THUMB_BATCH)).collect();
        let s = self.s.clone();
        cx.spawn_background(move |_| {
            // A failed thumbnail just stays a placeholder tile.
            Msg::Thumbs(batch.into_iter().filter_map(|id| s.bytes(&format!("/photos/{id}/thumb")).ok().map(|b| (id, b))).collect())
        });
    }

    // ---------------- views ----------------

    fn nav(&self, cx: &mut ViewContext<Self>) -> View {
        let tag = match &self.section {
            Section::Library => "library".to_string(),
            Section::Favorites => "favorites".into(),
            Section::Places => "places".into(),
            Section::Albums | Section::Album(..) => "albums".into(),
            Section::Folder(l, _) => format!("lib:{}", l.id),
            Section::Deleted => "deleted".into(),
        };
        let item = |t: &str, label: &str, icon: Symbol| -> KeyedView {
            KeyedView::new(
                t.to_string(),
                NavigationViewItem::new().tag(t).is_selected(tag == t).slots([
                    SlotView::new(NavigationViewItemSlot::Content, label.to_string()),
                    SlotView::new(NavigationViewItemSlot::Icon, SymbolIcon::new().symbol(icon)),
                ]),
            )
        };
        let folders: Vec<KeyedView> = self
            .libs
            .iter()
            .map(|l| {
                let t = format!("lib:{}", l.id);
                KeyedView::new(
                    t.clone(),
                    NavigationViewItem::new().tag(t.clone()).is_selected(tag == t).slots([SlotView::new(NavigationViewItemSlot::Content, l.name.clone())]),
                )
            })
            .collect();
        let folder_root = KeyedView::new(
            "folders",
            NavigationViewItem::new().tag("folders").selects_on_invoked(false).is_expanded(true).slots([
                SlotView::new(NavigationViewItemSlot::Content, t!("gallery.section.folders").to_string()),
                SlotView::new(NavigationViewItemSlot::Icon, SymbolIcon::new().symbol(Symbol::Folder)),
                SlotView::collection(NavigationViewItemSlot::MenuItems, folders),
            ]),
        );
        let page: View = match self.current() {
            Some(a) => self.viewer_view(a, cx),
            None if self.section == Section::Places => self.places_page(cx),
            None => self.page(cx),
        };
        NavigationView::new()
            .pane_display_mode(NavigationViewPaneDisplayMode::Left)
            .is_settings_visible(false)
            .is_back_button_visible(NavigationViewBackButtonVisible::Collapsed)
            .is_pane_toggle_button_visible(false)
            .open_pane_length(PANE)
            .on_selected_tag_changed(cx.callback(Msg::Nav))
            .slots([
                SlotView::collection(
                    NavigationViewSlot::MenuItems,
                    [
                        item("library", t!("gallery.section.library"), Symbol::Pictures),
                        item("favorites", t!("gallery.section.favorites"), Symbol::Favorite),
                        item("places", t!("gallery.section.places"), Symbol::MapPin),
                        item("albums", t!("gallery.section.albums"), Symbol::Library),
                        folder_root,
                        item("deleted", t!("gallery.section.deleted"), Symbol::Delete),
                    ],
                ),
                SlotView::new(NavigationViewSlot::Content, page),
            ])
    }

    fn page(&self, cx: &mut ViewContext<Self>) -> View {
        let title = match &self.section {
            _ if !self.query.trim().is_empty() => t!("gallery.search.title", query = self.query.trim()),
            Section::Library => t!("gallery.section.library").into(),
            Section::Favorites => t!("gallery.section.favorites").into(),
            Section::Places => t!("gallery.section.places").into(),
            Section::Albums => t!("gallery.section.albums").into(),
            Section::Album(_, n) => n.clone(),
            Section::Folder(l, _) => l.name.clone(),
            Section::Deleted => t!("gallery.section.deleted").into(),
        };
        let timeline_like = matches!(self.section, Section::Library | Section::Favorites | Section::Folder(..));
        let commands: View = match self.section {
            Section::Albums => Button::new().style(ButtonStyle::Accent).on_click(cx.message(Msg::AskNewAlbum)).content(t!("gallery.album.new")).into(),
            _ => StackPanel::new()
                .orientation(Orientation::Horizontal)
                .spacing(12.0)
                .children((
                    TextBlock::new().text(t!("gallery.toolbar.size")).vertical_alignment(VerticalAlignment::Center),
                    Slider::new().width(120.0).minimum(120.0).maximum(320.0).step_frequency(10.0).value(self.row_h).on_value_changed(cx.callback(Msg::RowHeight)),
                    Button::new().on_click(cx.message(Msg::Refresh)).content(t!("common.refresh")),
                ))
                .into(),
        };
        let header = Grid::new()
            .columns([GridLength::STAR, GridLength::Auto])
            .margin(band(ui::TOP, 0.0))
            .children((
                TextBlock::new().text(title).font_size(28.0).font_weight(FontWeight::SEMI_BOLD).text_trimming(TextTrimming::CharacterEllipsis),
                Border::new().grid_column(1).vertical_alignment(VerticalAlignment::Center).content(commands),
            ));
        let sub: View = match &self.section {
            Section::Folder(l, dir) => {
                let mut crumbs = vec![l.name.clone()];
                crumbs.extend(dir.split('/').filter(|p| !p.is_empty()).map(String::from));
                let subdirs: Vec<KeyedView> = self
                    .subdirs
                    .iter()
                    .map(|e| KeyedView::new(e.path.clone(), Button::new().on_click(cx.message(Msg::OpenDir(e.path.clone()))).content(e.name.clone())))
                    .collect();
                StackPanel::new()
                    .spacing(10.0)
                    .children((
                        BreadcrumbBar::new().items_source(crumbs).on_item_clicked(cx.callback(Msg::Crumb)),
                        StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).keyed_children(subdirs),
                        self.kind_bar(cx),
                    ))
                    .into()
            }
            Section::Library | Section::Favorites => self.kind_bar(cx),
            Section::Deleted => TextBlock::new().text(t!("gallery.deleted.note")).opacity(0.75).into(),
            Section::Album(..) => TextBlock::new().text(t!("gallery.album.items", n = self.assets.len())).opacity(0.75).into(),
            Section::Albums | Section::Places => View::empty(),
        };
        let notices = StackPanel::new().spacing(4.0).children((
            InfoBar::new().is_open(self.error.is_some()).severity(InfoBarSeverity::Error).title(t!("common.error_title")).message(self.error.clone().unwrap_or_default()).on_closed(cx.message(Msg::DismissInfo)),
            InfoBar::new().is_open(self.info.is_some() && self.error.is_none()).severity(InfoBarSeverity::Success).title(self.info.clone().unwrap_or_default()).on_closed(cx.message(Msg::DismissInfo)),
        ));
        let body: View = if self.section == Section::Albums { self.albums_view(cx) } else { self.rows_view(timeline_like, cx) };
        let rail: View = if timeline_like && self.query.trim().is_empty() { self.rail(cx) } else { View::empty() };
        let page = Grid::new()
            .rows([GridLength::Auto, GridLength::Auto, GridLength::Auto, GridLength::STAR])
            .columns([GridLength::STAR, GridLength::Auto])
            .children((
                Border::new().grid_column_span(2).content(header),
                Border::new().grid_row(1).margin(band(8.0, 4.0)).content(sub),
                Border::new().grid_row(2).margin(band(0.0, 4.0)).content(notices),
                ScrollViewer::new().grid_row(3).content(body),
                Border::new().grid_row(1).grid_column(1).grid_row_span(3).content(rail),
                ContentDialog::new()
                    .is_open(self.new_album.is_some())
                    .title(t!("gallery.album.new"))
                    .primary_button_text(t!("common.create"))
                    .close_button_text(t!("common.cancel"))
                    .is_primary_button_enabled(self.new_album.as_deref().is_some_and(|n| !n.trim().is_empty()))
                    .on_closed(cx.callback(Msg::NewAlbumClosed))
                    .content(TextBox::new().placeholder_text(t!("gallery.album.name_placeholder")).text(self.new_album.clone().unwrap_or_default()).on_text_changed(cx.callback(Msg::NewAlbumName))),
            ));
        Border::new()
            .background(Color::transparent()) // hit-testable, so drops land anywhere on the page
            .drop_policy(DragDropPolicy::new().storage_items(DragDropAction::new(DragDropOperation::Copy).caption(t!("gallery.import.drop_caption"))))
            .on_drop(cx.callback(Msg::Drop))
            .content(page)
            .into()
    }

    fn places_page(&self, cx: &mut ViewContext<Self>) -> View {
        let total: u64 = self.months.iter().map(|m| m.count).sum();
        let note = if self.loading && self.geo.is_empty() {
            t!("common.loading").to_string()
        } else {
            t!("gallery.places.summary", n = self.geo.len(), missing = total.saturating_sub(self.geo.len() as u64))
        };
        let header = StackPanel::new()
            .orientation(Orientation::Horizontal)
            .spacing(16.0)
            .margin(band(ui::TOP, ui::GAP))
            .children((
                TextBlock::new().text(t!("gallery.section.places")).font_size(28.0).font_weight(FontWeight::SEMI_BOLD),
                TextBlock::new().text(note).opacity(0.7).vertical_alignment(VerticalAlignment::Bottom).margin(Thickness::new(0.0, 0.0, 0.0, 6.0)),
            ));
        let notice = InfoBar::new()
            .is_open(self.error.is_some() || self.info.is_some())
            .severity(if self.error.is_some() { InfoBarSeverity::Error } else { InfoBarSeverity::Success })
            .title(self.error.clone().or(self.info.clone()).unwrap_or_default())
            .on_closed(cx.message(Msg::DismissInfo))
            .margin(Thickness::new(ui::INSET, ui::INSET, ui::INSET, 0.0))
            .vertical_alignment(VerticalAlignment::Top);
        let zoom_btn = |label: &str, name: &str, msg: Msg| -> View {
            Button::new().width(40.0).height(36.0).automation_name(name.to_string()).on_click(cx.message(msg)).content(label.to_string()).into()
        };
        let controls = StackPanel::new()
            .spacing(4.0)
            .horizontal_alignment(HorizontalAlignment::Right)
            .vertical_alignment(VerticalAlignment::Bottom)
            .margin(Thickness::new(0.0, 0.0, ui::INSET, 32.0))
            .children((
                zoom_btn("+", t!("gallery.places.zoom_in"), Msg::Zoom(1)),
                zoom_btn("−", t!("gallery.places.zoom_out"), Msg::Zoom(-1)),
                zoom_btn("⤢", t!("gallery.places.fit_all"), Msg::FitAll),
            ));
        let attribution = TextBlock::new()
            .text(t!("gallery.places.attribution"))
            .font_size(11.0)
            .opacity(0.6)
            .horizontal_alignment(HorizontalAlignment::Right)
            .vertical_alignment(VerticalAlignment::Bottom)
            .margin(Thickness::new(0.0, 0.0, 8.0, 6.0));
        let map = Border::new().border_thickness(Thickness::new(0.0, 1.0, 0.0, 0.0)).border_brush(ThemeBrush::CardStroke).content(Grid::new().children((
            self.map_surface(cx),
            controls,
            attribution,
            notice,
        )));
        Grid::new()
            .rows([GridLength::Auto, GridLength::STAR])
            .columns([GridLength::STAR, GridLength::Pixel(PLACE_PANEL)])
            .children((
                Border::new().grid_column_span(2).content(header),
                Border::new().grid_row(1).content(map),
                Border::new()
                    .grid_row(1)
                    .grid_column(1)
                    .border_thickness(Thickness::new(1.0, 1.0, 0.0, 0.0))
                    .border_brush(ThemeBrush::CardStroke)
                    .content(self.place_panel(cx)),
            ))
            .into()
    }

    /// Basemap tiles and photo pins on a Canvas; dragging the background pans.
    fn map_surface(&self, cx: &mut ViewContext<Self>) -> View {
        let (mw, mh) = self.map_size();
        let ww = geo::world(self.zoom);
        let (ox, oy) = (self.center.0 * ww - mw / 2.0, self.center.1 * ww - mh / 2.0);
        // Whole-pixel positions so neighbouring tiles meet without seams.
        let tiles: Vec<KeyedView> = geo::tiles(self.zoom, self.center, mw, mh)
            .into_iter()
            .filter_map(|(x, tx, y, left, top)| {
                let img = self.tiles.get(&(self.zoom, x, y))?;
                Some(KeyedView::new(
                    format!("t{}-{tx}-{y}", self.zoom),
                    Image::new().source_data(img.clone()).width(geo::TILE).height(geo::TILE).canvas_left(left.round()).canvas_top(top.round()),
                ))
            })
            .collect();
        let mut kids: Vec<KeyedView> = vec![];
        // After zooming in, the selection may span several pins; mark all of them.
        let picked: HashSet<&str> = if self.place.is_some() { self.assets.iter().map(|a| a.id.as_str()).collect() } else { HashSet::new() };
        for (ci, c) in self.clusters.iter().enumerate() {
            // Nearest copy of the point across the antimeridian.
            let mut sx = c.x * ww - ox;
            sx -= ((sx - mw / 2.0) / ww).round() * ww;
            let sy = c.y * ww - oy;
            if sx < -60.0 || sx > mw + 60.0 || sy < -60.0 || sy > mh + 60.0 {
                continue;
            }
            let cover = &self.geo[c.members[0]];
            let on = c.members.iter().any(|&m| picked.contains(self.geo[m].id.as_str()));
            let label = geo::place_label(c.members.iter().map(|&m| self.geo[m].path.as_str()));
            let s = if c.members.len() >= 10 { 60.0 } else { 48.0 };
            let pic: View = match self.thumbs.get(&cover.id) {
                Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).into(),
                None => Border::new().background(ThemeBrush::CardBackground).into(),
            };
            let frame = Border::new()
                .margin(Thickness::new(-11.0, -5.0, -11.0, -6.0)) // cancel the Button template padding
                .corner_radius(CornerRadius::uniform(8.0))
                .border_thickness(Thickness::uniform(if on { 3.0 } else { 2.0 }))
                .border_brush(if on { ACCENT } else { Color::rgb(255, 255, 255) })
                .background(Color::rgb(40, 40, 40))
                .content(pic);
            let key = &cover.id;
            kids.push(KeyedView::new(
                format!("p-{key}"),
                Button::new()
                    .style(ButtonStyle::Subtle)
                    .width(s)
                    .height(s)
                    .horizontal_content_alignment(HorizontalAlignment::Stretch)
                    .vertical_content_alignment(VerticalAlignment::Stretch)
                    .automation_name(t!("gallery.places.cluster", place = label, n = c.members.len()))
                    .on_click(cx.message(Msg::PickPlace(ci)))
                    .canvas_left(sx - s / 2.0)
                    .canvas_top(sy - s / 2.0)
                    .content(frame),
            ));
            kids.push(KeyedView::new(
                format!("n-{key}"),
                Border::new()
                    .background(if on { ACCENT } else { Color::rgb(255, 255, 255) })
                    .corner_radius(CornerRadius::uniform(11.0))
                    .padding(Thickness::xy(7.0, 1.0))
                    .canvas_left(sx + s / 2.0 - 16.0)
                    .canvas_top(sy - s / 2.0 - 11.0)
                    .content(TextBlock::new().text(c.members.len().to_string()).font_size(12.0).font_weight(FontWeight::SEMI_BOLD).foreground(Color::rgb(17, 17, 17))),
            ));
            kids.push(KeyedView::new(
                format!("l-{key}"),
                Border::new().width(140.0).canvas_left(sx - 70.0).canvas_top(sy + s / 2.0 + 4.0).content(
                    TextBlock::new()
                        .text(label)
                        .horizontal_alignment(HorizontalAlignment::Center)
                        .text_trimming(TextTrimming::CharacterEllipsis)
                        .font_size(12.0)
                        .font_weight(FontWeight::SEMI_BOLD)
                        .foreground(Color::rgb(255, 255, 255)),
                ),
            ));
        }
        Border::new()
            .background(Color::rgb(0x1a, 0x1c, 0x1f)) // hit-testable water colour under the tiles
            .on_pointer_pressed(cx.callback(Msg::MapDown))
            .on_pointer_moved(cx.callback(Msg::MapMove))
            .on_pointer_released(cx.callback(|_: PointerEventInfo| Msg::MapUp))
            .on_pointer_exited(cx.callback(|_: PointerEventInfo| Msg::MapUp))
            .on_pointer_capture_lost(cx.message(Msg::MapUp))
            .on_pointer_canceled(cx.message(Msg::MapUp))
            .content(
                ScrollViewer::new() // clips the canvases to the map area
                    .horizontal_scroll_bar_visibility(ScrollBarVisibility::Disabled)
                    .vertical_scroll_bar_visibility(ScrollBarVisibility::Disabled)
                    .content(Grid::new().width(mw).height(mh).children((
                        // The OSM style is light; dimming the whole layer over the dark water keeps the photos the brightest thing.
                        Canvas::new().opacity(0.45).keyed_children(tiles),
                        Canvas::new().keyed_children(kids),
                    ))),
            )
            .into()
    }

    fn place_panel(&self, cx: &mut ViewContext<Self>) -> View {
        let hint = |text: &str| -> View {
            TextBlock::new().text(text.to_string()).text_wrapping(TextWrapping::Wrap).opacity(0.75).margin(Thickness::new(ui::PANEL, 20.0, ui::PANEL, 0.0)).into()
        };
        if self.place.is_none() || self.assets.is_empty() {
            return match () {
                _ if self.loading && self.geo.is_empty() => hint(t!("common.loading")),
                _ if self.geo.is_empty() => hint(t!("gallery.places.none")),
                _ => hint(t!("gallery.places.hint")),
            };
        }
        let day = |a: &Asset| a.taken_at.as_deref().unwrap_or("").get(..10).unwrap_or("").replace('-', "/");
        let (newest, oldest) = (day(&self.assets[0]), day(self.assets.last().unwrap()));
        let span = if newest == oldest { newest } else { format!("{oldest} – {newest}") };
        let title = geo::place_label(self.assets.iter().map(|a| a.path.as_str()));
        let head = Grid::new().columns([GridLength::STAR, GridLength::Auto]).margin(Thickness::new(ui::PANEL, 20.0, 12.0, ui::GAP)).children((
            StackPanel::new().spacing(2.0).children((
                TextBlock::new().text(title).font_size(20.0).font_weight(FontWeight::SEMI_BOLD).text_trimming(TextTrimming::CharacterEllipsis),
                TextBlock::new().text(t!("gallery.places.span", span = span, n = self.assets.len())).opacity(0.7).font_size(13.0),
            )),
            Button::new().grid_column(1).style(ButtonStyle::Subtle).vertical_alignment(VerticalAlignment::Top).automation_name(t!("common.close")).on_click(cx.message(Msg::ClosePlace)).content("✕"),
        ));
        let mut groups: Vec<(String, Vec<usize>)> = vec![];
        for (i, a) in self.assets.iter().enumerate() {
            let d = a.taken_at.as_deref().unwrap_or("").get(..10).unwrap_or("").to_string();
            match groups.last_mut() {
                Some((g, v)) if *g == d => v.push(i),
                _ => groups.push((d, vec![i])),
            }
        }
        let mut rows: Vec<KeyedView> = vec![];
        for (d, idx) in &groups {
            rows.push(KeyedView::new(
                format!("h-{d}"),
                TextBlock::new().text(t!("gallery.timeline.day", day = api::day_label(d), n = idx.len())).font_weight(FontWeight::SEMI_BOLD).margin(Thickness::new(0.0, 10.0, 0.0, 8.0)),
            ));
            let aspects: Vec<f64> = idx.iter().map(|&i| self.assets[i].aspect()).collect();
            for (r, (start, end, h)) in justify(&aspects, PLACE_PANEL - 2.0 * ui::PANEL, 96.0, 3.0).into_iter().enumerate() {
                let tiles: Vec<KeyedView> = idx[start..end].iter().map(|&i| KeyedView::new(self.assets[i].id.clone(), self.tile(i, h, cx))).collect();
                rows.push(KeyedView::new(format!("r-{d}-{r}"), StackPanel::new().orientation(Orientation::Horizontal).spacing(3.0).margin(Thickness::new(0.0, 0.0, 0.0, 3.0)).keyed_children(tiles)));
            }
        }
        Grid::new()
            .rows([GridLength::Auto, GridLength::STAR])
            .children((head, ScrollViewer::new().grid_row(1).content(StackPanel::new().margin(Thickness::new(ui::PANEL, 0.0, ui::PANEL, ui::BOTTOM)).keyed_children(rows))))
            .into()
    }

    fn kind_bar(&self, cx: &mut ViewContext<Self>) -> View {
        SelectorBar::new()
            .margin(Thickness::new(-12.0, 0.0, 0.0, 0.0)) // align item text with the page title
            .on_selected_text_changed(cx.callback(Msg::Kind))
            .collection_slot(
                SelectorBarSlot::Items,
                [
                    KeyedView::new("all", SelectorBarItem::new().text(t!("gallery.kind.all")).is_selected(self.kind == Kind::All)),
                    KeyedView::new("image", SelectorBarItem::new().text(t!("gallery.kind.image")).is_selected(self.kind == Kind::Image)),
                    KeyedView::new("video", SelectorBarItem::new().text(t!("gallery.kind.video")).is_selected(self.kind == Kind::Video)),
                ],
            )
            .into()
    }

    fn rows_view(&self, timeline_like: bool, cx: &mut ViewContext<Self>) -> View {
        if self.assets.is_empty() {
            let text = match &self.section {
                _ if self.loading => t!("common.loading"),
                _ if !self.query.trim().is_empty() => t!("gallery.empty.search"),
                Section::Favorites => t!("gallery.empty.favorites"),
                Section::Album(..) => t!("gallery.empty.album"),
                Section::Deleted => t!("gallery.empty.deleted"),
                Section::Folder(..) => t!("gallery.empty.folder"),
                _ => t!("gallery.empty.library"),
            };
            return TextBlock::new().text(text).text_wrapping(TextWrapping::Wrap).opacity(0.8).margin(band(16.0, 0.0)).into();
        }
        let rail = if timeline_like && self.query.trim().is_empty() { RAIL } else { 0.0 };
        let right = if rail > 0.0 { 8.0 } else { ui::EDGE }; // the month rail brings its own margin
        let avail = (self.width - PANE - ui::EDGE - right - rail - 20.0).max(320.0);
        // Group consecutive assets (already newest-first) by day.
        let mut groups: Vec<(String, Vec<usize>)> = vec![];
        for (i, a) in self.assets.iter().enumerate() {
            let day = a.taken_at.as_deref().unwrap_or("").get(..10).unwrap_or("").to_string();
            match groups.last_mut() {
                Some((d, v)) if *d == day => v.push(i),
                _ => groups.push((day, vec![i])),
            }
        }
        let mut children: Vec<KeyedView> = vec![];
        for (day, idx) in &groups {
            let label = t!("gallery.timeline.day", day = api::day_label(day), n = idx.len());
            children.push(KeyedView::new(format!("h-{day}"), TextBlock::new().text(label).font_size(16.0).font_weight(FontWeight::SEMI_BOLD).margin(Thickness::new(0.0, 14.0, 0.0, 8.0))));
            let aspects: Vec<f64> = idx.iter().map(|&i| self.assets[i].aspect()).collect();
            for (r, (start, end, h)) in justify(&aspects, avail, self.row_h, GAP).into_iter().enumerate() {
                let tiles: Vec<KeyedView> = idx[start..end].iter().map(|&i| KeyedView::new(self.assets[i].id.clone(), self.tile(i, h, cx))).collect();
                children.push(KeyedView::new(format!("r-{day}-{r}"), StackPanel::new().orientation(Orientation::Horizontal).spacing(GAP).margin(Thickness::new(0.0, 0.0, 0.0, GAP)).keyed_children(tiles)));
            }
        }
        if !self.next.is_empty() {
            children.push(KeyedView::new(
                "more",
                Button::new().margin(Thickness::new(0.0, 16.0, 0.0, 0.0)).is_enabled(!self.loading).on_click(cx.message(Msg::LoadMore)).content(t!("gallery.timeline.load_more")),
            ));
        }
        StackPanel::new().margin(Thickness::new(ui::EDGE, 0.0, right, ui::BOTTOM)).keyed_children(children).into()
    }

    fn tile(&self, i: usize, h: f64, cx: &mut ViewContext<Self>) -> View {
        let a = &self.assets[i];
        let w = (h * a.aspect()).floor();
        let pic: View = match self.thumbs.get(&a.id) {
            Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).into(),
            None => Border::new().background(ThemeBrush::CardBackground).into(),
        };
        let badge = |text: String, h_align| -> View {
            Border::new()
                .background(Color::argb(170, 0, 0, 0))
                .corner_radius(CornerRadius::uniform(4.0))
                .padding(Thickness::xy(6.0, 2.0))
                .margin(Thickness::uniform(6.0))
                .horizontal_alignment(h_align)
                .vertical_alignment(VerticalAlignment::Bottom)
                .content(TextBlock::new().text(text).foreground(Color::rgb(255, 255, 255)).font_size(12.0))
                .into()
        };
        let kind: View = if a.kind == "video" {
            let secs = a.duration_ms.unwrap_or(0) / 1000;
            badge(format!("▶ {}:{:02}", secs / 60, secs % 60), HorizontalAlignment::Left)
        } else {
            View::empty()
        };
        let fav: View = if self.favs.contains(&a.id) { badge("★".into(), HorizontalAlignment::Right) } else { View::empty() };
        Button::new()
            .style(ButtonStyle::Subtle)
            .resource_overrides(ResourceOverrides::new().set("ButtonPadding", Thickness::uniform(0.0)))
            .width(w)
            .height(h)
            .horizontal_content_alignment(HorizontalAlignment::Stretch)
            .vertical_content_alignment(VerticalAlignment::Stretch)
            .automation_name(a.name().to_string())
            .on_click(cx.message(Msg::Open(i)))
            // Cancel the Button template's default padding (11,5,11,6) so the photo fills the tile.
            .content(Grid::new().margin(Thickness::new(-11.0, -5.0, -11.0, -6.0)).children((pic, kind, fav)))
            .into()
    }

    /// Year/month rail: jumps the timeline to a month.
    fn rail(&self, cx: &mut ViewContext<Self>) -> View {
        let current = self.assets.first().and_then(|a| a.taken_at.as_deref()).and_then(|t| t.get(..7)).unwrap_or("");
        let mut items: Vec<KeyedView> = vec![];
        let mut year = "";
        for m in &self.months {
            let (y, mo) = (&m.month[..4], m.month[5..].trim_start_matches('0'));
            if y != year {
                year = y;
                items.push(KeyedView::new(format!("y{y}"), TextBlock::new().text(y.to_string()).font_weight(FontWeight::SEMI_BOLD).font_size(12.0).margin(Thickness::new(0.0, 10.0, 0.0, 2.0)).horizontal_alignment(HorizontalAlignment::Center)));
            }
            let on = m.month == current;
            items.push(KeyedView::new(
                m.month.clone(),
                Button::new()
                    .style(if on { ButtonStyle::Accent } else { ButtonStyle::Subtle })
                    .resource_overrides(ResourceOverrides::new().set("ButtonPadding", Thickness::xy(8.0, 2.0)))
                    .horizontal_alignment(HorizontalAlignment::Center)
                    .automation_name(t!("gallery.rail.month_name", year = y, month = mo, n = m.count))
                    .on_click(cx.message(Msg::Jump(m.cursor.clone())))
                    .content(TextBlock::new().text(t!("gallery.rail.month", month = mo)).font_size(12.0)),
            ));
        }
        ScrollViewer::new()
            .width(RAIL)
            .content(StackPanel::new().spacing(2.0).margin(Thickness::new(0.0, 4.0, 8.0, 16.0)).keyed_children(items))
            .into()
    }

    fn albums_view(&self, cx: &mut ViewContext<Self>) -> View {
        if self.albums.is_empty() {
            return TextBlock::new().text(t!("gallery.album.none")).opacity(0.8).margin(band(16.0, 0.0)).into();
        }
        let cards: Vec<KeyedView> = self
            .albums
            .iter()
            .map(|al| {
                let cover: View = match al.cover_id.as_ref().and_then(|c| self.thumbs.get(c)) {
                    Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).height(170.0).into(),
                    None => Border::new().background(ThemeBrush::CardBackground).height(170.0).into(),
                };
                let card = Button::new()
                    .style(ButtonStyle::Subtle)
                    .width(220.0)
                    .horizontal_alignment(HorizontalAlignment::Left) // keep the cover on the page edge, not centered in the 232px cell
                    .resource_overrides(ResourceOverrides::new().set("ButtonPadding", Thickness::uniform(6.0)))
                    .horizontal_content_alignment(HorizontalAlignment::Stretch)
                    .automation_name(al.name.clone())
                    .on_click(cx.message(Msg::Nav(Some(format!("album:{}", al.id)))))
                    .content(StackPanel::new().spacing(4.0).children((
                        cover,
                        TextBlock::new().text(al.name.clone()).font_weight(FontWeight::SEMI_BOLD).text_trimming(TextTrimming::CharacterEllipsis),
                        TextBlock::new().text(t!("gallery.album.items", n = al.count)).opacity(0.7),
                    )));
                KeyedView::new(al.id.clone(), card)
            })
            .collect();
        VariableSizedWrapGrid::new()
            .orientation(Orientation::Horizontal)
            .item_width(232.0)
            .item_height(244.0)
            .margin(Thickness::new(ui::EDGE - 12.0, 0.0, ui::EDGE, ui::BOTTOM)) // card = 1px border + WinUI's 11px default button padding (the override above doesn't apply)
            .keyed_children(cards)
            .into()
    }

    fn viewer_view(&self, a: &Asset, cx: &mut ViewContext<Self>) -> View {
        let i = self.viewer.unwrap_or(0);
        let deleted = self.section == Section::Deleted;
        let fav = self.favs.contains(&a.id);
        let info = StackPanel::new().vertical_alignment(VerticalAlignment::Center).children((
            TextBlock::new().text(a.name().to_string()).font_weight(FontWeight::SEMI_BOLD),
            TextBlock::new().text(format!("{} · {}", a.taken_at.as_deref().map(api::fmt_time).unwrap_or_default(), a.path)).opacity(0.7).font_size(12.0).text_trimming(TextTrimming::CharacterEllipsis),
        ));
        let actions: View = if deleted {
            StackPanel::new()
                .orientation(Orientation::Horizontal)
                .spacing(8.0)
                .children((
                    Button::new().style(ButtonStyle::Accent).on_click(cx.message(Msg::Restore)).content(t!("gallery.viewer.restore")),
                    Button::new().on_click(cx.message(Msg::AskPurge)).content(t!("gallery.viewer.purge")),
                ))
                .into()
        } else {
            StackPanel::new()
                .orientation(Orientation::Horizontal)
                .spacing(8.0)
                .children((
                    if a.kind == "video" { Button::new().style(ButtonStyle::Accent).on_click(cx.message(Msg::PlayVideo)).content(t!("gallery.viewer.play")).into() } else { View::empty() },
                    Button::new().on_click(cx.message(Msg::ToggleFav)).content(if fav { t!("gallery.viewer.fav_on") } else { t!("gallery.viewer.fav_off") }),
                    ComboBox::new().width(180.0).placeholder_text(t!("gallery.viewer.pick_album")).items_source(self.albums.iter().map(|al| al.name.clone())).selected_index(self.pick_album).on_selection_changed(cx.callback(Msg::PickAlbum)),
                    Button::new().is_enabled(self.pick_album.is_some()).on_click(cx.message(Msg::AddToAlbum)).content(t!("gallery.viewer.add_to_album")),
                    Button::new().on_click(cx.message(Msg::Delete)).content(t!("gallery.viewer.delete")),
                ))
                .into()
        };
        let bar = Grid::new()
            .columns([GridLength::Auto, GridLength::Auto, GridLength::Auto, GridLength::STAR, GridLength::Auto])
            .column_spacing(8.0)
            .margin(band(ui::TOP - 8.0, ui::GAP)) // 32px buttons sit where a 36px page title would
            .children((
                Button::new().on_click(cx.message(Msg::Close)).content(format!("← {}", t!("common.back"))),
                Button::new().grid_column(1).is_enabled(i > 0).automation_name(t!("gallery.viewer.prev")).on_click(cx.message(Msg::Step(-1))).content("‹"),
                Button::new().grid_column(2).is_enabled(i + 1 < self.assets.len()).automation_name(t!("gallery.viewer.next")).on_click(cx.message(Msg::Step(1))).content("›"),
                Border::new().grid_column(3).margin(Thickness::new(8.0, 0.0, 8.0, 0.0)).content(info),
                Border::new().grid_column(4).content(actions),
            ));
        let notice = InfoBar::new()
            .is_open(self.info.is_some() || self.error.is_some())
            .severity(if self.error.is_some() { InfoBarSeverity::Error } else { InfoBarSeverity::Informational })
            .title(self.error.clone().or(self.info.clone()).unwrap_or_default())
            .on_closed(cx.message(Msg::DismissInfo))
            .margin(band(0.0, 8.0));
        let big: View = match (&self.original, self.thumbs.get(&a.id)) {
            (Some((id, img)), _) if *id == a.id => Image::new().source_data(img.clone()).stretch(Stretch::Uniform).into(),
            (_, Some(img)) => Image::new().source_data(img.clone()).stretch(Stretch::Uniform).into(),
            _ => ProgressRing::new().is_indeterminate(true).width(48.0).height(48.0).into(),
        };
        Grid::new()
            .rows([GridLength::Auto, GridLength::Auto, GridLength::STAR])
            .children((
                bar,
                Border::new().grid_row(1).content(notice),
                Border::new().grid_row(2).margin(band(0.0, ui::BOTTOM)).content(big),
                ContentDialog::new()
                    .is_open(self.confirm_purge)
                    .title(t!("gallery.viewer.purge_title", name = a.name()))
                    .primary_button_text(t!("gallery.viewer.purge"))
                    .close_button_text(t!("common.cancel"))
                    .on_closed(cx.callback(Msg::PurgeClosed))
                    .content(TextBlock::new().text(t!("gallery.viewer.purge_body")).text_wrapping(TextWrapping::Wrap)),
            ))
            .into()
    }
}

/// Justified rows: returns (start, end, height) so each full row exactly fills `width`.
/// The last row keeps the target height instead of being stretched.
pub fn justify(aspects: &[f64], width: f64, target: f64, gap: f64) -> Vec<(usize, usize, f64)> {
    let mut rows = vec![];
    let (mut start, mut sum) = (0, 0.0);
    for (i, a) in aspects.iter().enumerate() {
        sum += a;
        let n = (i - start + 1) as f64;
        if sum * target + gap * (n - 1.0) >= width {
            rows.push((start, i + 1, (width - gap * (n - 1.0)) / sum));
            start = i + 1;
            sum = 0.0;
        }
    }
    if start < aspects.len() {
        rows.push((start, aspects.len(), target));
    }
    rows
}

#[cfg(test)]
mod tests {
    use super::justify;
    #[test]
    fn rows_fill_width() {
        let rows = justify(&[1.5, 1.0, 0.75, 1.5, 1.5, 1.0], 800.0, 200.0, 4.0);
        let (s, e, h) = rows[0];
        let used: f64 = [1.5, 1.0, 0.75, 1.5, 1.5, 1.0][s..e].iter().map(|a| a * h).sum::<f64>() + 4.0 * (e - s - 1) as f64;
        assert!((used - 800.0).abs() < 0.01 && h <= 200.0);
        assert_eq!(rows.last().unwrap().1, 6);
        assert_eq!(justify(&[], 800.0, 200.0, 4.0), vec![]);
    }
}
