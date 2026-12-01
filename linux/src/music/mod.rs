//! 音樂 (design frames 06–15), laid out and behaving like the Mac app's Music pages: a sidebar of
//! places and playlists, pages pushed with back and forward, the player capsule floating over the
//! page, 正在播放 / 歌詞 / 待播清單 in a column beside it, and full-screen lyrics.

pub mod model;
mod mpris;
mod now;
mod pages;
mod player;
mod table;

use crate::api::{self, R, Session};
use crate::ui;
use adw::prelude::*;
use gtk::{gio, glib};
use model::*;
pub use player::player;
use std::cell::{Cell, RefCell};
use std::collections::{HashMap, HashSet};
use std::rc::Rc;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum List {
    All,
    Lossless,
    Favorites,
    Recent,
    Top,
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum Route {
    Home,
    Radio,
    Albums,
    Album(String),
    Artists,
    Artist(String),
    Songs(List),
    Playlists,
    Playlist(String),
    Search(String),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Pane {
    NowPlaying,
    Lyrics,
    Queue,
}

/// What the music pages show, kept for the session so a page drawn again shows at once.
#[derive(Default)]
pub struct Cache {
    pub summary: Option<Summary>,
    pub albums: Vec<Album>,
    pub artists: Vec<Artist>,
    pub tracks: Vec<Track>,
    pub playlists: Vec<Playlist>,
    pub recent: Vec<Track>,
    pub top: Vec<Track>,
    pub favorites: Vec<Track>,
    pub album_details: HashMap<String, AlbumDetail>,
    pub artist_details: HashMap<String, ArtistDetail>,
    pub artist_tracks: HashMap<String, Vec<Track>>,
    pub playlist_details: HashMap<String, PlaylistDetail>,
    /// 早晨 … 週末 stations with their songs.
    pub slots: Vec<(String, Vec<Track>)>,
    /// 那年常聽 and 今年常聽.
    pub years: Vec<Mix>,
    pub search: HashMap<String, Vec<Track>>,
}

pub struct Ctx {
    pub s: Session,
    pub win: adw::ApplicationWindow,
    pub cache: RefCell<Cache>,
    /// Keys fetched or on their way; a key leaves on failure so the next visit tries again.
    fetched: RefCell<HashSet<String>>,
    in_flight: RefCell<HashSet<String>>,
    history: RefCell<(Vec<Route>, usize)>,
    holder: adw::Bin,
    page_view: adw::ToolbarView,
    back: gtk::Button,
    forward: gtk::Button,
    search: gtk::SearchEntry,
    /// Set while the entry's text is changed by navigation, not typing.
    quiet_search: Cell<bool>,
    sidebar: gtk::ListBox,
    upload: gtk::Button,
    split: adw::OverlaySplitView,
    pane_holder: adw::Bin,
    pane: Cell<Option<Pane>>,
    outer: gtk::Stack,
    /// The cache changed: sidebar playlists and anything else outside the page redraw.
    pub data: ui::Listeners,
    /// The pane or the stage opened or closed.
    pub layout: ui::Listeners,
}

pub type M = Rc<Ctx>;

// shortcut: Ctx and its widgets hold each other, so signing out leaks one music view; rebuild-free logout is rare.
pub fn build(s: &Session, win: &adw::ApplicationWindow) -> gtk::Widget {
    let p = player();
    p.set_session(s);
    mpris::start();

    // Sidebar
    let sidebar = gtk::ListBox::builder()
        .css_classes(["navigation-sidebar", "music-sidebar"])
        .build();
    let side_view = adw::ToolbarView::new();
    side_view.add_top_bar(
        &adw::HeaderBar::builder()
            .title_widget(&adw::WindowTitle::new("音樂", ""))
            .show_end_title_buttons(false)
            .build(),
    );
    side_view.set_content(Some(
        &gtk::ScrolledWindow::builder()
            .hscrollbar_policy(gtk::PolicyType::Never)
            .child(&sidebar)
            .build(),
    ));
    let nav = adw::NavigationSplitView::builder()
        .min_sidebar_width(220.0)
        .max_sidebar_width(260.0)
        .build();
    nav.set_sidebar(Some(
        &adw::NavigationPage::builder()
            .title("音樂")
            .child(&side_view)
            .build(),
    ));

    // Header: back and forward, then the search across the top.
    let header = adw::HeaderBar::new();
    let back = ui::icon_button("go-previous-symbolic", "上一頁");
    let forward = ui::icon_button("go-next-symbolic", "下一頁");
    header.pack_start(&back);
    header.pack_start(&forward);
    let search = gtk::SearchEntry::builder()
        .placeholder_text("搜尋歌曲、專輯、演出者")
        .width_request(300)
        .build();
    header.set_title_widget(Some(&search));
    let upload = ui::icon_button("nc-upload-symbolic", "上傳音樂");
    upload.set_visible(false);
    header.pack_end(&upload);

    let holder = adw::Bin::builder().vexpand(true).build();
    let main = gtk::Overlay::builder().child(&holder).build();
    let page_view = adw::ToolbarView::new();
    page_view.add_top_bar(&header);
    page_view.set_content(Some(&main));

    let pane_holder = adw::Bin::new();
    let split = adw::OverlaySplitView::builder()
        .sidebar_position(gtk::PackType::End)
        .content(&page_view)
        .sidebar(&pane_holder)
        .show_sidebar(false)
        // Only the pane buttons show it; left unpinned, widening the window would bring it back empty.
        .pin_sidebar(true)
        .min_sidebar_width(320.0)
        .max_sidebar_width(360.0)
        .sidebar_width_fraction(0.28)
        .build();
    split.add_css_class("music-split");
    let split_layer = gtk::Overlay::builder().child(&split).build();
    nav.set_content(Some(
        &adw::NavigationPage::builder()
            .title("音樂")
            .child(&split_layer)
            .build(),
    ));

    let outer = gtk::Stack::builder()
        .transition_type(gtk::StackTransitionType::Crossfade)
        .build();
    outer.add_css_class("music");
    outer.add_named(&nav, Some("main"));

    let m: M = Rc::new(Ctx {
        s: s.clone(),
        win: win.clone(),
        cache: RefCell::default(),
        fetched: RefCell::default(),
        in_flight: RefCell::default(),
        history: RefCell::new((vec![Route::Home], 0)),
        holder,
        page_view: page_view.clone(),
        back: back.clone(),
        forward: forward.clone(),
        search: search.clone(),
        quiet_search: Cell::new(false),
        sidebar,
        upload: upload.clone(),
        split,
        pane_holder,
        pane: Cell::new(None),
        outer: outer.clone(),
        data: ui::Listeners::default(),
        layout: ui::Listeners::default(),
    });

    let o = outer.clone();
    *p.notify.borrow_mut() = Some(Box::new(move |t: &str| ui::toast(&o, t)));
    let capsule = ui::glass(&now::capsule(&m), &m.holder);
    main.add_overlay(&capsule);
    outer.add_named(&now::stage(&m), Some("stage"));

    let m2 = m.clone();
    back.connect_clicked(move |_| m2.go_back());
    let m2 = m.clone();
    forward.connect_clicked(move |_| m2.go_forward());
    // Mouse back and forward buttons.
    let click = gtk::GestureClick::builder().button(0).build();
    let m2 = m.clone();
    click.connect_pressed(move |g, _, _, _| match g.current_button() {
        8 => m2.go_back(),
        9 => m2.go_forward(),
        _ => {}
    });
    page_view.add_controller(click);
    let keys = gtk::ShortcutController::new();
    keys.set_scope(gtk::ShortcutScope::Managed);
    let m2 = m.clone();
    keys.add_shortcut(gtk::Shortcut::new(
        gtk::ShortcutTrigger::parse_string("<Alt>Left"),
        Some(gtk::CallbackAction::new(move |_, _| {
            m2.go_back();
            glib::Propagation::Stop
        })),
    ));
    let m2 = m.clone();
    keys.add_shortcut(gtk::Shortcut::new(
        gtk::ShortcutTrigger::parse_string("<Alt>Right"),
        Some(gtk::CallbackAction::new(move |_, _| {
            m2.go_forward();
            glib::Propagation::Stop
        })),
    ));
    let s2 = search.clone();
    keys.add_shortcut(gtk::Shortcut::new(
        gtk::ShortcutTrigger::parse_string("<Control>f"),
        Some(gtk::CallbackAction::new(move |_, _| {
            s2.grab_focus();
            glib::Propagation::Stop
        })),
    ));
    let pl = p.clone();
    keys.add_shortcut(gtk::Shortcut::new(
        gtk::ShortcutTrigger::parse_string("<Control>space"),
        Some(gtk::CallbackAction::new(move |_, _| {
            pl.toggle();
            glib::Propagation::Stop
        })),
    ));
    outer.add_controller(keys);

    // Typing searches after a pause, so the NAS isn't asked on every key.
    let m2 = m.clone();
    search.connect_search_changed(move |e| {
        if m2.quiet_search.get() {
            return;
        }
        let q = e.text().trim().to_string();
        if q.is_empty() {
            if matches!(m2.route(), Route::Search(_)) {
                m2.go_back();
            }
            return;
        }
        let r = Route::Search(q);
        if matches!(m2.route(), Route::Search(_)) {
            m2.replace(r)
        } else {
            m2.navigate(r)
        }
    });
    let m2 = m.clone();
    upload.connect_clicked(move |_| pick_upload(&m2));

    setup_sidebar(&m);
    m.load_basics();
    p.load_favs();
    m.render(None);

    // A floating column also closes on a click outside it; the pane buttons follow.
    let weak = Rc::downgrade(&m);
    m.split.connect_show_sidebar_notify(move |sp| {
        if let Some(m) = weak
            .upgrade()
            .filter(|m| !sp.shows_sidebar() && m.pane.get().is_some())
        {
            m.pane.set(None);
            m.layout.emit();
        }
    });
    // Too narrow for the page and the side column together: the column floats over the page
    // instead of widening the window.
    let bin = adw::BreakpointBin::builder()
        .child(&outer)
        .width_request(360)
        .height_request(320)
        .build();
    let narrow = adw::Breakpoint::new(
        adw::BreakpointCondition::parse("max-width: 1180sp").expect("valid breakpoint"),
    );
    narrow.add_setter(&m.split, "collapsed", Some(&true.to_value()));
    // The floating column would cover the capsule's pane buttons, so the capsule rises above it.
    let (c, from, to) = (capsule.clone(), main.clone(), split_layer.clone());
    narrow.connect_apply(move |_| {
        from.remove_overlay(&c);
        to.add_overlay(&c);
    });
    let (c, from, to) = (capsule, split_layer, main);
    narrow.connect_unapply(move |_| {
        from.remove_overlay(&c);
        to.add_overlay(&c);
    });
    bin.add_breakpoint(narrow);
    bin.upcast()
}

impl Ctx {
    pub fn route(&self) -> Route {
        let h = self.history.borrow();
        h.0[h.1].clone()
    }

    pub fn navigate(self: &Rc<Self>, r: Route) {
        if self.route() == r {
            return;
        }
        {
            let mut h = self.history.borrow_mut();
            let at = h.1 + 1;
            h.0.truncate(at);
            h.0.push(r);
            h.1 = at;
        }
        self.render(None);
    }

    fn replace(self: &Rc<Self>, r: Route) {
        {
            let mut h = self.history.borrow_mut();
            let at = h.1;
            h.0[at] = r;
        }
        self.render(None);
    }

    pub fn go_back(self: &Rc<Self>) {
        if self.history.borrow().1 == 0 {
            return;
        }
        self.history.borrow_mut().1 -= 1;
        self.render(None);
    }

    fn go_forward(self: &Rc<Self>) {
        {
            let mut h = self.history.borrow_mut();
            if h.1 + 1 >= h.0.len() {
                return;
            }
            h.1 += 1;
        }
        self.render(None);
    }

    /// Draws the current page; `keep` is the scroll position to return to when redrawing it.
    fn render(self: &Rc<Self>, keep: Option<f64>) {
        let route = self.route();
        let page = pages::build(self, &route);
        // A long song list scrolls by itself, so only the rows on screen are built.
        let content: gtk::Widget = if page.has_css_class("self-scroll") {
            page
        } else {
            gtk::ScrolledWindow::builder()
                .hscrollbar_policy(gtk::PolicyType::Never)
                .child(&page)
                .name("page-scroll")
                .build()
                .upcast()
        };
        content.add_css_class("music-page");
        self.holder.set_child(Some(&content));
        // The artist's photo runs up under a clear header (design frame 13).
        let clear = matches!(route, Route::Artist(_));
        self.page_view.set_extend_content_to_top_edge(clear);
        if clear {
            self.page_view.add_css_class("clear-top");
        } else {
            self.page_view.remove_css_class("clear-top");
        }
        if let (Some(v), Some(sw)) = (keep, self.scroller()) {
            // The page has no height until it is laid out.
            let adj = sw.vadjustment();
            glib::idle_add_local_once(move || adj.set_value(v));
        }
        let h = self.history.borrow();
        self.back.set_sensitive(h.1 > 0);
        self.forward.set_sensitive(h.1 + 1 < h.0.len());
        drop(h);
        if !matches!(route, Route::Search(_)) && !self.search.text().is_empty() {
            self.quiet_search.set(true);
            self.search.set_text("");
            self.quiet_search.set(false);
        } else if let Route::Search(q) = &route
            && self.search.text().trim() != q.as_str()
        {
            self.quiet_search.set(true);
            self.search.set_text(q);
            self.quiet_search.set(false);
        }
        select_side(self);
    }

    /// Redraws the page with new data, where the user had scrolled to.
    pub fn refresh(self: &Rc<Self>) {
        let keep = self.scroller().map(|s| s.vadjustment().value());
        self.render(keep);
    }

    /// The page's scrolling area: the page itself, or the one inside a self-scrolling page.
    fn scroller(&self) -> Option<gtk::ScrolledWindow> {
        let page = self.holder.child()?;
        if page.widget_name() == "page-scroll" {
            return page.downcast().ok();
        }
        let mut c = page.first_child();
        while let Some(w) = c {
            if w.widget_name() == "page-scroll" {
                return w.downcast().ok();
            }
            c = w.next_sibling();
        }
        None
    }

    pub fn loading(&self, key: &str) -> bool {
        self.in_flight.borrow().contains(key)
    }

    /// Fetches once per key; on success stores the result and redraws.
    pub fn fetch<T: Send + 'static>(
        self: &Rc<Self>,
        key: &str,
        work: impl FnOnce(Session) -> R<T> + Send + 'static,
        store: impl FnOnce(&mut Cache, T) + 'static,
    ) {
        if !self.fetched.borrow_mut().insert(key.to_string()) {
            return;
        }
        self.in_flight.borrow_mut().insert(key.to_string());
        let (m, key, s) = (self.clone(), key.to_string(), self.s.clone());
        ui::spawn(
            move || work(s),
            move |r| {
                m.in_flight.borrow_mut().remove(&key);
                match r {
                    Ok(v) => {
                        store(&mut m.cache.borrow_mut(), v);
                        m.changed();
                    }
                    Err(e) => {
                        m.fetched.borrow_mut().remove(&key);
                        ui::toast(&m.outer, &e);
                        m.refresh();
                    }
                }
            },
        );
    }

    /// The cache changed: redraw the page and whatever else shows it.
    pub fn changed(self: &Rc<Self>) {
        let tracks = self.cache.borrow().tracks.clone();
        player().st.borrow_mut().library = tracks;
        self.refresh();
        self.data.emit();
    }

    /// Fetches `key` again next time something asks for it.
    pub fn forget(&self, key: &str) {
        self.fetched.borrow_mut().remove(key);
    }

    fn load_basics(self: &Rc<Self>) {
        self.fetch(
            "summary",
            |s| s.get::<Summary>(api::paths::MUSIC, &[]),
            |c, v| c.summary = Some(v),
        );
        self.fetch(
            "playlists",
            |s| s.get::<Vec<Playlist>>(api::paths::PLAYLISTS, &[]),
            |c, v| c.playlists = v,
        );
        self.fetch(
            "tracks",
            |s| s.get(api::paths::MUSIC_TRACKS, &[]).map(distinct_songs),
            |c, v| c.tracks = v,
        );
    }

    /// Every list fetched again: after the music sources change or the library is refreshed.
    pub fn reload(self: &Rc<Self>) {
        self.fetched.borrow_mut().clear();
        *self.cache.borrow_mut() = Cache::default();
        self.load_basics();
        player().load_favs();
        self.refresh();
        self.data.emit();
    }

    pub fn pane(&self) -> Option<Pane> {
        self.pane.get()
    }

    /// Opens `p` beside the page, or closes it when it is already open.
    pub fn toggle_pane(self: &Rc<Self>, p: Pane) {
        let next = if self.pane.get() == Some(p) {
            None
        } else {
            Some(p)
        };
        self.set_pane(next);
    }

    pub fn set_pane(self: &Rc<Self>, p: Option<Pane>) {
        self.pane.set(p);
        if let Some(p) = p {
            self.pane_holder.set_child(Some(&now::pane(self, p)));
        }
        self.split.set_show_sidebar(p.is_some());
        self.layout.emit();
    }

    pub fn show_stage(&self, on: bool) {
        self.outer
            .set_visible_child_name(if on { "stage" } else { "main" });
        // The stage covers the whole window, the shell's app rail too (design frame 10).
        let mut up = self.outer.parent();
        while let Some(w) = up {
            if let Some(rail) = w.first_child().filter(|c| c.has_css_class("rail")) {
                rail.set_visible(!on);
                break;
            }
            up = w.parent();
        }
        if on {
            self.win.fullscreen();
        } else {
            self.win.unfullscreen();
        }
        self.layout.emit();
    }

    /// The window, for dialogs.
    pub fn window(&self) -> gtk::Window {
        self.win.clone().upcast()
    }

    pub fn toast(&self, text: &str) {
        ui::toast(&self.outer, text);
    }
}

// ---- sidebar ----

fn side_row(id: &str, icon: &str, text: &str) -> gtk::ListBoxRow {
    let b = ui::hbox(12);
    b.append(&gtk::Image::from_icon_name(icon));
    b.append(&ui::label(text, &[]));
    gtk::ListBoxRow::builder().child(&b).name(id).build()
}

fn side_heading(text: &str, button: Option<&gtk::Widget>) -> gtk::ListBoxRow {
    let b = ui::hbox(0);
    let l = ui::label(text, &["heading", "side-heading"]);
    l.set_hexpand(true);
    b.append(&l);
    if let Some(w) = button {
        w.add_css_class("heading-btn");
        w.set_valign(gtk::Align::Center);
        b.append(w);
    }
    gtk::ListBoxRow::builder()
        .child(&b)
        .selectable(false)
        .activatable(false)
        .build()
}

/// A playlist in the sidebar: its cover, name and song count.
fn playlist_row(
    m: &M,
    id: &str,
    name: &str,
    count: i64,
    cover: Option<&str>,
    loved: bool,
) -> gtk::ListBoxRow {
    let b = ui::hbox(10);
    b.add_css_class("side-playlist");
    let art: gtk::Widget = if loved {
        let i = gtk::Image::from_icon_name("nc-heart-filled-symbolic");
        let tile = gtk::Box::builder()
            .css_classes(["loved", "side-art"])
            .homogeneous(true)
            .width_request(40)
            .height_request(40)
            .build();
        tile.append(&i);
        tile.upcast()
    } else {
        let (holder, pic) = ui::art(40, "side-art", "folder-music-symbolic");
        if let Some(c) = cover {
            ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 80);
        }
        holder.upcast()
    };
    b.append(&art);
    let texts = ui::vbox(0);
    texts.set_valign(gtk::Align::Center);
    texts.append(&ui::label(name, &["side-title"]));
    texts.append(&ui::label(
        &format!("{count} 首"),
        &["dim-label", "caption"],
    ));
    b.append(&texts);
    gtk::ListBoxRow::builder().child(&b).name(id).build()
}

