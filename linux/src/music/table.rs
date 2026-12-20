//! The song table (Music.app's): a double click or Enter plays from that row; hovering a row shows its
//! play button, heart and ⋯; the column titles sort 歌曲; a playlist's rows can be dragged into order.
//! Also each song's actions, for its ⋯ button and right-click menu.

use super::model::Track;
use super::{M, Route, player};
use crate::api;
use crate::ui;
use adw::prelude::*;
use gtk::{gdk, gio, glib};
use std::cell::{Cell, RefCell};
use std::rc::Rc;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Number {
    None,
    Track,
    Index,
}

#[derive(Clone)]
pub struct Opts {
    pub number: Number,
    pub artist: bool,
    pub album: bool,
    pub artwork: bool,
    pub plays: bool,
    pub added: bool,
    /// An album's table: a song's artist only under its title, and only when it isn't the album's.
    pub album_artist: Option<String>,
    /// Each song's artist under its title, in place of an 演出者 column (a playlist's table).
    pub artist_under: bool,
    /// For the queue's 來自「…」.
    pub source: Option<String>,
    /// A playlist's table: 從播放清單移除 and drag to reorder.
    pub playlist: Option<String>,
    pub sortable: bool,
}

impl Default for Opts {
    fn default() -> Self {
        Opts {
            number: Number::None,
            artist: true,
            album: true,
            artwork: true,
            plays: false,
            added: false,
            album_artist: None,
            artist_under: false,
            source: None,
            playlist: None,
            sortable: false,
        }
    }
}

/// 演出者 and 專輯 take set shares of the table's width and 歌曲 the rest, as the Mac's table does.
#[derive(Default)]
struct Columns {
    width: Cell<i32>,
    resized: ui::Listeners,
}

impl Columns {
    /// Keeps `w` at its column's share of the table, now and whenever the table is resized.
    fn share(self: &Rc<Self>, w: &impl IsA<gtk::Widget>, o: &Opts, album: bool) {
        let fraction = match (album, o.artist && o.album) {
            (false, true) => 0.15,
            (false, false) => 0.24,
            (true, true) => 0.21,
            (true, false) => 0.28,
        };
        let me = Rc::downgrade(self);
        let set = move |w: &gtk::Widget| {
            if let Some(c) = me.upgrade() {
                w.set_size_request((c.width.get() as f64 * fraction) as i32, -1);
            }
        };
        let w = w.clone().upcast::<gtk::Widget>();
        set(&w);
        self.resized.watch(&w, set);
    }
}

