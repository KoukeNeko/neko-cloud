//! The music pages, as the Mac app lays them out: 首頁, 電台, 專輯, 演出者, 歌曲 and its lists,
//! 播放清單, and search results.

use super::model::*;
use super::table::{self, Number, Opts};
use super::{List, M, Route, player};
use crate::api;
use crate::ui;
use adw::prelude::*;
use gtk::{gdk, gio, glib};
use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

const COLUMNS: usize = 5;

thread_local! {
    /// The sort and format chosen on each page, for this session.
    static CHOICES: RefCell<HashMap<&'static str, String>> = RefCell::new(HashMap::new());
}

fn choice(key: &'static str, default: &str) -> String {
    CHOICES.with(|c| {
        c.borrow()
            .get(key)
            .cloned()
            .unwrap_or_else(|| default.to_string())
    })
}

fn set_choice(m: &M, key: &'static str, v: &str) {
    CHOICES.with(|c| c.borrow_mut().insert(key, v.to_string()));
    m.refresh();
}

pub fn build(m: &M, r: &Route) -> gtk::Widget {
    match r {
        Route::Home => home(m),
        Route::Radio => radio(m),
        Route::Albums => albums(m),
        Route::Album(id) => album(m, id),
        Route::Artists => artists(m),
        Route::Artist(id) => artist(m, id),
        Route::Songs(list) => songs(m, *list),
        Route::Playlists => playlists(m),
        Route::Playlist(id) => playlist(m, id),
        Route::Search(q) => search(m, q),
    }
}

// ---- data ----

fn need_albums(m: &M) {
    m.fetch(
        "albums",
        |s| s.get::<Vec<Album>>(api::paths::MUSIC_ALBUMS, &[]),
        |c, v| c.albums = v,
    );
}

fn need_artists(m: &M) {
    m.fetch(
        "artists",
        |s| s.get::<Vec<Artist>>(api::paths::MUSIC_ARTISTS, &[]),
        |c, v| c.artists = v,
    );
}

fn need_recent(m: &M) {
    m.fetch(
        "recent",
        |s| {
            s.get(api::paths::MUSIC_TRACKS, &[("played", "recent")])
                .map(distinct_songs)
        },
        |c, v| c.recent = v,
    );
}

fn need_top(m: &M) {
    m.fetch(
        "top",
        |s| {
            s.get(api::paths::MUSIC_TRACKS, &[("played", "top")])
                .map(distinct_songs)
        },
        |c, v| c.top = v,
    );
}

fn need_album(m: &M, id: &str) {
    let id2 = id.to_string();
    m.fetch(
        &format!("album:{id}"),
        move |s| {
            s.get::<AlbumDetail>(&api::paths::music_album(&id2), &[])
                .map(|mut d| {
                    d.tracks = distinct_songs(d.tracks);
                    d
                })
        },
        |c, d| {
            c.album_details.insert(d.album.id.clone(), d);
        },
    );
}

fn need_artist(m: &M, id: &str) {
    let id2 = id.to_string();
    m.fetch(
        &format!("artist:{id}"),
        move |s| s.get::<ArtistDetail>(&api::paths::music_artist(&id2), &[]),
        |c, d| {
            c.artist_details.insert(d.artist.id.clone(), d);
        },
    );
}

fn need_playlist(m: &M, id: &str) {
    let (id2, id3) = (id.to_string(), id.to_string());
    m.fetch(
        &format!("playlist:{id}"),
        move |s| s.get::<PlaylistDetail>(&api::paths::playlist(&id2), &[]),
        move |c, d| {
            c.playlist_details.insert(id3, d);
        },
    );
}

/// After the playlist's songs changed: read it (and the sidebar's counts) again.
pub fn reload_playlist(m: &M, id: &str) {
    m.forget(&format!("playlist:{id}"));
    m.forget("playlists");
    need_playlist(m, id);
    m.fetch(
        "playlists",
        |s| s.get::<Vec<Playlist>>(api::paths::PLAYLISTS, &[]),
        |c, v| c.playlists = v,
    );
}

/// 早晨 … 週末, and 那年常聽 / 今年常聽, which only newer servers can list.
fn need_history(m: &M) {
    let Some(true) = m.cache.borrow().summary.as_ref().and_then(|s| s.play_slots) else {
        return;
    };
    let tz = glib::TimeZone::local().identifier().to_string();
    let tz2 = tz.clone();
    m.fetch(
        "slots",
        move |s| {
            let mut found = vec![];
            for (key, name) in [
                ("morning", "早晨"),
                ("afternoon", "午後"),
                ("evening", "晚上"),
                ("night", "深夜"),
                ("weekend", "週末"),
            ] {
                let list: Vec<Track> = s.get(
                    api::paths::MUSIC_TRACKS,
                    &[("played", "slot"), ("slot", key), ("tz", &tz)],
                )?;
                let list = distinct_songs(list);
                if list.len() >= 5 {
                    found.push((name.to_string(), list));
                }
            }
            Ok(found)
        },
        |c, v| c.slots = v,
    );
    let now = glib::DateTime::now_local()
        .map(|d| d.year())
        .unwrap_or(2026);
    m.fetch(
        "years",
        move |s| {
            let mut found = vec![];
            for (year, name, tint) in [(now - 1, "那年常聽", "purple"), (now, "今年常聽", "indigo")]
            {
                let y = year.to_string();
                let list: Vec<Track> = s.get(
                    api::paths::MUSIC_TRACKS,
                    &[("played", "year"), ("year", &y), ("tz", &tz2)],
                )?;
                let list = distinct_songs(list);
                if list.len() >= 10 {
                    found.push(Mix {
                        kind: format!("{year} 回顧"),
                        name: name.into(),
                        subtitle: format!("{year} 年播放最多的 {} 首", list.len()),
                        tint,
                        tracks: list,
                    });
                }
            }
            Ok(found)
        },
        |c, v| c.years = v,
    );
}

// ---- building blocks ----

fn page() -> gtk::Box {
    let b = ui::vbox(0);
    b.add_css_class("music-content");
    b
}

/// The large title at the top of a page, with its count beside it.
fn heading(title: &str, count: Option<String>) -> gtk::Box {
    let b = ui::hbox(10);
    b.add_css_class("music-heading");
    let t = gtk::Label::builder()
        .label(title)
        .css_classes(["music-title"])
        .xalign(0.0)
        .build();
    b.append(&t);
    if let Some(c) = count {
        let l = gtk::Label::builder()
            .label(c)
            .css_classes(["dim-label"])
            .valign(gtk::Align::Baseline)
            .build();
        b.append(&l);
    }
    b
}

/// A heading row with controls on the right (format menu, sort chips).
fn heading_with(title: &str, count: Option<String>, tail: &[gtk::Widget]) -> gtk::Box {
    let row = ui::hbox(12);
    let h = heading(title, count);
    h.set_hexpand(true);
    row.append(&h);
    for w in tail {
        w.set_valign(gtk::Align::Center);
        row.append(w);
    }
    row.add_css_class("heading-row");
    row
}

fn section(m: &M, title: &str, more: Option<(&str, Route)>) -> gtk::Box {
    let b = ui::hbox(0);
    b.add_css_class("music-section");
    let t = ui::label(title, &["section-title"]);
    t.set_hexpand(true);
    b.append(&t);
    if let Some((label, r)) = more {
        let btn = gtk::Button::builder()
            .label(label)
            .css_classes(["flat", "dim-label", "more-link"])
            .build();
        let m = m.clone();
        btn.connect_clicked(move |_| m.navigate(r.clone()));
        b.append(&btn);
    }
    b
}