fn setup_sidebar(m: &M) {
    let m2 = m.clone();
    m.sidebar.connect_row_activated(move |_, row| {
        let id = row.widget_name().to_string();
        let r = match id.as_str() {
            "home" => Route::Home,
            "radio" => Route::Radio,
            "albums" => Route::Albums,
            "artists" => Route::Artists,
            "songs" => Route::Songs(List::All),
            "playlists" => Route::Playlists,
            "favorites" => Route::Songs(List::Favorites),
            p => match p.strip_prefix("pl:") {
                Some(pid) => Route::Playlist(pid.to_string()),
                None => return,
            },
        };
        m2.navigate(r);
    });
    fill_sidebar(m);
    let m2 = m.clone();
    m.data.add(move || {
        fill_sidebar(&m2);
        true
    });
}

fn fill_sidebar(m: &M) {
    let sb = &m.sidebar;
    while let Some(c) = sb.first_child() {
        sb.remove(&c);
    }
    sb.append(&side_row("home", "go-home-symbolic", "首頁"));
    sb.append(&side_row("radio", "nc-radio-symbolic", "電台"));
    sb.append(&side_heading("資料庫", Some(source_menu(m).upcast_ref())));
    sb.append(&side_row("albums", "media-optical-symbolic", "專輯"));
    sb.append(&side_row(
        "artists",
        "audio-input-microphone-symbolic",
        "演出者",
    ));
    sb.append(&side_row("songs", "folder-music-symbolic", "歌曲"));
    sb.append(&side_row("playlists", "view-list-symbolic", "播放清單"));
    let add = ui::icon_button("list-add-symbolic", "新播放清單");
    add.add_css_class("accent-icon");
    let m2 = m.clone();
    add.connect_clicked(move |_| new_playlist(&m2, vec![]));
    sb.append(&side_heading("播放清單", Some(add.upcast_ref())));
    let c = m.cache.borrow();
    let favs = player().st.borrow().favs.len() as i64;
    sb.append(&playlist_row(m, "favorites", "喜好項目", favs, None, true));
    for p in &c.playlists {
        sb.append(&playlist_row(
            m,
            &format!("pl:{}", p.id),
            &p.name,
            p.tracks,
            p.cover_id.as_deref(),
            false,
        ));
    }
    drop(c);
    m.upload.set_visible(
        m.cache
            .borrow()
            .summary
            .as_ref()
            .is_some_and(|s| s.upload_lib.is_some()),
    );
    select_side(m);
}