/// A column title's button, with its key and its title without the sort arrow.
type SortButton = (Key, gtk::Button, &'static str);

/// What a row menu item does.
type RowAction = Box<dyn Fn(&M, &RowCtx)>;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Key {
    Title,
    Artist,
    Album,
    Added,
    Plays,
    Time,
}

/// What a row's actions act on.
#[derive(Clone)]
pub struct RowCtx {
    pub track: Track,
    pub playlist: Option<String>,
    /// Set on a queue row, for 從待播清單移除.
    pub up_next: Option<usize>,
}

/// A table that grows with its rows, for pages that scroll as a whole.
pub fn embedded(m: &M, tracks: Vec<Track>, o: Opts) -> gtk::Widget {
    let (head, list) = table(m, tracks, o);
    let b = ui::vbox(0);
    b.add_css_class("track-table");
    b.append(&head);
    b.append(&list);
    b.upcast()
}

/// The column titles and the rows, apart, so a long list can scroll under fixed titles.
pub fn table(m: &M, tracks: Vec<Track>, o: Opts) -> (gtk::Box, gtk::ListView) {
    let store = gio::ListStore::new::<glib::BoxedAnyObject>();
    for t in &tracks {
        store.append(&glib::BoxedAnyObject::new(t.clone()));
    }
    let rows: Rc<RefCell<Vec<Track>>> = Rc::new(RefCell::new(tracks.clone()));
    let selection = gtk::SingleSelection::builder()
        .model(&store)
        .autoselect(false)
        .can_unselect(true)
        .build();
    let factory = gtk::SignalListItemFactory::new();
    let list = gtk::ListView::builder()
        .model(&selection)
        .factory(&factory)
        .single_click_activate(false)
        .css_classes(["track-list"])
        .build();
    let o = Rc::new(o);
    let cols = Rc::new(Columns::default());
    let c = cols.clone();
    list.add_tick_callback(move |w, _| {
        if c.width.replace(w.width()) != w.width() {
            c.resized.emit();
        }
        glib::ControlFlow::Continue
    });

    let (m2, o2, store2, rows2, cols2) = (
        m.clone(),
        o.clone(),
        store.clone(),
        rows.clone(),
        cols.clone(),
    );
    factory.connect_setup(move |_, li| {
        let li = li.downcast_ref::<gtk::ListItem>().unwrap();
        setup_row(&m2, &o2, &cols2, li, &store2, &rows2);
    });

    let (m2, o2, rows2) = (m.clone(), o.clone(), rows.clone());
    list.connect_activate(move |_, pos| {
        player().play(
            &rows2.borrow(),
            Some(pos as usize),
            false,
            o2.source.as_deref(),
        );
        let _ = &m2;
    });

    // The selection follows the song when playback moves on (next, auto-advance), so the
    // highlighted row never stays on one that stopped playing. Only a song change moves it,
    // so a row picked while the same song plays keeps its highlight.
    let (rows2, last) = (rows.clone(), RefCell::new(None::<String>));
    player().changed.watch(&selection, move |sel| {
        let id = player().st.borrow().current().map(|t| t.id.clone());
        if *last.borrow() == id {
            return;
        }
        let pos = id
            .as_ref()
            .and_then(|id| rows2.borrow().iter().position(|t| &t.id == id));
        last.replace(id);
        match pos {
            Some(p) => sel.set_selected(p as u32),
            None => sel.set_selected(gtk::INVALID_LIST_POSITION),
        }
    });

    let head = header(&o, &cols, &store, &rows, &tracks);
    (head, list)
}

fn header(
    o: &Rc<Opts>,
    cols: &Rc<Columns>,
    store: &gio::ListStore,
    rows: &Rc<RefCell<Vec<Track>>>,
    original: &[Track],
) -> gtk::Box {
    let head = ui::hbox(10);
    head.add_css_class("track-head");
    let sort: Rc<RefCell<Option<(Key, bool)>>> = Rc::default();
    let buttons: Rc<RefCell<Vec<SortButton>>> = Rc::default();
    let original = Rc::new(original.to_vec());
    // width: a fixed width, -1 for 歌曲 (the rest), -2 for 演出者's share, -3 for 專輯's.
    let col = |title: &'static str, key: Key, width: i32, right: bool| -> gtk::Widget {
        if o.sortable {
            let b = gtk::Button::builder()
                .label(title)
                .css_classes(["flat", "col-head"])
                .build();
            if let Some(l) = b.child().and_downcast::<gtk::Label>() {
                l.set_xalign(if right { 1.0 } else { 0.0 });
            }
            set_width(&b, width, cols, o);
            let (sort, buttons2, store, rows, original) = (
                sort.clone(),
                buttons.clone(),
                store.clone(),
                rows.clone(),
                original.clone(),
            );
            b.connect_clicked(move |_| {
                let next = match *sort.borrow() {
                    Some((k, up)) if k == key => (key, !up),
                    _ => (key, key != Key::Added && key != Key::Plays),
                };
                *sort.borrow_mut() = Some(next);
                for (k, b, t) in buttons2.borrow().iter() {
                    b.set_label(&if *k == key {
                        format!("{t} {}", if next.1 { "↑" } else { "↓" })
                    } else {
                        t.to_string()
                    });
                    if *k == key {
                        b.add_css_class("sorted")
                    } else {
                        b.remove_css_class("sorted")
                    }
                }
                let mut v = (*original).clone();
                sort_tracks(&mut v, next.0, next.1);
                store.remove_all();
                for t in &v {
                    store.append(&glib::BoxedAnyObject::new(t.clone()));
                }
                *rows.borrow_mut() = v;
            });
            buttons.borrow_mut().push((key, b.clone(), title));
            b.upcast()
        } else {
            let l = gtk::Label::builder()
                .label(title)
                .xalign(if right { 1.0 } else { 0.0 })
                .css_classes(["col-head"])
                .build();
            set_width(&l, width, cols, o);
            l.upcast()
        }
    };
    if o.number != Number::None {
        let l = gtk::Label::builder()
            .label("#")
            .xalign(1.0)
            .width_request(36)
            .css_classes(["col-head"])
            .build();
        head.append(&l);
    }
    if o.artwork {
        head.append(&gtk::Box::builder().width_request(ART).build());
    }
    head.append(&col("歌曲", Key::Title, -1, false));
    if o.artist {
        head.append(&col("演出者", Key::Artist, -2, false));
    }
    if o.album {
        head.append(&col("專輯", Key::Album, -3, false));
    }
    if o.added {
        head.append(&col("加入日期", Key::Added, ADDED, true));
    }
    if o.plays {
        head.append(&col("播放次數", Key::Plays, PLAYS, true));
    }
    head.append(&gtk::Box::builder().width_request(ACTIONS).build());
    head.append(&col("時間", Key::Time, 46, true));
    head
}