/// Covers five across, on shelves (the first five) and in grids alike.
fn grid(cards: Vec<gtk::Widget>, limit: Option<usize>) -> gtk::Grid {
    let g = gtk::Grid::builder()
        .column_homogeneous(true)
        .column_spacing(18)
        .row_spacing(22)
        .css_classes(["cover-grid"])
        .build();
    let n = limit.unwrap_or(usize::MAX);
    for (i, c) in cards.into_iter().take(n).enumerate() {
        g.attach(&c, (i % COLUMNS) as i32, (i / COLUMNS) as i32, 1, 1);
    }
    // Keeps the column width when there are fewer than five.
    for i in 0..COLUMNS as i32 {
        if g.child_at(i, 0).is_none() {
            g.attach(&gtk::Box::new(gtk::Orientation::Vertical, 0), i, 0, 1, 1);
        }
    }
    g
}

/// A square cover that keeps its width as its height.
fn cover(m: &M, id: Option<&str>, class: &str, px: i32) -> ui::Square {
    let (holder, pic) = ui::art(0, class, "folder-music-symbolic");
    if let Some(id) = id {
        ui::load_into(&pic, &m.s, &api::paths::music_cover(id), px);
    }
    ui::square(&holder)
}

/// Four covers from the list, as Music.app draws a playlist; one when it has fewer albums.
fn mosaic(m: &M, tracks: &[Track], fallback: Option<&str>, class: &str, px: i32) -> gtk::Widget {
    let mut seen = std::collections::HashSet::new();
    let covers: Vec<&str> = tracks
        .iter()
        .filter_map(|t| t.cover_id())
        .filter(|c| seen.insert(*c))
        .take(4)
        .collect();
    if covers.len() < 4 {
        return cover(m, covers.first().copied().or(fallback), class, px).upcast();
    }
    let g = gtk::Grid::builder()
        .column_homogeneous(true)
        .row_homogeneous(true)
        .overflow(gtk::Overflow::Hidden)
        .css_classes(["art", class])
        .build();
    for (i, c) in covers.iter().enumerate() {
        let pic = gtk::Picture::builder()
            .content_fit(gtk::ContentFit::Cover)
            .can_shrink(true)
            .build();
        ui::load_into(&pic, &m.s, &api::paths::music_cover(c), px / 2);
        // As an overlay the picture fills its cell without its image size widening the mosaic.
        let cell = gtk::Overlay::new();
        cell.add_overlay(&pic);
        g.attach(&cell, (i % 2) as i32, (i / 2) as i32, 1, 1);
    }
    ui::square(&g).upcast()
}

/// A cover with its title and subtitle; a click opens it, and `play` (on hover) plays it.
fn card(
    art: &impl IsA<gtk::Widget>,
    title: &str,
    subtitle: &str,
    centered: bool,
    playing: bool,
    open: impl Fn() + 'static,
    play: Option<Rc<dyn Fn()>>,
) -> gtk::Widget {
    let b = ui::vbox(0);
    b.add_css_class("cover-card");
    let o = gtk::Overlay::builder().child(art).build();
    if let Some(play) = play {
        let pb = gtk::Button::builder()
            .icon_name("media-playback-start-symbolic")
            .css_classes(["card-play", "hover-only"])
            .halign(gtk::Align::End)
            .valign(gtk::Align::End)
            .tooltip_text("播放")
            .build();
        pb.connect_clicked(move |_| play());
        o.add_overlay(&pb);
    }
    if playing {
        let w = gtk::Image::builder()
            .icon_name("nc-waveform-symbolic")
            .css_classes(["card-playing"])
            .halign(gtk::Align::End)
            .valign(gtk::Align::End)
            .build();
        o.add_overlay(&w);
    }
    b.append(&o);
    let x = if centered { 0.5 } else { 0.0 };
    if !title.is_empty() {
        b.append(
            &gtk::Label::builder()
                .label(title)
                .xalign(x)
                .ellipsize(gtk::pango::EllipsizeMode::End)
                .css_classes(["card-title"])
                .build(),
        );
    }
    if !subtitle.is_empty() {
        let sub = gtk::Label::builder()
            .label(subtitle)
            .xalign(x)
            .ellipsize(gtk::pango::EllipsizeMode::End)
            .css_classes(["dim-label", "card-subtitle"])
            .build();
        // A mix names itself on its cover, so the line under it is a two-line note.
        if title.is_empty() {
            sub.set_wrap(true);
            sub.set_lines(2);
            sub.add_css_class("card-note");
        }
        b.append(&sub);
    }
    let click = gtk::GestureClick::new();
    click.connect_released(move |g, n, _, _| {
        if n == 1 {
            g.set_state(gtk::EventSequenceState::Claimed);
            open();
        }
    });
    o.add_controller(click);
    o.set_cursor_from_name(Some("pointer"));
    b.upcast()
}

fn album_card(m: &M, id: &str, cover_id: Option<&str>, title: &str, subtitle: &str) -> gtk::Widget {
    let playing = player()
        .st
        .borrow()
        .current()
        .is_some_and(|t| t.album_id == id);
    let (m2, id2, m3, id3, title3) = (
        m.clone(),
        id.to_string(),
        m.clone(),
        id.to_string(),
        title.to_string(),
    );
    let play: Rc<dyn Fn()> = Rc::new(move || play_album(&m3, &id3, &title3));
    card(
        &cover(m, cover_id, "cover", 400),
        title,
        subtitle,
        false,
        playing,
        move || m2.navigate(Route::Album(id2.clone())),
        Some(play),
    )
}

/// Plays an album from its card, fetching its songs first when they aren't here yet.
fn play_album(m: &M, id: &str, title: &str) {
    if let Some(d) = m.cache.borrow().album_details.get(id) {
        return player().play(&d.tracks, None, false, Some(title));
    }
    let (id2, title) = (id.to_string(), title.to_string());
    let m2 = m.clone();
    ui::spawn(
        {
            let s = m.s.clone();
            move || s.get::<AlbumDetail>(&api::paths::music_album(&id2), &[])
        },
        move |r| match r {
            Ok(d) => player().play(&distinct_songs(d.tracks), None, false, Some(&title)),
            Err(e) => m2.toast(&e),
        },
    );
}

fn artist_card(m: &M, a: &Artist, subtitle: &str) -> gtk::Widget {
    let (m2, id) = (m.clone(), a.id.clone());
    card(
        &cover(m, a.cover_id.as_deref(), "round", 400),
        &a.name,
        subtitle,
        true,
        false,
        move || m2.navigate(Route::Artist(id.clone())),
        None,
    )
}

/// A cover with the list's kind and name over it: a mix darkens toward its name under a strip of
/// its colour; a station is washed in its colour from the top corner.
fn mix_art(
    m: &M,
    kind: &str,
    name: &str,
    cover_id: Option<&str>,
    tint: &str,
    station: bool,
) -> gtk::Widget {
    let (holder, pic) = ui::art(0, "cover", "folder-music-symbolic");
    if let Some(c) = cover_id {
        ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 400);
    }
    let wash = gtk::Box::builder()
        .css_classes([
            if station { "station-wash" } else { "mix-shade" },
            &format!("tint-{tint}"),
        ])
        .build();
    holder.add_overlay(&wash);
    if !station {
        holder.add_overlay(
            &gtk::Box::builder()
                .css_classes(["mix-strip", &format!("tint-{tint}")])
                .valign(gtk::Align::Start)
                .height_request(4)
                .build(),
        );
    } else {
        holder.add_overlay(
            &gtk::Label::builder()
                .label(kind)
                .css_classes(["station-kind"])
                .halign(gtk::Align::Start)
                .valign(gtk::Align::Start)
                .build(),
        );
    }
    let texts = ui::vbox(2);
    texts.set_valign(gtk::Align::End);
    texts.set_halign(gtk::Align::Start);
    texts.add_css_class("mix-texts");
    if !station {
        texts.append(&ui::label(kind, &["mix-kind"]));
    }
    texts.append(&ui::label(
        name,
        &[if station { "station-name" } else { "mix-name" }],
    ));
    holder.add_overlay(&texts);
    ui::square(&holder).upcast()
}