fn select_side(m: &M) {
    let want = match m.route() {
        Route::Home => "home".to_string(),
        Route::Radio => "radio".into(),
        Route::Albums | Route::Album(_) => "albums".into(),
        Route::Artists | Route::Artist(_) => "artists".into(),
        Route::Songs(List::Favorites) => "favorites".into(),
        Route::Songs(List::All) => "songs".into(),
        Route::Playlists => "playlists".into(),
        Route::Playlist(id) => format!("pl:{id}"),
        _ => String::new(),
    };
    let mut row = m.sidebar.first_child();
    while let Some(r) = row {
        if let Some(lr) = r.downcast_ref::<gtk::ListBoxRow>()
            && lr.widget_name() == want.as_str()
        {
            m.sidebar.select_row(Some(lr));
            return;
        }
        row = r.next_sibling();
    }
    m.sidebar.unselect_all();
}

/// Which libraries the music pages list; the choice is kept on the NAS for every device.
fn source_menu(m: &M) -> gtk::MenuButton {
    let b = gtk::MenuButton::builder()
        .icon_name("drive-harddisk-symbolic")
        .tooltip_text("音樂來源")
        .css_classes(["flat", "accent-icon"])
        .build();
    let Some(sum) = m.cache.borrow().summary.clone() else {
        return b;
    };
    let libs = sum.libraries.unwrap_or_default();
    let chosen: Vec<String> = sum.music_libs.unwrap_or_default();
    if libs.len() < 2 {
        b.set_visible(false);
        return b;
    }
    let col = ui::vbox(2);
    col.set_margin_top(6);
    col.set_margin_bottom(6);
    let all = gtk::CheckButton::builder()
        .label("全部儲存空間")
        .active(chosen.is_empty())
        .build();
    col.append(&all);
    let mut checks = vec![];
    for l in &libs {
        let c = gtk::CheckButton::builder()
            .label(format!("{}（{} 首）", l.name, l.tracks))
            .active(chosen.is_empty() || chosen.contains(&l.id))
            .sensitive(!chosen.is_empty())
            .build();
        col.append(&c);
        checks.push((l.id.clone(), c));
    }
    let pop = gtk::Popover::builder().child(&col).build();
    b.set_popover(Some(&pop));
    let checks = Rc::new(checks);
    let save = {
        let (m, checks, all) = (m.clone(), checks.clone(), all.clone());
        Rc::new(move || {
            let libs: Vec<String> = if all.is_active() {
                vec![]
            } else {
                checks
                    .iter()
                    .filter(|(_, c)| c.is_active())
                    .map(|(id, _)| id.clone())
                    .collect()
            };
            if !all.is_active() && libs.is_empty() {
                return;
            }
            let m2 = m.clone();
            ui::spawn(
                {
                    let s = m.s.clone();
                    move || {
                        s.send(
                            "PUT",
                            api::paths::MUSIC_SOURCES,
                            &[],
                            Some(serde_json::json!({ "libs": libs })),
                        )
                    }
                },
                move |r| match r {
                    Ok(()) => m2.reload(),
                    Err(e) => m2.toast(&e),
                },
            );
        })
    };
    let (checks2, f) = (checks.clone(), save.clone());
    all.connect_toggled(move |a| {
        for (_, c) in checks2.iter() {
            c.set_sensitive(!a.is_active());
            if a.is_active() {
                c.set_active(true);
            }
        }
        f();
    });
    for (_, c) in checks.iter() {
        let f = save.clone();
        c.connect_toggled(move |c| {
            if c.is_sensitive() {
                f();
            }
        });
    }
    b
}