// The Mac table's fixed columns.
const ART: i32 = 34;
const ADDED: i32 = 70;
const PLAYS: i32 = 52;
const ACTIONS: i32 = 38;

fn set_width(w: &impl IsA<gtk::Widget>, width: i32, cols: &Rc<Columns>, o: &Opts) {
    match width {
        -1 => w.set_hexpand(true),
        -2 | -3 => cols.share(w, o, width == -3),
        _ => w.set_size_request(width, -1),
    }
}

fn sort_tracks(v: &mut [Track], key: Key, up: bool) {
    let natural = |a: &str, b: &str| a.to_lowercase().cmp(&b.to_lowercase());
    v.sort_by(|a, b| {
        let o = match key {
            Key::Title => natural(&a.title, &b.title),
            Key::Artist => natural(&a.artist, &b.artist),
            Key::Album => natural(&a.album, &b.album),
            Key::Added => a.added_at.cmp(&b.added_at),
            Key::Plays => a.plays().cmp(&b.plays()),
            Key::Time => a.duration_ms.cmp(&b.duration_ms),
        };
        if up { o } else { o.reverse() }
    });
}

fn setup_row(
    m: &M,
    o: &Rc<Opts>,
    cols: &Rc<Columns>,
    li: &gtk::ListItem,
    store: &gio::ListStore,
    rows: &Rc<RefCell<Vec<Track>>>,
) {
    let row = ui::hbox(10);
    row.add_css_class("track-row");
    let cell: Rc<RefCell<Option<(RowCtx, usize)>>> = Rc::default();

    // # column: the number, or the playing song's mark; the play button under the pointer.
    let num = gtk::Label::builder()
        .xalign(1.0)
        .css_classes(["dim-label", "numeric"])
        .build();
    let now_icon = gtk::Image::from_icon_name("nc-waveform-symbolic");
    now_icon.add_css_class("accent");
    now_icon.set_halign(gtk::Align::End);
    let num_stack = gtk::Stack::builder().css_classes(["num-cell"]).build();
    num_stack.add_named(&num, Some("num"));
    num_stack.add_named(&now_icon, Some("now"));
    let play_btn = gtk::Button::builder()
        .icon_name("media-playback-start-symbolic")
        .css_classes(["flat", "circular", "hover-only", "row-play"])
        .halign(gtk::Align::End)
        .valign(gtk::Align::Center)
        .tooltip_text("播放")
        .build();
    let num_cell = gtk::Overlay::builder()
        .child(&num_stack)
        .width_request(36)
        .build();
    if o.number != Number::None {
        num_cell.add_overlay(&play_btn);
        row.append(&num_cell);
    }

    let (art, pic) = ui::art(ART, "track-art", "folder-music-symbolic");
    art.set_valign(gtk::Align::Center);
    if o.artwork {
        if o.number == Number::None {
            // Without a number column, the cover is where the row's play button goes.
            play_btn.set_halign(gtk::Align::Fill);
            play_btn.add_css_class("on-art");
            art.add_overlay(&play_btn);
        }
        row.append(&art);
    }

    let title = ui::label("", &["track-title"]);
    let badge = gtk::Label::builder()
        .css_classes(["hires-badge"])
        .tooltip_text("高解析度")
        .visible(false)
        .build();
    let title_line = ui::hbox(6);
    title_line.append(&title);
    title_line.append(&badge);
    let under = ui::label("", &["dim-label", "caption"]);
    let texts = ui::vbox(1);
    texts.set_valign(gtk::Align::Center);
    texts.set_hexpand(true);
    texts.append(&title_line);
    texts.append(&under);
    row.append(&texts);

    // The share alone sets these widths; a long name would otherwise take room from 歌曲 row by row.
    let artist = ui::label("", &["dim-label"]);
    artist.set_max_width_chars(1);
    cols.share(&artist, o, false);
    if o.artist {
        row.append(&artist);
    }
    let album = ui::label("", &["dim-label"]);
    album.set_max_width_chars(1);
    cols.share(&album, o, true);
    if o.album {
        row.append(&album);
    }
    let added = gtk::Label::builder()
        .xalign(1.0)
        .width_request(ADDED)
        .css_classes(["dim-label", "numeric"])
        .build();
    if o.added {
        row.append(&added);
    }
    let plays = gtk::Label::builder()
        .xalign(1.0)
        .width_request(PLAYS)
        .css_classes(["dim-label", "numeric"])
        .build();
    if o.plays {
        row.append(&plays);
    }
    let heart = gtk::Button::builder()
        .icon_name("nc-heart-symbolic")
        .css_classes(["flat", "circular", "heart", "hover-only"])
        .valign(gtk::Align::Center)
        .build();
    let more = gtk::MenuButton::builder()
        .icon_name("view-more-symbolic")
        .css_classes(["flat", "circular", "hover-only", "accent-icon"])
        .valign(gtk::Align::Center)
        .tooltip_text("更多")
        .build();
    let tail = ui::hbox(0);
    tail.set_size_request(ACTIONS, -1);
    tail.append(&heart);
    tail.append(&more);
    row.append(&tail);
    let time = gtk::Label::builder()
        .xalign(1.0)
        .width_request(46)
        .css_classes(["dim-label", "numeric"])
        .build();
    row.append(&time);
    li.set_child(Some(&row));

    install_actions(
        m,
        &row,
        &cell,
        Some(Rc::new({
            let m = m.clone();
            let pl = o.playlist.clone();
            move || {
                if let Some(id) = &pl {
                    super::pages::reload_playlist(&m, id);
                }
            }
        })),
    );

    let fill = {
        let (m, o, cell, row) = (m.clone(), o.clone(), cell.clone(), row.clone());
        let (
            num,
            num_stack,
            now_icon,
            play_btn,
            pic,
            title,
            badge,
            under,
            artist,
            album,
            added,
            plays,
            heart,
            more,
            time,
        ) = (
            num.clone(),
            num_stack.clone(),
            now_icon.clone(),
            play_btn.clone(),
            pic.clone(),
            title.clone(),
            badge.clone(),
            under.clone(),
            artist.clone(),
            album.clone(),
            added.clone(),
            plays.clone(),
            heart.clone(),
            more.clone(),
            time.clone(),
        );
        Rc::new(move |li: &gtk::ListItem| {
            let Some(t) = li
                .item()
                .and_downcast::<glib::BoxedAnyObject>()
                .map(|o| o.borrow::<Track>().clone())
            else {
                *cell.borrow_mut() = None;
                return;
            };
            let pos = li.position() as usize;
            let p = player();
            let st = p.st.borrow();
            let now = st.current().is_some_and(|c| c.id == t.id);
            let fav = st.favs.contains(&t.id);
            let playing = st.playing;
            drop(st);
            let fresh = cell
                .borrow()
                .as_ref()
                .map(|(c, _)| c.track.id != t.id)
                .unwrap_or(true);
            *cell.borrow_mut() = Some((
                RowCtx {
                    track: t.clone(),
                    playlist: o.playlist.clone(),
                    up_next: None,
                },
                pos,
            ));
            num.set_label(
                &(if o.number == Number::Track {
                    t.track
                } else {
                    pos as i64 + 1
                })
                .to_string(),
            );
            num_stack.set_visible_child_name(if now { "now" } else { "num" });
            now_icon.set_icon_name(Some(if playing {
                "nc-waveform-symbolic"
            } else {
                "audio-volume-high-symbolic"
            }));
            let pause = now && playing;
            play_btn.set_icon_name(if pause {
                "media-playback-pause-symbolic"
            } else {
                "media-playback-start-symbolic"
            });
            play_btn.set_tooltip_text(Some(if pause { "暫停" } else { "播放" }));
            if fresh && o.artwork {
                pic.set_paintable(None::<&gdk::Paintable>);
                if let Some(c) = t.cover_id() {
                    ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 68);
                }
            }
            title.set_label(&t.title);
            badge.set_label(&t.hires_badge().unwrap_or_default());
            badge.set_visible(t.hires_badge().is_some());
            let show_under = !t.artist.is_empty()
                && (o.artist_under || o.album_artist.as_ref().is_some_and(|a| *a != t.artist));
            under.set_label(&t.artist);
            under.set_visible(show_under);
            artist.set_label(&t.artist);
            album.set_label(&t.album);
            added.set_label(&api::fmt_day(&t.added_at));
            plays.set_label(&t.plays().to_string());
            time.set_label(&api::fmt_duration(Some(t.duration_ms.max(0) as u64)));
            heart.set_icon_name(if fav {
                "nc-heart-filled-symbolic"
            } else {
                "nc-heart-symbolic"
            });
            heart.set_tooltip_text(Some(if fav {
                "取消喜好項目"
            } else {
                "加入喜好項目"
            }));
            if fav {
                heart.add_css_class("pinned")
            } else {
                heart.remove_css_class("pinned")
            }
            if now {
                row.add_css_class("now")
            } else {
                row.remove_css_class("now")
            }
            more.set_menu_model(Some(&menu_for(&RowCtx {
                track: t,
                playlist: o.playlist.clone(),
                up_next: None,
            })));
        })
    };
    let f = fill.clone();
    li.connect_item_notify(move |li| f(li));
    let f = fill.clone();
    li.connect_position_notify(move |li| f(li));
    // The playing song, play/pause and hearts show on the rows without redrawing the page.
    // (Re-announcing the same items wouldn't rebind them: the item doesn't change.)
    let f = fill.clone();
    player().changed.watch(li, move |li| f(li));

    let (rows2, o2, cell2) = (rows.clone(), o.clone(), cell.clone());
    play_btn.connect_clicked(move |_| {
        let Some((c, pos)) = cell2.borrow().clone() else {
            return;
        };
        let p = player();
        if p.st.borrow().current().is_some_and(|t| t.id == c.track.id) {
            p.toggle();
        } else {
            p.play(&rows2.borrow(), Some(pos), false, o2.source.as_deref());
        }
    });
    let cell2 = cell.clone();
    heart.connect_clicked(move |_| {
        // Toggling synchronously refreshes this cell and needs a mutable borrow.
        let id = cell2.borrow().as_ref().map(|(c, _)| c.track.id.clone());
        if let Some(id) = id {
            player().toggle_fav(&id);
        }
    });

    // Right click: the same actions as ⋯, where the pointer is.
    let click = gtk::GestureClick::builder()
        .button(gdk::BUTTON_SECONDARY)
        .build();
    let cell2 = cell.clone();
    click.connect_pressed(move |g, _, x, y| {
        let Some(w) = g.widget() else { return };
        let Some((c, _)) = cell2.borrow().clone() else {
            return;
        };
        popup_menu(&w, &menu_for(&c), x, y);
        g.set_state(gtk::EventSequenceState::Claimed);
    });
    row.add_controller(click);

    // A playlist's rows drag into a new order.
    if let Some(pid) = o.playlist.clone() {
        let drag = gtk::DragSource::builder()
            .actions(gdk::DragAction::MOVE)
            .build();
        let cell2 = cell.clone();
        drag.connect_prepare(move |_, _, _| {
            cell2
                .borrow()
                .as_ref()
                .map(|(_, pos)| gdk::ContentProvider::for_value(&(*pos as u32).to_value()))
        });
        row.add_controller(drag);
        let drop = gtk::DropTarget::new(u32::static_type(), gdk::DragAction::MOVE);
        let (m2, cell2, store2, rows2) = (m.clone(), cell.clone(), store.clone(), rows.clone());
        drop.connect_drop(move |_, v, _, _| {
            let (Ok(from), Some((_, to))) = (v.get::<u32>(), cell2.borrow().clone()) else {
                return false;
            };
            let from = from as usize;
            if from == to {
                return false;
            }
            let mut v = rows2.borrow().clone();
            let t = v.remove(from);
            v.insert(to, t);
            store2.remove_all();
            for t in &v {
                store2.append(&glib::BoxedAnyObject::new(t.clone()));
            }
            let ids: Vec<i64> = v.iter().filter_map(|t| t.item_id).collect();
            *rows2.borrow_mut() = v;
            let (s, m3, pid, pid2) = (m2.s.clone(), m2.clone(), pid.clone(), pid.clone());
            ui::spawn(
                move || {
                    s.send(
                        "PUT",
                        &api::paths::playlist_reorder(&pid2),
                        &[],
                        Some(serde_json::json!({ "itemIds": ids })),
                    )
                },
                move |r| {
                    if let Err(e) = r {
                        m3.toast(&e);
                    }
                    super::pages::reload_playlist(&m3, &pid);
                },
            );
            true
        });
        row.add_controller(drop);
    }
}