fn mix_card(m: &M, mix: &Mix, station: bool, play: impl Fn() + 'static) -> gtk::Widget {
    let cover_id = mix
        .tracks
        .iter()
        .find_map(|t| t.cover_id().map(str::to_string));
    card(
        &mix_art(
            m,
            &mix.kind,
            &mix.name,
            cover_id.as_deref(),
            mix.tint,
            station,
        ),
        "",
        &mix.subtitle,
        false,
        false,
        play,
        None,
    )
}

/// 播放 (filled), 隨機播放, then the page's own buttons.
fn play_buttons(tracks: &[Track], source: &str, extra: &[gtk::Widget]) -> gtk::Box {
    let row = ui::hbox(10);
    row.add_css_class("play-buttons");
    let play = ui::content_button("media-playback-start-symbolic", "播放");
    play.add_css_class("pill");
    play.add_css_class("suggested-action");
    let shuffle = ui::content_button("media-playlist-shuffle-symbolic", "隨機播放");
    shuffle.add_css_class("pill");
    let (t1, s1) = (tracks.to_vec(), source.to_string());
    play.connect_clicked(move |_| player().play(&t1, None, false, Some(&s1)));
    let (t2, s2) = (tracks.to_vec(), source.to_string());
    shuffle.connect_clicked(move |_| player().play(&t2, None, true, Some(&s2)));
    play.set_sensitive(!tracks.is_empty());
    shuffle.set_sensitive(!tracks.is_empty());
    row.append(&play);
    row.append(&shuffle);
    for w in extra {
        row.append(w);
    }
    row
}

/// Art on the left; kind, title, artist, details and the play buttons beside it.
fn header(
    kind: &str,
    title: &str,
    by: Option<(&str, Option<Route>, &M)>,
    meta: &str,
    art: &impl IsA<gtk::Widget>,
    buttons: &gtk::Box,
) -> gtk::Box {
    let row = ui::hbox(28);
    row.add_css_class("music-header");
    let a = gtk::Box::builder()
        .width_request(232)
        .height_request(232)
        .hexpand(false)
        .css_classes(["header-art"])
        .build();
    art.set_hexpand(true);
    a.append(art);
    row.append(&a);
    let col = ui::vbox(0);
    col.set_valign(gtk::Align::End);
    col.append(&ui::label(kind, &["header-kind"]));
    let t = gtk::Label::builder()
        .label(title)
        .xalign(0.0)
        .wrap(true)
        .lines(2)
        .ellipsize(gtk::pango::EllipsizeMode::End)
        .css_classes(["header-title"])
        .build();
    col.append(&t);
    if let Some((name, route, m)) = by {
        let b = gtk::Button::builder()
            .label(name)
            .css_classes(["flat", "header-by"])
            .halign(gtk::Align::Start)
            .build();
        match route {
            Some(r) => {
                let m = m.clone();
                b.connect_clicked(move |_| m.navigate(r.clone()));
            }
            None => b.set_sensitive(false),
        }
        col.append(&b);
    }
    if !meta.is_empty() {
        col.append(&ui::label(meta, &["dim-label", "header-meta"]));
    }
    col.append(buttons);
    row.append(&col);
    row
}

fn round_button(icon: &str, tooltip: &str) -> gtk::Button {
    let b = ui::icon_button(icon, tooltip);
    b.remove_css_class("flat");
    b.add_css_class("circular");
    b
}

fn round_menu(menu: &gio::Menu) -> gtk::MenuButton {
    gtk::MenuButton::builder()
        .icon_name("view-more-symbolic")
        .menu_model(menu)
        .tooltip_text("更多")
        .css_classes(["circular"])
        .build()
}

/// Music.app's sort pills beside a page title.
fn sort_chips(
    m: &M,
    key: &'static str,
    current: &str,
    options: &[(&'static str, &'static str)],
) -> gtk::Widget {
    let b = ui::hbox(6);
    for (k, title) in options {
        let chip = gtk::Button::builder()
            .label(*title)
            .css_classes(["chip"])
            .build();
        if *k == current {
            chip.add_css_class("on");
        }
        let (m, k) = (m.clone(), *k);
        chip.connect_clicked(move |_| set_choice(&m, key, k));
        b.append(&chip);
    }
    b.upcast()
}

/// 全部, 高解析度, 無損 and the codecs the list has, as one menu.
fn format_menu(m: &M, key: &'static str, offered: &[Format]) -> Option<gtk::Widget> {
    if offered.len() < 2 {
        return None;
    }
    let titles: Vec<&str> = offered.iter().map(|f| f.title()).collect();
    let dd = gtk::DropDown::from_strings(&titles);
    dd.set_tooltip_text(Some("格式"));
    dd.add_css_class("format-menu");
    let cur = choice(key, "全部");
    dd.set_selected(titles.iter().position(|t| *t == cur).unwrap_or(0) as u32);
    let (m, titles) = (
        m.clone(),
        titles.iter().map(|t| t.to_string()).collect::<Vec<_>>(),
    );
    dd.connect_selected_notify(move |d| {
        if let Some(t) = titles.get(d.selected() as usize) {
            set_choice(&m, key, t);
        }
    });
    Some(dd.upcast())
}

fn chosen_format(key: &'static str) -> Format {
    let t = choice(key, "全部");
    Format::ALL
        .into_iter()
        .find(|f| f.title() == t)
        .unwrap_or(Format::All)
}

fn spinner() -> gtk::Widget {
    adw::Spinner::builder()
        .width_request(32)
        .height_request(32)
        .halign(gtk::Align::Center)
        .margin_top(80)
        .build()
        .upcast()
}

fn empty(icon: &str, title: &str) -> gtk::Widget {
    adw::StatusPage::builder()
        .icon_name(icon)
        .title(title)
        .vexpand(true)
        .build()
        .upcast()
}

// ---- 首頁 ----

fn greeting() -> &'static str {
    match glib::DateTime::now_local().map(|d| d.hour()).unwrap_or(12) {
        5..=10 => "早安",
        11..=17 => "午安",
        _ => "晚安",
    }
}