// ---- shared actions ----

/// 新播放清單, optionally with songs in it already.
pub fn new_playlist(m: &M, track_ids: Vec<String>) {
    let m2 = m.clone();
    ui::ask_name(&m.outer, "新播放清單", "", "建立", move |name| {
        let (s, m3, ids) = (m2.s.clone(), m2.clone(), track_ids.clone());
        ui::spawn(
            move || {
                s.send_for::<Playlist>(
                    "POST",
                    api::paths::PLAYLIST_CREATE,
                    serde_json::json!({ "name": name, "trackIds": ids }),
                )
            },
            move |r| match r {
                Ok(p) => {
                    m3.forget("playlists");
                    m3.cache.borrow_mut().playlists.insert(0, p);
                    m3.fetch(
                        "playlists",
                        |s| s.get::<Vec<Playlist>>(api::paths::PLAYLISTS, &[]),
                        |c, v| c.playlists = v,
                    );
                    m3.data.emit();
                }
                Err(e) => m3.toast(&e),
            },
        );
    });
}

/// 加入播放清單: picks a playlist (or a new one) for the songs.
pub fn pick_playlist(m: &M, track_ids: Vec<String>) {
    let list = gtk::ListBox::builder()
        .css_classes(["boxed-list"])
        .selection_mode(gtk::SelectionMode::None)
        .build();
    let fresh = adw::ButtonRow::builder()
        .title("新播放清單")
        .start_icon_name("list-add-symbolic")
        .build();
    list.append(&fresh);
    let playlists = m.cache.borrow().playlists.clone();
    let body = ui::vbox(0);
    body.set_margin_start(18);
    body.set_margin_end(18);
    body.set_margin_bottom(18);
    body.set_margin_top(6);
    body.append(
        &gtk::ScrolledWindow::builder()
            .child(&list)
            .hscrollbar_policy(gtk::PolicyType::Never)
            .propagate_natural_height(true)
            .max_content_height(420)
            .build(),
    );
    let view = adw::ToolbarView::new();
    view.add_top_bar(&adw::HeaderBar::new());
    view.set_content(Some(&body));
    let dialog = adw::Dialog::builder()
        .title("加入播放清單")
        .content_width(380)
        .child(&view)
        .build();
    let ids = Rc::new(track_ids);
    let (m2, d2, ids2) = (m.clone(), dialog.clone(), ids.clone());
    fresh.connect_activated(move |_| {
        d2.close();
        new_playlist(&m2, (*ids2).clone());
    });
    for p in playlists {
        let row = adw::ActionRow::builder()
            .title(&p.name)
            .subtitle(format!("{} 首", p.tracks))
            .activatable(true)
            .build();
        let (holder, pic) = ui::art(40, "side-art", "folder-music-symbolic");
        if let Some(c) = &p.cover_id {
            ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 80);
        }
        row.add_prefix(&holder);
        let (m2, d2, ids2) = (m.clone(), dialog.clone(), ids.clone());
        row.connect_activated(move |_| {
            d2.close();
            let (s, m3, pid, pid2, name, ids) = (
                m2.s.clone(),
                m2.clone(),
                p.id.clone(),
                p.id.clone(),
                p.name.clone(),
                (*ids2).clone(),
            );
            ui::spawn(
                move || {
                    s.send(
                        "POST",
                        &api::paths::playlist_add_items(&pid),
                        &[],
                        Some(serde_json::json!({ "trackIds": ids })),
                    )
                },
                move |r| match r {
                    Ok(()) => {
                        m3.toast(&format!("已加入「{name}」"));
                        m3.forget("playlists");
                        m3.forget(&format!("playlist:{pid2}"));
                        m3.fetch(
                            "playlists",
                            |s| s.get::<Vec<Playlist>>(api::paths::PLAYLISTS, &[]),
                            |c, v| c.playlists = v,
                        );
                    }
                    Err(e) => m3.toast(&e),
                },
            );
        });
        list.append(&row);
    }
    dialog.present(Some(&m.outer));
}