/// Opens `model` as a menu at (x, y) in `w`.
pub fn popup_menu(w: &gtk::Widget, model: &gio::Menu, x: f64, y: f64) {
    let pop = gtk::PopoverMenu::from_model(Some(model));
    pop.set_parent(w);
    pop.set_has_arrow(false);
    pop.set_halign(gtk::Align::Start);
    pop.set_pointing_to(Some(&gdk::Rectangle::new(x as i32, y as i32, 1, 1)));
    pop.connect_closed(|p| {
        let p = p.clone();
        // After the chosen action has run.
        glib::idle_add_local_once(move || p.unparent());
    });
    pop.popup();
}

/// 喜好, 插播下一首, 加入播放清單, 下載, then where to go, then removal where it applies.
pub fn menu_for(c: &RowCtx) -> gio::Menu {
    let fav = player().is_fav(&c.track.id);
    let menu = gio::Menu::new();
    let first = gio::Menu::new();
    first.append(
        Some(if fav {
            "取消喜好項目"
        } else {
            "加入喜好項目"
        }),
        Some("row.fav"),
    );
    first.append(Some("插播下一首"), Some("row.next"));
    first.append(Some("加入播放清單…"), Some("row.add"));
    first.append(Some("下載…"), Some("row.download"));
    menu.append_section(None, &first);
    let go = gio::Menu::new();
    if !c.track.album_id.is_empty() {
        go.append(Some("前往專輯"), Some("row.album"));
    }
    if !c.track.artist_id.is_empty() {
        go.append(Some("前往演出者"), Some("row.artist"));
    }
    menu.append_section(None, &go);
    let rm = gio::Menu::new();
    if c.up_next.is_some() {
        rm.append(Some("從待播清單移除"), Some("row.unqueue"));
    }
    if c.playlist.is_some() && c.track.item_id.is_some() {
        rm.append(Some("從播放清單移除"), Some("row.unlist"));
    }
    if rm.n_items() > 0 {
        menu.append_section(None, &rm);
    }
    menu
}