fn home(m: &M) -> gtk::Widget {
    need_albums(m);
    need_recent(m);
    need_top(m);
    need_history(m);
    let c = m.cache.borrow();
    let p = page();
    p.append(&heading(greeting(), None));

    // 喜好項目, 高解析度與無損, then playlists and recently played albums: eight places to go back to.
    let tiles = gtk::Grid::builder()
        .column_homogeneous(true)
        .column_spacing(10)
        .row_spacing(10)
        .css_classes(["quick-tiles"])
        .build();
    let mut items: Vec<gtk::Widget> = vec![
        quick_tile(
            m,
            "喜好項目",
            None,
            "loved",
            "nc-heart-filled-symbolic",
            false,
            Route::Songs(List::Favorites),
        ),
        quick_tile(
            m,
            "高解析度與無損",
            None,
            "hires-tile",
            "nc-waveform-symbolic",
            false,
            Route::Songs(List::Lossless),
        ),
    ];
    let current_album = player().st.borrow().current().map(|t| t.album_id.clone());
    let mut rest: Vec<gtk::Widget> = c
        .playlists
        .iter()
        .take(3)
        .map(|pl| {
            quick_tile(
                m,
                &pl.name,
                pl.cover_id.as_deref(),
                "",
                "",
                false,
                Route::Playlist(pl.id.clone()),
            )
        })
        .collect();
    rest.extend(unique_albums(&c.recent).iter().map(|t| {
        quick_tile(
            m,
            &t.album,
            t.cover_id(),
            "",
            "",
            current_album.as_deref() == Some(&t.album_id),
            Route::Album(t.album_id.clone()),
        )
    }));
    items.extend(rest.into_iter().take(6));
    for (i, w) in items.into_iter().enumerate() {
        tiles.attach(&w, (i % 4) as i32, (i / 4) as i32, 1, 1);
    }
    p.append(&tiles);

    let today = glib::DateTime::now_local()
        .map(|d| d.to_unix() + d.utc_offset().as_seconds())
        .unwrap_or(0)
        / 86400;
    let mut mixes = daily_mixes(&c.tracks, &mut DailyShuffle(today as u64));
    mixes.extend(c.years.iter().cloned());
    if !mixes.is_empty() {
        p.append(&section(m, "為你製作", None));
        let cards = mixes
            .iter()
            .map(|mix| {
                let (t, src) = (mix.tracks.clone(), format!("{} {}", mix.kind, mix.name));
                mix_card(m, mix, false, move || {
                    player().play(&t, None, false, Some(&src))
                })
            })
            .collect();
        p.append(&grid(cards, Some(COLUMNS)));
    }
    let recent = unique_albums(&c.recent);
    if !recent.is_empty() {
        p.append(&section(
            m,
            "最近播放",
            Some(("顯示全部", Route::Songs(List::Recent))),
        ));
        let cards = recent
            .iter()
            .map(|t| {
                album_card(
                    m,
                    &t.album_id,
                    t.cover_id(),
                    &t.album,
                    if t.album_artist.is_empty() {
                        &t.artist
                    } else {
                        &t.album_artist
                    },
                )
            })
            .collect();
        p.append(&grid(cards, Some(COLUMNS)));
    }
    if !c.top.is_empty() {
        p.append(&section(
            m,
            "最常播放",
            Some(("顯示全部", Route::Songs(List::Top))),
        ));
        let g = gtk::Grid::builder()
            .column_homogeneous(true)
            .column_spacing(18)
            .css_classes(["top-grid"])
            .build();
        for (i, t) in c.top.iter().take(9).enumerate() {
            g.attach(
                &top_row(m, &c.top, i, t),
                (i % 3) as i32,
                (i / 3) as i32,
                1,
                1,
            );
        }
        p.append(&g);
    }
    let mut added = c.albums.clone();
    added.sort_by(|a, b| b.added_at.cmp(&a.added_at));
    if !added.is_empty() {
        p.append(&section(m, "最近加入", None));
        let cards = added
            .iter()
            .take(COLUMNS)
            .map(|a| album_card(m, &a.id, a.cover_id.as_deref(), &a.title, &a.artist))
            .collect();
        p.append(&grid(cards, Some(COLUMNS)));
    }
    p.upcast()
}

fn quick_tile(
    m: &M,
    title: &str,
    cover_id: Option<&str>,
    tile_class: &str,
    icon: &str,
    playing: bool,
    r: Route,
) -> gtk::Widget {
    let b = ui::hbox(12);
    b.add_css_class("quick-tile");
    // The grid's row can be taller than the tile; stretching it would stretch the square art.
    b.set_valign(gtk::Align::Center);
    let art: gtk::Widget = if tile_class.is_empty() {
        let (holder, pic) = ui::art(60, "flat-art", "folder-music-symbolic");
        if let Some(c) = cover_id {
            ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 120);
        }
        holder.upcast()
    } else {
        gtk::Image::builder()
            .icon_name(icon)
            .pixel_size(20)
            .width_request(60)
            .height_request(60)
            .css_classes([tile_class])
            .build()
            .upcast()
    };
    b.append(&art);
    let t = gtk::Label::builder()
        .label(title)
        .xalign(0.0)
        .wrap(true)
        .lines(2)
        .ellipsize(gtk::pango::EllipsizeMode::End)
        .hexpand(true)
        .css_classes(["tile-title"])
        .build();
    if playing {
        t.add_css_class("accent");
    }
    b.append(&t);
    if playing {
        let w = gtk::Image::from_icon_name("nc-waveform-symbolic");
        w.add_css_class("accent");
        w.set_margin_end(14);
        b.append(&w);
    }
    let click = gtk::GestureClick::new();
    let m = m.clone();
    click.connect_released(move |_, _, _, _| m.navigate(r.clone()));
    b.add_controller(click);
    b.set_cursor_from_name(Some("pointer"));
    b.upcast()
}

fn top_row(m: &M, all: &[Track], i: usize, t: &Track) -> gtk::Widget {
    let b = ui::hbox(10);
    b.add_css_class("top-row");
    let (holder, pic) = ui::art(36, "track-art", "folder-music-symbolic");
    if let Some(c) = t.cover_id() {
        ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 72);
    }
    b.append(&holder);
    b.append(
        &gtk::Label::builder()
            .label((i + 1).to_string())
            .width_request(14)
            .xalign(1.0)
            .css_classes(["dim-label", "numeric"])
            .build(),
    );
    b.append(&title_artist(t));
    let click = gtk::GestureClick::new();
    let list = all.to_vec();
    click
        .connect_released(move |_, _, _, _| player().play(&list, Some(i), false, Some("最常播放")));
    b.add_controller(click);
    let cell = Rc::new(RefCell::new(Some((
        table::RowCtx {
            track: t.clone(),
            playlist: None,
            up_next: None,
        },
        i,
    ))));
    table::install_actions(m, &b, &cell, None);
    let menu_click = gtk::GestureClick::builder()
        .button(gdk::BUTTON_SECONDARY)
        .build();
    let c2 = cell.clone();
    menu_click.connect_pressed(move |g, _, x, y| {
        if let (Some(w), Some((c, _))) = (g.widget(), c2.borrow().clone()) {
            table::popup_menu(&w, &table::menu_for(&c), x, y);
        }
    });
    b.add_controller(menu_click);
    b.set_cursor_from_name(Some("pointer"));
    b.upcast()
}

fn title_artist(t: &Track) -> gtk::Box {
    let v = ui::vbox(1);
    v.set_hexpand(true);
    v.set_valign(gtk::Align::Center);
    v.append(&ui::label(&t.title, &["track-title"]));
    v.append(&ui::label(&t.artist, &["dim-label", "caption"]));
    v
}

// ---- 電台 ----

const TINTS: [&str; 6] = ["pink", "blue", "orange", "green", "purple", "teal"];