/// 下載: the original file, saved where the user picks.
pub fn download_track(m: &M, t: &Track) {
    let name = if t.file.is_empty() {
        format!("{}.{}", t.title.replace('/', "-"), audio_ext(&t.codec))
    } else {
        t.file.clone()
    };
    let dialog = gtk::FileDialog::builder()
        .title("下載")
        .initial_name(&name)
        .modal(true)
        .build();
    let (m2, id) = (m.clone(), t.id.clone());
    dialog.save(Some(&m.window()), gio::Cancellable::NONE, move |r| {
        let Ok(f) = r else { return };
        let Some(dest) = f.path() else { return };
        m2.toast("正在下載…");
        let (s, m3) = (m2.s.clone(), m2.clone());
        ui::spawn(
            move || {
                s.download_to(&api::paths::music_stream(&id), &[], &dest)
                    .map(|_| dest)
            },
            move |r| match r {
                Ok(d) => m3.toast(&format!(
                    "已下載「{}」",
                    d.file_name().unwrap_or_default().to_string_lossy()
                )),
                Err(e) => m3.toast(&e),
            },
        );
    });
}

fn audio_ext(codec: &str) -> &'static str {
    match codec.to_uppercase().as_str() {
        "FLAC" => "flac",
        "ALAC" | "AAC" => "m4a",
        "MP3" => "mp3",
        "OPUS" => "opus",
        "VORBIS" => "ogg",
        "WAV" => "wav",
        "AIFF" => "aiff",
        "DSD" => "dsf",
        _ => "audio",
    }
}