/// The "row" actions the menus name, acting on whatever song `cell` holds.
pub fn install_actions(
    m: &M,
    on: &impl IsA<gtk::Widget>,
    cell: &Rc<RefCell<Option<(RowCtx, usize)>>>,
    changed: Option<Rc<dyn Fn()>>,
) {
    let group = gio::SimpleActionGroup::new();
    let add = |name: &str, run: RowAction| {
        let a = gio::SimpleAction::new(name, None);
        let (m, cell) = (m.clone(), cell.clone());
        a.connect_activate(move |_, _| {
            let c = cell.borrow().as_ref().map(|(c, _)| c.clone());
            if let Some(c) = c {
                run(&m, &c);
            }
        });
        group.add_action(&a);
    };
    add("fav", Box::new(|_, c| player().toggle_fav(&c.track.id)));
    add("next", Box::new(|_, c| player().play_next(&c.track)));
    add(
        "add",
        Box::new(|m, c| super::pick_playlist(m, vec![c.track.id.clone()])),
    );
    add(
        "download",
        Box::new(|m, c| super::download_track(m, &c.track)),
    );
    add(
        "album",
        Box::new(|m, c| m.navigate(Route::Album(c.track.album_id.clone()))),
    );
    add(
        "artist",
        Box::new(|m, c| m.navigate(Route::Artist(c.track.artist_id.clone()))),
    );
    add(
        "unqueue",
        Box::new(|_, c| {
            if let Some(i) = c.up_next {
                player().remove_up_next(i..i + 1);
            }
        }),
    );
    add(
        "unlist",
        Box::new(move |m, c| {
            let (Some(pid), Some(item)) = (c.playlist.clone(), c.track.item_id) else {
                return;
            };
            let (s, m2, changed) = (m.s.clone(), m.clone(), changed.clone());
            ui::spawn(
                move || {
                    s.send(
                        "DELETE",
                        &api::paths::playlist_remove_item(&pid, &item.to_string()),
                        &[],
                        None,
                    )
                },
                move |r| match r {
                    Ok(()) => {
                        if let Some(f) = &changed {
                            f();
                        }
                    }
                    Err(e) => m2.toast(&e),
                },
            );
        }),
    );
    on.insert_action_group("row", Some(&group));
}