fn radio(m: &M) -> gtk::Widget {
    need_artists(m);
    need_history(m);
    let c = m.cache.borrow();
    let p = page();
    p.append(&heading("電台", Some("從收藏延伸，不會中斷".into())));
    let plays = artist_plays(&c.tracks);
    let mut top: Vec<&Artist> = c
        .artists
        .iter()
        .filter(|a| plays.get(&a.id).copied().unwrap_or(0) > 0)
        .collect();
    top.sort_by_key(|a| std::cmp::Reverse(plays[&a.id]));
    if !top.is_empty() {
        p.append(&section(m, "演出者電台", None));
        let cards = top
            .iter()
            .take(5)
            .enumerate()
            .map(|(i, a)| {
                let mix = Mix {
                    kind: "電台".into(),
                    name: a.name.clone(),
                    subtitle: format!("以 {} 為中心，混入風格相近的歌", a.name),
                    tint: TINTS[i % 6],
                    tracks: vec![],
                };
                let (m2, id, name) = (m.clone(), a.id.clone(), a.name.clone());
                let art = mix_art(
                    m,
                    &mix.kind,
                    &mix.name,
                    a.cover_id.as_deref(),
                    mix.tint,
                    true,
                );
                card(
                    &art,
                    "",
                    &mix.subtitle,
                    false,
                    false,
                    move || {
                        let station = artist_station(&id, &m2.cache.borrow().tracks);
                        player().play(&station, None, true, Some(&format!("{name} 電台")));
                    },
                    None,
                )
            })
            .collect();
        p.append(&grid(cards, Some(5)));
    }
    let mut genres: HashMap<String, Vec<Track>> = HashMap::new();
    for t in c.tracks.iter().filter(|t| !t.genre.trim().is_empty()) {
        genres
            .entry(t.genre.trim().to_string())
            .or_default()
            .push(t.clone());
    }
    let mut genres: Vec<(String, Vec<Track>)> = genres.into_iter().collect();
    genres.sort_by(|a, b| b.1.len().cmp(&a.1.len()).then(a.0.cmp(&b.0)));
    if !genres.is_empty() {
        p.append(&section(m, "曲風電台", None));
        let cards = genres
            .into_iter()
            .take(5)
            .enumerate()
            .map(|(i, (g, tracks))| {
                let mix = Mix {
                    kind: "曲風".into(),
                    name: g.clone(),
                    subtitle: format!("收藏裡的 {g}"),
                    tint: TINTS[(i + 2) % 6],
                    tracks,
                };
                let (t, src) = (mix.tracks.clone(), format!("{g} 電台"));
                mix_card(m, &mix, true, move || {
                    player().play(&t, None, true, Some(&src))
                })
            })
            .collect();
        p.append(&grid(cards, Some(5)));
    }
    if !c.slots.is_empty() {
        p.append(&section(m, "心情與時段", None));
        let cards = c
            .slots
            .iter()
            .enumerate()
            .map(|(i, (name, tracks))| {
                let mix = Mix {
                    kind: "時段".into(),
                    name: name.clone(),
                    subtitle: "依播放紀錄挑選".into(),
                    tint: TINTS[(i + 4) % 6],
                    tracks: tracks.clone(),
                };
                let (t, src) = (tracks.clone(), format!("{name} 電台"));
                mix_card(m, &mix, true, move || {
                    player().play(&t, None, true, Some(&src))
                })
            })
            .collect();
        p.append(&grid(cards, Some(5)));
    }
    if c.tracks.is_empty() && m.loading("tracks") {
        p.append(&spinner());
    }
    p.upcast()
}

// ---- 專輯 ----

fn albums(m: &M) -> gtk::Widget {
    need_albums(m);
    let c = m.cache.borrow();
    let offered: Vec<Format> = Format::ALL
        .into_iter()
        .filter(|f| {
            *f == Format::All
                || c.albums
                    .iter()
                    .any(|a| f.matches(&a.codec, a.bit_depth, a.sample_rate))
        })
        .collect();
    let format = chosen_format("albums.format");
    let sort = choice("albums.sort", "added");
    let mut list: Vec<&Album> = c
        .albums
        .iter()
        .filter(|a| format.matches(&a.codec, a.bit_depth, a.sample_rate))
        .collect();
    match sort.as_str() {
        "title" => list.sort_by_key(|a| a.title.to_lowercase()),
        "artist" => list.sort_by(|a, b| {
            a.artist
                .to_lowercase()
                .cmp(&b.artist.to_lowercase())
                .then(a.year.cmp(&b.year))
        }),
        "year" => list.sort_by_key(|a| std::cmp::Reverse(a.year)),
        _ => list.sort_by(|a, b| b.added_at.cmp(&a.added_at)),
    }
    let p = page();
    let mut tail = vec![];
    if let Some(f) = format_menu(m, "albums.format", &offered) {
        tail.push(f);
    }
    tail.push(sort_chips(
        m,
        "albums.sort",
        &sort,
        &[
            ("added", "最近加入"),
            ("title", "標題"),
            ("artist", "演出者"),
            ("year", "年份"),
        ],
    ));
    p.append(&heading_with(
        "專輯",
        (!list.is_empty()).then(|| format!("{} 張", list.len())),
        &tail,
    ));
    if list.is_empty() {
        p.append(&if m.loading("albums") {
            spinner()
        } else {
            empty("media-optical-symbolic", "沒有專輯")
        });
    } else {
        p.append(&grid(
            list.iter()
                .map(|a| album_card(m, &a.id, a.cover_id.as_deref(), &a.title, &a.artist))
                .collect(),
            None,
        ));
    }
    p.upcast()
}

fn album(m: &M, id: &str) -> gtk::Widget {
    need_album(m, id);
    let Some(d) = m.cache.borrow().album_details.get(id).cloned() else {
        return spinner();
    };
    let a = &d.album;
    if !a.artist_id.is_empty() {
        need_artist(m, &a.artist_id);
    }
    let p = page();
    // Favorites are per song, so the album's heart is all of its songs.
    let loved = !d.tracks.is_empty() && d.tracks.iter().all(|t| player().is_fav(&t.id));
    let heart = round_button(
        if loved {
            "nc-heart-filled-symbolic"
        } else {
            "nc-heart-symbolic"
        },
        if loved {
            "取消喜好項目"
        } else {
            "加入喜好項目"
        },
    );
    let tracks = d.tracks.clone();
    let m2 = m.clone();
    heart.connect_clicked(move |_| {
        let p = player();
        for t in &tracks {
            if p.is_fav(&t.id) == loved {
                p.set_fav(&t.id, !loved);
            }
        }
        m2.refresh();
    });
    let menu = gio::Menu::new();
    menu.append(Some("插播下一首"), Some("album.next"));
    menu.append(Some("加入播放清單…"), Some("album.add"));
    let group = gio::SimpleActionGroup::new();
    let next = gio::SimpleAction::new("next", None);
    let tracks = d.tracks.clone();
    next.connect_activate(move |_, _| {
        for t in tracks.iter().rev() {
            player().play_next(t);
        }
    });
    group.add_action(&next);
    let add = gio::SimpleAction::new("add", None);
    let (m2, ids) = (
        m.clone(),
        d.tracks.iter().map(|t| t.id.clone()).collect::<Vec<_>>(),
    );
    add.connect_activate(move |_, _| super::pick_playlist(&m2, ids.clone()));
    group.add_action(&add);
    p.insert_action_group("album", Some(&group));
    let meta = [
        d.tracks
            .first()
            .map(|t| t.genre.clone())
            .unwrap_or_default(),
        if a.year > 0 {
            a.year.to_string()
        } else {
            String::new()
        },
        format_badge(&a.codec, a.bit_depth, a.sample_rate),
    ]
    .into_iter()
    .filter(|s| !s.is_empty())
    .collect::<Vec<_>>()
    .join("・");
    let by = (!a.artist.is_empty()).then(|| {
        (
            a.artist.as_str(),
            (!a.artist_id.is_empty()).then(|| Route::Artist(a.artist_id.clone())),
            m,
        )
    });
    p.append(&header(
        "專輯",
        &a.title,
        by,
        &meta,
        &cover(m, a.cover_id.as_deref(), "cover-large", 700),
        &play_buttons(
            &d.tracks,
            &a.title,
            &[heart.upcast(), round_menu(&menu).upcast()],
        ),
    ));
    let plays = d.tracks.iter().any(|t| t.plays.is_some());
    p.append(&table::embedded(
        m,
        d.tracks.clone(),
        Opts {
            number: Number::Track,
            artist: false,
            album: false,
            artwork: false,
            plays,
            album_artist: Some(a.artist.clone()),
            source: Some(a.title.clone()),
            ..Default::default()
        },
    ));
    let mut foot = vec![];
    if let Some(r) = release_date(&a.released) {
        foot.push(r);
    }
    foot.push(format!(
        "{} 首歌曲・{}",
        d.tracks.len(),
        total_length(a.duration_ms)
    ));
    p.append(
        &gtk::Label::builder()
            .label(foot.join("\n"))
            .xalign(0.0)
            .css_classes(["dim-label", "album-foot"])
            .build(),
    );
    let more: Vec<Album> = m
        .cache
        .borrow()
        .artist_details
        .get(&a.artist_id)
        .map(|ad| ad.albums.iter().filter(|x| x.id != a.id).cloned().collect())
        .unwrap_or_default();
    if !more.is_empty() {
        p.append(&section(m, &format!("更多 {} 的作品", a.artist), None));
        p.append(&grid(
            more.iter()
                .map(|x| {
                    album_card(
                        m,
                        &x.id,
                        x.cover_id.as_deref(),
                        &x.title,
                        &if x.year > 0 {
                            x.year.to_string()
                        } else {
                            String::new()
                        },
                    )
                })
                .collect(),
            Some(COLUMNS),
        ));
    }
    p.upcast()
}