/// 上傳音樂: into the folder holding most of the music, then the library is read again.
fn pick_upload(m: &M) {
    let Some(sum) = m.cache.borrow().summary.clone() else {
        return;
    };
    let Some(lib) = sum.upload_lib else { return };
    let dir = sum.upload_dir.unwrap_or_default();
    let filter = gtk::FileFilter::new();
    filter.set_name(Some("音訊檔案"));
    filter.add_mime_type("audio/*");
    let filters = gio::ListStore::new::<gtk::FileFilter>();
    filters.append(&filter);
    let dialog = gtk::FileDialog::builder()
        .title("上傳音樂")
        .filters(&filters)
        .modal(true)
        .build();
    let m2 = m.clone();
    dialog.open_multiple(Some(&m.window()), gio::Cancellable::NONE, move |r| {
        let Ok(files) = r else { return };
        let paths: Vec<std::path::PathBuf> = (0..files.n_items())
            .filter_map(|i| files.item(i).and_downcast::<gio::File>())
            .filter_map(|f| f.path())
            .collect();
        if paths.is_empty() {
            return;
        }
        m2.toast(&format!("正在上傳 {} 個檔案…", paths.len()));
        let (s, m3, lib, dir) = (m2.s.clone(), m2.clone(), lib.clone(), dir.clone());
        ui::spawn(
            move || {
                let mut failed = vec![];
                for p in &paths {
                    let name = p
                        .file_name()
                        .unwrap_or_default()
                        .to_string_lossy()
                        .to_string();
                    let remote = if dir.is_empty() {
                        name.clone()
                    } else {
                        format!("{dir}/{name}")
                    };
                    if let Err(e) = s.upload(&lib, &remote, p) {
                        failed.push(format!("{name}：{e}"));
                    }
                }
                // Look for the new files now rather than at the next scan.
                let _ = s.send("POST", api::paths::LIBRARIES_RESCAN, &[("lib", &lib)], None);
                failed
            },
            move |failed| {
                if failed.is_empty() {
                    m3.toast("上傳完成，正在加入資料庫。");
                } else {
                    m3.toast(&format!(
                        "有 {} 個檔案上傳失敗：{}",
                        failed.len(),
                        failed[0]
                    ));
                }
                let m4 = m3.clone();
                glib::timeout_add_local_once(std::time::Duration::from_secs(5), move || {
                    m4.reload()
                });
            },
        );
    });
}