// ---- 演出者 ----

fn artists(m: &M) -> gtk::Widget {
    need_artists(m);
    let c = m.cache.borrow();
    let sort = choice("artists.sort", "name");
    let mut list: Vec<&Artist> = c.artists.iter().collect();
    if sort == "plays" {
        let plays = artist_plays(&c.tracks);
        list.sort_by_key(|a| std::cmp::Reverse(plays.get(&a.id).copied().unwrap_or(0)));
    } else {
        list.sort_by_key(|a| a.name.to_lowercase());
    }
    let p = page();
    let chips = sort_chips(
        m,
        "artists.sort",
        &sort,
        &[("name", "名稱"), ("plays", "最常播放")],
    );
    p.append(&heading_with(
        "演出者",
        (!list.is_empty()).then(|| format!("{} 位", list.len())),
        &[chips],
    ));
    if list.is_empty() {
        p.append(&if m.loading("artists") {
            spinner()
        } else {
            empty("audio-input-microphone-symbolic", "沒有演出者")
        });
    } else {
        p.append(&grid(
            list.iter()
                .map(|a| artist_card(m, a, &format!("{} 首", a.tracks)))
                .collect(),
            None,
        ));
    }
    p.upcast()
}

fn artist(m: &M, id: &str) -> gtk::Widget {
    need_artist(m, id);
    need_artists(m);
    let id2 = id.to_string();
    m.fetch(
        &format!("artist-tracks:{id}"),
        move |s| {
            s.get(api::paths::MUSIC_TRACKS, &[("artist", &id2)])
                .map(distinct_songs)
        },
        {
            let id = id.to_string();
            move |c, v| {
                c.artist_tracks.insert(id, v);
            }
        },
    );
    let c = m.cache.borrow();
    let Some(d) = c.artist_details.get(id) else {
        return spinner();
    };
    let tracks = c.artist_tracks.get(id).cloned().unwrap_or_default();
    let p = page();
    p.add_css_class("artist-page");
    p.append(&hero(m, &d.artist, &tracks));
    let mut popular = tracks.clone();
    popular.sort_by_key(|t| std::cmp::Reverse(t.plays()));
    popular.truncate(5);
    if !popular.is_empty() {
        p.append(&section(m, "熱門歌曲", None));
        let plays = popular.iter().any(|t| t.plays.is_some());
        p.append(&table::embedded(
            m,
            popular.clone(),
            Opts {
                number: Number::Index,
                artist: false,
                artwork: false,
                plays,
                source: Some(d.artist.name.clone()),
                ..Default::default()
            },
        ));
    }
    if !d.albums.is_empty() {
        p.append(&section(m, "專輯", None));
        p.append(&grid(
            d.albums
                .iter()
                .map(|a| {
                    album_card(
                        m,
                        &a.id,
                        a.cover_id.as_deref(),
                        &a.title,
                        &if a.year > 0 {
                            a.year.to_string()
                        } else {
                            String::new()
                        },
                    )
                })
                .collect(),
            Some(COLUMNS),
        ));
    }
    if tracks.len() > popular.len() {
        p.append(&section(m, "所有歌曲", None));
        p.append(&table::embedded(
            m,
            tracks.clone(),
            Opts {
                artist: false,
                source: Some(d.artist.name.clone()),
                ..Default::default()
            },
        ));
    }
    // Artists whose main genre is this one's, most played first.
    let mut by_artist: HashMap<&str, Vec<&Track>> = HashMap::new();
    for t in &c.tracks {
        by_artist.entry(t.artist_id.as_str()).or_default().push(t);
    }
    let mine = main_genre(
        by_artist
            .get(id)
            .cloned()
            .unwrap_or_else(|| tracks.iter().collect()),
    );
    if let Some(g) = mine {
        let plays = artist_plays(&c.tracks);
        let mut similar: Vec<&Artist> = c
            .artists
            .iter()
            .filter(|a| {
                a.id != id
                    && main_genre(by_artist.get(a.id.as_str()).cloned().unwrap_or_default())
                        .as_deref()
                        == Some(g.as_str())
            })
            .collect();
        similar.sort_by_key(|a| std::cmp::Reverse(plays.get(&a.id).copied().unwrap_or(0)));
        if !similar.is_empty() {
            p.append(&section(m, "相似的演出者", None));
            p.append(&grid(
                similar
                    .iter()
                    .take(5)
                    .map(|a| artist_card(m, a, "演出者"))
                    .collect(),
                Some(5),
            ));
        }
    }
    p.upcast()
}

/// The artist's picture across the page, fading into it, with the name and actions over it.
fn hero(m: &M, a: &Artist, tracks: &[Track]) -> gtk::Widget {
    let o = gtk::Overlay::builder()
        .height_request(300)
        .css_classes(["artist-hero"])
        .overflow(gtk::Overflow::Hidden)
        .build();
    let pic = gtk::Picture::builder()
        .content_fit(gtk::ContentFit::Cover)
        .can_shrink(true)
        .build();
    if let Some(c) = &a.cover_id {
        ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 1200);
    }
    o.set_child(Some(&pic));
    o.add_overlay(&gtk::Box::builder().css_classes(["hero-fade"]).build());
    let col = ui::vbox(4);
    col.set_valign(gtk::Align::End);
    col.set_halign(gtk::Align::Start);
    col.add_css_class("hero-texts");
    col.append(&ui::label(&a.name, &["hero-name"]));
    col.append(&ui::label(
        &format!("{} 首歌曲・{} 張專輯", a.tracks, a.albums),
        &["hero-meta"],
    ));
    let station = gtk::Button::builder()
        .label("演出者電台")
        .css_classes(["pill"])
        .sensitive(!tracks.is_empty())
        .build();
    let (m2, id, name, own) = (m.clone(), a.id.clone(), a.name.clone(), tracks.to_vec());
    station.connect_clicked(move |_| {
        let list = artist_station(&id, &m2.cache.borrow().tracks);
        player().play(
            if list.is_empty() { &own } else { &list },
            None,
            true,
            Some(&format!("{name} 電台")),
        );
    });
    col.append(&play_buttons(tracks, &a.name, &[station.upcast()]));
    o.add_overlay(&col);
    o.upcast()
}

// ---- 歌曲 and its lists ----

fn songs(m: &M, list: List) -> gtk::Widget {
    let (title, key, format_key) = match list {
        List::All => ("歌曲", "tracks", "songs.format"),
        List::Lossless => ("高解析度與無損", "tracks", "lossless.format"),
        List::Favorites => ("喜好項目", "favorites", "favorites.format"),
        List::Recent => ("最近播放", "recent", "recent.format"),
        List::Top => ("最常播放", "top", "top.format"),
    };
    match list {
        List::Recent => need_recent(m),
        List::Top => need_top(m),
        List::Favorites => m.fetch(
            "favorites",
            |s| {
                s.get(api::paths::MUSIC_TRACKS, &[("fav", "1")])
                    .map(distinct_songs)
            },
            |c, v| c.favorites = v,
        ),
        _ => {}
    }
    let c = m.cache.borrow();
    let all: Vec<Track> = match list {
        List::All => c.tracks.clone(),
        List::Lossless => c
            .tracks
            .iter()
            .filter(|t| is_lossless(&t.codec))
            .cloned()
            .collect(),
        List::Favorites => {
            // Hearts changed on this device show at once, before the list is read again.
            let p = player();
            let favs = &p.st.borrow().favs;
            let mut v: Vec<Track> = c
                .favorites
                .iter()
                .filter(|t| favs.contains(&t.id))
                .cloned()
                .collect();
            v.extend(
                c.tracks
                    .iter()
                    .filter(|t| favs.contains(&t.id) && !c.favorites.iter().any(|f| f.id == t.id))
                    .cloned(),
            );
            v
        }
        List::Recent => c.recent.clone(),
        List::Top => c.top.clone(),
    };
    drop(c);
    let offered: Vec<Format> = Format::ALL
        .into_iter()
        .filter(|f| {
            *f == Format::All
                || (list != List::Lossless || *f != Format::Lossless)
                    && all
                        .iter()
                        .any(|t| f.matches(&t.codec, t.bit_depth, t.sample_rate))
        })
        .collect();
    let format = chosen_format(format_key);
    let tracks: Vec<Track> = all
        .into_iter()
        .filter(|t| format.matches(&t.codec, t.bit_depth, t.sample_rate))
        .collect();
    let sortable = matches!(list, List::All | List::Lossless);
    let outer = ui::vbox(0);
    outer.add_css_class("self-scroll");
    let mut tail = vec![];
    if let Some(f) = format_menu(m, format_key, &offered) {
        tail.push(f);
    }
    let top = heading_with(
        title,
        (!tracks.is_empty()).then(|| format!("{} 首", tracks.len())),
        &tail,
    );
    top.add_css_class("music-content");
    outer.append(&top);
    if tracks.is_empty() {
        outer.append(&if m.loading(key) {
            spinner()
        } else {
            empty("folder-music-symbolic", "沒有歌曲")
        });
        return outer.upcast();
    }
    let plays = tracks.iter().any(|t| t.plays.is_some());
    let opts = Opts {
        number: if sortable {
            Number::None
        } else {
            Number::Index
        },
        plays,
        added: sortable,
        source: Some(title.into()),
        sortable,
        ..Default::default()
    };
    let (head, rows) = table::table(m, tracks, opts);
    head.add_css_class("music-content");
    outer.append(&head);
    let sw = gtk::ScrolledWindow::builder()
        .child(&rows)
        .vexpand(true)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .name("page-scroll")
        .build();
    rows.add_css_class("music-content");
    outer.append(&sw);
    outer.upcast()
}

// ---- 播放清單 ----

fn playlists(m: &M) -> gtk::Widget {
    let c = m.cache.borrow();
    let p = page();
    p.append(&heading(
        "播放清單",
        (!c.playlists.is_empty()).then(|| format!("{} 個", c.playlists.len())),
    ));
    if c.playlists.is_empty() {
        if m.loading("playlists") {
            p.append(&spinner());
        } else {
            let status = adw::StatusPage::builder()
                .icon_name("view-list-symbolic")
                .title("沒有播放清單")
                .vexpand(true)
                .build();
            let b = gtk::Button::builder()
                .label("新播放清單")
                .css_classes(["pill", "suggested-action"])
                .halign(gtk::Align::Center)
                .build();
            let m2 = m.clone();
            b.connect_clicked(move |_| super::new_playlist(&m2, vec![]));
            status.set_child(Some(&b));
            p.append(&status);
        }
        return p.upcast();
    }
    let mut cards = vec![];
    let add_art = gtk::Box::builder().css_classes(["new-playlist"]).build();
    add_art.append(
        &gtk::Image::builder()
            .icon_name("list-add-symbolic")
            .pixel_size(30)
            .hexpand(true)
            .halign(gtk::Align::Center)
            .build(),
    );
    let m2 = m.clone();
    cards.push(card(
        &ui::square(&add_art),
        "新播放清單",
        "",
        false,
        false,
        move || super::new_playlist(&m2, vec![]),
        None,
    ));
    for pl in &c.playlists {
        need_playlist(m, &pl.id);
        let tracks = c
            .playlist_details
            .get(&pl.id)
            .map(|d| d.tracks.clone())
            .unwrap_or_default();
        let (m2, id) = (m.clone(), pl.id.clone());
        cards.push(card(
            &mosaic(m, &tracks, pl.cover_id.as_deref(), "cover", 330),
            &pl.name,
            &format!("{} 首", pl.tracks),
            false,
            false,
            move || m2.navigate(Route::Playlist(id.clone())),
            None,
        ));
    }
    p.append(&grid(cards, None));
    p.upcast()
}

fn playlist(m: &M, id: &str) -> gtk::Widget {
    need_playlist(m, id);
    let Some(d) = m.cache.borrow().playlist_details.get(id).cloned() else {
        return spinner();
    };
    let pl = &d.playlist;
    let p = page();
    let menu = gio::Menu::new();
    menu.append(Some("重新命名"), Some("playlist.rename"));
    let danger = gio::Menu::new();
    danger.append(Some("刪除播放清單"), Some("playlist.delete"));
    menu.append_section(None, &danger);
    let group = gio::SimpleActionGroup::new();
    let rename = gio::SimpleAction::new("rename", None);
    let (m2, pid, name) = (m.clone(), id.to_string(), pl.name.clone());
    rename.connect_activate(move |_, _| {
        let (m3, pid) = (m2.clone(), pid.clone());
        ui::ask_name(&m2.window(), "重新命名", &name, "儲存", move |n| {
            let (s, m4, pid2, pid3) = (m3.s.clone(), m3.clone(), pid.clone(), pid.clone());
            ui::spawn(
                move || {
                    s.send(
                        "PUT",
                        &api::paths::playlist_rename(&pid2),
                        &[],
                        Some(serde_json::json!({ "name": n })),
                    )
                },
                move |r| match r {
                    Ok(()) => reload_playlist(&m4, &pid3),
                    Err(e) => m4.toast(&e),
                },
            );
        });
    });
    group.add_action(&rename);
    let delete = gio::SimpleAction::new("delete", None);
    let (m2, pid) = (m.clone(), id.to_string());
    delete.connect_activate(move |_, _| {
        let (m3, pid) = (m2.clone(), pid.clone());
        ui::confirm(
            &m2.window(),
            "刪除這個播放清單？",
            "",
            "刪除",
            move || {
                let (s, m4, pid2, pid3) = (m3.s.clone(), m3.clone(), pid.clone(), pid.clone());
                ui::spawn(
                    move || s.send("DELETE", &api::paths::playlist_delete(&pid2), &[], None),
                    move |r| match r {
                        Ok(()) => {
                            m4.cache.borrow_mut().playlists.retain(|x| x.id != pid3);
                            m4.forget("playlists");
                            m4.go_back();
                            m4.data.emit();
                        }
                        Err(e) => m4.toast(&e),
                    },
                );
            },
        );
    });
    group.add_action(&delete);
    p.insert_action_group("playlist", Some(&group));
    let mut meta = vec![format!("{} 首歌曲", d.tracks.len())];
    if !d.tracks.is_empty() {
        meta.push(total_length(pl.duration_ms));
    }
    let day = api::fmt_day(&pl.updated_at);
    if !day.is_empty() {
        meta.push(format!("最近更新 {day}"));
    }
    p.append(&header(
        "播放清單",
        &pl.name,
        None,
        &meta.join("・"),
        &mosaic(m, &d.tracks, pl.cover_id.as_deref(), "cover-large", 700),
        &play_buttons(
            &d.tracks,
            &pl.name,
            &[{
                let b = round_menu(&menu);
                if let Some(pop) = b.popover() {
                    pop.add_css_class("file-menu");
                }
                b.upcast()
            }],
        ),
    ));
    p.append(&table::embedded(
        m,
        d.tracks.clone(),
        Opts {
            number: Number::Index,
            artist: false,
            added: true,
            artist_under: true,
            source: Some(pl.name.clone()),
            playlist: Some(id.to_string()),
            ..Default::default()
        },
    ));
    let recs = recommendations(&d.tracks, &m.cache.borrow().tracks);
    if !recs.is_empty() {
        p.append(&section(m, "推薦歌曲", None));
        let list = ui::vbox(0);
        list.add_css_class("recommendations");
        for t in recs {
            let row = ui::hbox(10);
            row.add_css_class("rec-row");
            let (holder, pic) = ui::art(32, "track-art", "folder-music-symbolic");
            if let Some(c) = t.cover_id() {
                ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 64);
            }
            row.append(&holder);
            // Equal halves, so 專輯 starts at the same x on every row.
            let mid = gtk::Box::builder()
                .homogeneous(true)
                .hexpand(true)
                .spacing(10)
                .build();
            mid.append(&title_artist(&t));
            mid.append(&ui::label(&t.album, &["dim-label"]));
            row.append(&mid);
            let add = gtk::Button::builder()
                .label("加入")
                .css_classes(["pill", "small"])
                .valign(gtk::Align::Center)
                .build();
            let (m2, pid, tid) = (m.clone(), id.to_string(), t.id.clone());
            add.connect_clicked(move |_| {
                let (s, m3, pid2, pid3, tid) = (
                    m2.s.clone(),
                    m2.clone(),
                    pid.clone(),
                    pid.clone(),
                    tid.clone(),
                );
                ui::spawn(
                    move || {
                        s.send(
                            "POST",
                            &api::paths::playlist_add_items(&pid2),
                            &[],
                            Some(serde_json::json!({ "trackIds": [tid] })),
                        )
                    },
                    move |r| match r {
                        Ok(()) => reload_playlist(&m3, &pid3),
                        Err(e) => m3.toast(&e),
                    },
                );
            });
            row.append(&add);
            let click = gtk::GestureClick::new();
            let t2 = t.clone();
            click.connect_released(move |_, n, _, _| {
                if n == 2 {
                    player().play(std::slice::from_ref(&t2), None, false, None);
                }
            });
            row.add_controller(click);
            list.append(&row);
        }
        p.append(&list);
    }
    p.upcast()
}

// ---- search ----

fn search(m: &M, q: &str) -> gtk::Widget {
    need_artists(m);
    need_albums(m);
    let key = format!("search:{q}");
    let q2 = q.to_string();
    m.fetch(
        &key,
        move |s| {
            s.get(api::paths::MUSIC_TRACKS, &[("q", &q2)])
                .map(distinct_songs)
                .map(|v| (q2, v))
        },
        |c, (q, v)| {
            c.search.insert(q, v);
        },
    );
    let c = m.cache.borrow();
    let needle = q.to_lowercase();
    let artists: Vec<&Artist> = c
        .artists
        .iter()
        .filter(|a| a.name.to_lowercase().contains(&needle))
        .take(6)
        .collect();
    let albums: Vec<&Album> = c
        .albums
        .iter()
        .filter(|a| {
            a.title.to_lowercase().contains(&needle) || a.artist.to_lowercase().contains(&needle)
        })
        .take(6)
        .collect();
    let songs = c.search.get(q).cloned().unwrap_or_default();
    let p = page();
    if artists.is_empty() && albums.is_empty() && songs.is_empty() {
        if m.loading(&key) {
            p.append(&spinner());
        } else {
            p.append(
                &adw::StatusPage::builder()
                    .icon_name("system-search-symbolic")
                    .title("沒有結果")
                    .description(format!("找不到「{q}」"))
                    .vexpand(true)
                    .build(),
            );
        }
        return p.upcast();
    }
    if let Some(best) = songs.first() {
        p.append(&section(m, "最佳結果", None));
        let row = ui::hbox(18);
        row.add_css_class("best-result");
        let (holder, pic) = ui::art(96, "cover", "folder-music-symbolic");
        if let Some(c) = best.cover_id() {
            ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 300);
        }
        row.append(&holder);
        let texts = ui::vbox(4);
        texts.set_valign(gtk::Align::Center);
        texts.set_hexpand(true);
        texts.append(&ui::label(&best.title, &["title-2"]));
        texts.append(&ui::label(
            &format!("歌曲・{}", best.artist),
            &["dim-label"],
        ));
        row.append(&texts);
        let play = gtk::Button::builder()
            .icon_name("media-playback-start-symbolic")
            .css_classes(["circular", "suggested-action", "big-play"])
            .valign(gtk::Align::Center)
            .tooltip_text("播放")
            .build();
        let list = songs.clone();
        play.connect_clicked(move |_| player().play(&list, Some(0), false, None));
        row.append(&play);
        p.append(&row);
    }
    if !artists.is_empty() {
        p.append(&section(m, "演出者", None));
        p.append(&grid(
            artists
                .iter()
                .map(|a| artist_card(m, a, &format!("{} 首歌曲", a.tracks)))
                .collect(),
            Some(COLUMNS),
        ));
    }
    if !albums.is_empty() {
        p.append(&section(m, "專輯", None));
        p.append(&grid(
            albums
                .iter()
                .map(|a| album_card(m, &a.id, a.cover_id.as_deref(), &a.title, &a.artist))
                .collect(),
            Some(COLUMNS),
        ));
    }
    if !songs.is_empty() {
        p.append(&section(m, "歌曲", None));
        p.append(&table::embedded(m, songs, Opts::default()));
    }
    p.upcast()
}
