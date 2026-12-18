//! 相片, laid out as iCloud Photos: a sidebar of views (圖庫, 我的最愛, 影片, 最近刪除), an edge-to-edge grid
//! of square thumbnails with a zoom control, and an in-app viewer that steps through the grid.

use crate::api::{self, Asset, Session, Timeline};
use crate::ui;
use adw::prelude::*;
use gtk::{gdk, gio, glib};
use std::cell::{Cell, RefCell};
use std::collections::HashSet;
use std::rc::Rc;

/// Grid thumbnail widths, smallest first; the zoom buttons step through them.
const ZOOMS: [i32; 5] = [72, 110, 160, 220, 300];
/// The viewer decodes the original to at most this many pixels on its longer side.
const VIEWER_MAX: i32 = 2560;

#[derive(Clone, Copy, PartialEq)]
enum Scope {
    Library,
    Favorites,
    Videos,
    Deleted,
}

impl Scope {
    const ALL: [Scope; 4] = [
        Scope::Library,
        Scope::Favorites,
        Scope::Videos,
        Scope::Deleted,
    ];

    fn title(self) -> &'static str {
        match self {
            Scope::Library => "圖庫",
            Scope::Favorites => "我的最愛",
            Scope::Videos => "影片",
            Scope::Deleted => "最近刪除",
        }
    }

    fn icon(self) -> &'static str {
        match self {
            Scope::Library => "image-x-generic-symbolic",
            Scope::Favorites => "nc-heart-symbolic",
            Scope::Videos => "video-x-generic-symbolic",
            Scope::Deleted => "user-trash-symbolic",
        }
    }

    fn empty(self) -> &'static str {
        match self {
            Scope::Library => "沒有相片",
            Scope::Favorites => "沒有我的最愛",
            Scope::Videos => "沒有影片",
            Scope::Deleted => "沒有最近刪除的項目",
        }
    }
}

#[derive(Default)]
struct Paging {
    next: String,
    loading: bool,
    done: bool,
    /// Bumped when the view changes, so a page still on its way for the old view is dropped.
    generation: u32,
}

struct Lib {
    s: Session,
    /// Every loaded item, in order; the viewer steps through this.
    store: gio::ListStore,
    /// The same items by day: (heading, first index in `store`, count).
    days: gio::ListStore,
    stack: gtk::Stack,
    title: adw::WindowTitle,
    nav: adw::NavigationView,
    scope: Cell<Scope>,
    paging: RefCell<Paging>,
    favs: RefCell<HashSet<String>>,
    zoom: Cell<usize>,
}

type L = Rc<Lib>;

/// Sends a method, path and query for the viewer's item, then drops the item from the view.
type Remover = dyn Fn(&gtk::Button, &'static str, String, Vec<(&'static str, &'static str)>);

// shortcut: the grid's callbacks hold the Lib that holds the grid, so signing out leaks one photo view, as Music does.
pub fn build(s: &Session) -> gtk::Widget {
    let store = gio::ListStore::new::<glib::BoxedAnyObject>();
    let days = gio::ListStore::new::<glib::BoxedAnyObject>();
    // GridView has no section headers (GTK 4.24), so each list row is a day: its heading over its tiles.
    let list = gtk::ListView::builder()
        .model(&gtk::NoSelection::new(Some(days.clone())))
        .css_classes(["photo-days"])
        .build();
    let scroll = gtk::ScrolledWindow::builder()
        .child(&list)
        .vexpand(true)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .build();
    let empty = adw::StatusPage::builder()
        .icon_name("image-x-generic-symbolic")
        .build();
    let stack = gtk::Stack::new();
    stack.add_named(&adw::Spinner::new(), Some("loading"));
    // The heading of the day at the top stays pinned there as its tiles scroll under it.
    let sticky = ui::label("", &["photo-day-title"]);
    let sticky_bar = gtk::Box::builder()
        .valign(gtk::Align::Start)
        .can_target(false)
        .visible(false)
        .css_classes(["photo-day-sticky"])
        .build();
    sticky_bar.append(&sticky);
    let pinned = gtk::Overlay::builder().child(&scroll).build();
    pinned.add_overlay(&sticky_bar);
    stack.add_named(&pinned, Some("grid"));
    stack.add_named(&empty, Some("empty"));

    let title = adw::WindowTitle::new("", "");
    let header = adw::HeaderBar::builder().title_widget(&title).build();
    let zoom_out = ui::icon_button("zoom-out-symbolic", "縮小");
    let zoom_in = ui::icon_button("zoom-in-symbolic", "放大");
    let zoom = ui::hbox(0);
    zoom.add_css_class("linked");
    zoom.append(&zoom_out);
    zoom.append(&zoom_in);
    header.pack_end(&zoom);
    let view = adw::ToolbarView::new();
    view.add_top_bar(&header);
    view.set_content(Some(&stack));

    let nav = adw::NavigationView::new();
    nav.add(
        &adw::NavigationPage::builder()
            .title("相片")
            .child(&view)
            .build(),
    );

    let l: L = Rc::new(Lib {
        s: s.clone(),
        store,
        days,
        stack,
        title,
        nav: nav.clone(),
        scope: Cell::new(Scope::Library),
        paging: RefCell::default(),
        favs: RefCell::default(),
        zoom: Cell::new(2),
    });
    list.set_factory(Some(&factory(&l)));
    let l2 = l.clone();
    l.store
        .connect_items_changed(move |_, pos, _, _| regroup(&l2, pos));
    // How far the bar is pushed up by the next day's heading, in pixels (0 or negative).
    let push = Rc::new(Cell::new(0));
    let p = push.clone();
    pinned.connect_get_child_position(move |_, w| {
        let (_, nat) = w.preferred_size();
        Some(gdk::Rectangle::new(
            0,
            p.get(),
            w.parent()?.width(),
            nat.height(),
        ))
    });
    let pin: Rc<dyn Fn()> = {
        let list = list.clone();
        Rc::new(move || {
            let (title, bottom) = top_day(&list).unwrap_or_default();
            sticky_bar.set_visible(!title.is_empty());
            sticky.set_label(&title);
            // The next day's heading starts where this day ends; once it reaches the bar, it pushes the bar up.
            let (_, nat) = sticky_bar.preferred_size();
            let y = (bottom - nat.height()).min(0);
            if y != push.get() {
                push.set(y);
                sticky_bar.queue_allocate();
            }
        })
    };
    let p = pin.clone();
    scroll.vadjustment().connect_value_changed(move |_| p());
    // After a page or a view change, once the rows are laid out.
    l.days.connect_items_changed(move |_, _, _, _| {
        let p = pin.clone();
        glib::idle_add_local_once(move || p());
    });

    let sidebar = gtk::ListBox::builder()
        .css_classes(["navigation-sidebar", "photos-sidebar"])
        .build();
    for sc in Scope::ALL {
        let b = ui::hbox(12);
        b.append(&gtk::Image::from_icon_name(sc.icon()));
        b.append(&ui::label(sc.title(), &[]));
        sidebar.append(&gtk::ListBoxRow::builder().child(&b).build());
    }
    empty.set_title(Scope::Library.empty());
    let l2 = l.clone();
    sidebar.connect_row_activated(move |_, row| {
        let sc = Scope::ALL[row.index() as usize];
        if sc != l2.scope.get() {
            l2.scope.set(sc);
            empty.set_title(sc.empty());
            reload(&l2);
        }
    });
    sidebar.select_row(sidebar.row_at_index(0).as_ref());
    let side_view = adw::ToolbarView::new();
    side_view.add_top_bar(
        &adw::HeaderBar::builder()
            .title_widget(&adw::WindowTitle::new("相片", ""))
            .show_end_title_buttons(false)
            .build(),
    );
    side_view.set_content(Some(
        &gtk::ScrolledWindow::builder()
            .hscrollbar_policy(gtk::PolicyType::Never)
            .child(&sidebar)
            .build(),
    ));
    let split = adw::NavigationSplitView::builder()
        .min_sidebar_width(200.0)
        .max_sidebar_width(240.0)
        .build();
    split.set_sidebar(Some(
        &adw::NavigationPage::builder()
            .title("相片")
            .child(&side_view)
            .build(),
    ));
    split.set_content(Some(
        &adw::NavigationPage::builder()
            .title("相片")
            .child(&nav)
            .build(),
    ));

    let set_zoom = {
        let (l, zoom_in, zoom_out) = (l.clone(), zoom_in.clone(), zoom_out.clone());
        move |step: isize| {
            let z = (l.zoom.get() as isize + step).clamp(0, ZOOMS.len() as isize - 1) as usize;
            l.zoom.set(z);
            zoom_out.set_sensitive(z > 0);
            zoom_in.set_sensitive(z < ZOOMS.len() - 1);
            // Binding again is what applies the new width to tiles already on screen.
            let n = l.days.n_items();
            l.days.items_changed(0, n, n);
        }
    };
    let (zi, zo) = (set_zoom.clone(), set_zoom);
    zoom_in.connect_clicked(move |_| zi(1));
    zoom_out.connect_clicked(move |_| zo(-1));

    let l2 = l.clone();
    scroll.connect_edge_reached(move |_, pos| {
        if pos == gtk::PositionType::Bottom {
            load_more(&l2);
        }
    });

    let l2 = l.clone();
    let s2 = s.clone();
    ui::spawn(
        move || s2.get::<Vec<String>>(api::paths::PHOTOS_FAVORITES, &[]),
        move |r| match r {
            Ok(ids) => {
                *l2.favs.borrow_mut() = ids.into_iter().collect();
                // Hearts on tiles that came in first.
                let n = l2.days.n_items();
                l2.days.items_changed(0, n, n);
            }
            Err(e) => ui::toast(&l2.stack, &e),
        },
    );
    reload(&l);
    split.upcast()
}

/// A day's row: its heading over its tiles, which wrap to the width.
fn factory(l: &L) -> gtk::SignalListItemFactory {
    let f = gtk::SignalListItemFactory::new();
    let l2 = l.clone();
    f.connect_setup(move |_, li| {
        let li = li.downcast_ref::<gtk::ListItem>().unwrap();
        li.set_activatable(false);
        li.set_focusable(false);
        let row = ui::vbox(0);
        row.add_css_class("photo-day");
        row.append(&ui::label("", &["photo-day-title"]));
        let flow = gtk::FlowBox::builder()
            .homogeneous(true)
            .selection_mode(gtk::SelectionMode::None)
            .activate_on_single_click(true)
            .min_children_per_line(2)
            .max_children_per_line(60)
            .column_spacing(2)
            .row_spacing(2)
            .css_classes(["photo-grid"])
            .build();
        let (l, item) = (l2.clone(), li.downgrade());
        flow.connect_child_activated(move |_, child| {
            if let Some((_, start, _)) = item.upgrade().and_then(|li| day_at(li.item())) {
                open_viewer(&l, start + child.index() as u32);
            }
        });
        row.append(&flow);
        li.set_child(Some(&row));
    });
    let l = l.clone();
    f.connect_bind(move |_, li| {
        let li = li.downcast_ref::<gtk::ListItem>().unwrap();
        let Some((title, start, len)) = day_at(li.item()) else {
            return;
        };
        let row = li.child().unwrap();
        let heading = row.first_child().and_downcast::<gtk::Label>().unwrap();
        heading.set_label(&title);
        heading.set_visible(!title.is_empty());
        let flow = heading
            .next_sibling()
            .and_downcast::<gtk::FlowBox>()
            .unwrap();
        flow.remove_all();
        for i in start..start + len {
            if let Some(a) = asset_at(l.store.item(i)) {
                flow.append(&tile(&l, &a));
            }
        }
    });
    f
}

/// The heading of the day row under the top edge of the list,
/// and where that row ends, in the list's coordinates.
fn top_day(list: &gtk::ListView) -> Option<(String, i32)> {
    let mut w = list.pick(8.0, 1.0, gtk::PickFlags::DEFAULT);
    while let Some(x) = w {
        if x.has_css_class("photo-day") {
            let title = x.first_child().and_downcast::<gtk::Label>()?.label();
            let b = x.compute_bounds(list)?;
            return Some((title.into(), (b.y() + b.height()).round() as i32));
        }
        w = x.parent();
    }
    None
}

/// A square thumbnail with a video's length and a favourite's heart over it.
fn tile(l: &Lib, a: &Asset) -> ui::Square {
    let (holder, pic) = ui::art(0, "photo-tile", "image-x-generic-symbolic");
    holder.set_size_request(ZOOMS[l.zoom.get()], -1);
    holder.set_tooltip_text(Some(a.name()));
    if a.kind == "video" {
        holder.add_overlay(
            &gtk::Label::builder()
                .label(api::fmt_duration(a.duration_ms))
                .halign(gtk::Align::End)
                .valign(gtk::Align::End)
                .css_classes(["tile-badge"])
                .build(),
        );
    }
    if l.favs.borrow().contains(&a.id) {
        holder.add_overlay(
            &gtk::Image::builder()
                .icon_name("nc-heart-filled-symbolic")
                .halign(gtk::Align::Start)
                .valign(gtk::Align::End)
                .css_classes(["tile-badge"])
                .build(),
        );
    }
    // Thumbnails are small; the largest zoom on a 2× screen still fits in 600 px.
    ui::load_into(&pic, &l.s, &api::paths::photo_thumb(&a.id), 600);
    ui::square(&holder)
}

type Day = (String, u32, u32);

fn day_at(item: Option<glib::Object>) -> Option<Day> {
    item.and_downcast::<glib::BoxedAnyObject>()
        .map(|o| o.borrow::<Day>().clone())
}

/// The items in `store` split into runs taken on the same day; 最近刪除 is one run, in deletion order.
fn group(l: &Lib) -> Vec<Day> {
    let mut days: Vec<Day> = vec![];
    for i in 0..l.store.n_items() {
        let Some(a) = asset_at(l.store.item(i)) else {
            continue;
        };
        let title = if l.scope.get() == Scope::Deleted {
            String::new()
        } else {
            a.taken_at
                .as_deref()
                .map(api::fmt_day)
                .filter(|d| !d.is_empty())
                .unwrap_or_else(|| "沒有日期".into())
        };
        match days.last_mut() {
            Some(d) if d.0 == title => d.2 += 1,
            _ => days.push((title, i, 1)),
        }
    }
    days
}

/// Brings `days` up to date after `store` changed at `pos`, rebuilding only the days that differ
/// and the one holding `pos`, so a new page or a heart doesn't redraw the whole library.
fn regroup(l: &Lib, pos: u32) {
    let new = group(l);
    let old: Vec<Day> = (0..l.days.n_items())
        .filter_map(|i| day_at(l.days.item(i)))
        .collect();
    let (start, removed, end) = day_splice(&old, &new, pos);
    let added: Vec<glib::BoxedAnyObject> = new[start..end]
        .iter()
        .cloned()
        .map(glib::BoxedAnyObject::new)
        .collect();
    l.days.splice(start as u32, removed as u32, &added);
}

/// Where `old` becomes `new`: from `start`, remove `removed` days and put in `new[start..end]`.
/// The day holding item `pos` is always replaced, so its tiles are drawn again.
fn day_splice(old: &[Day], new: &[Day], pos: u32) -> (usize, usize, usize) {
    let first_diff = old.iter().zip(new).take_while(|(a, b)| a == b).count();
    let holding = new
        .iter()
        .position(|d| pos >= d.1 && pos < d.1 + d.2)
        .unwrap_or(new.len());
    let start = first_diff.min(holding);
    let tail = old[start..]
        .iter()
        .rev()
        .zip(new[start..].iter().rev())
        .take_while(|(a, b)| a == b)
        .count()
        .min(if holding < new.len() {
            new.len() - holding - 1
        } else {
            new.len() - start
        });
    (start, old.len() - start - tail, new.len() - tail)
}

fn asset_at(item: Option<glib::Object>) -> Option<Asset> {
    item.and_downcast::<glib::BoxedAnyObject>()
        .map(|o| o.borrow::<Asset>().clone())
}

/// Empties the grid and loads the current view from its start.
fn reload(l: &L) {
    {
        let mut p = l.paging.borrow_mut();
        let generation = p.generation + 1;
        *p = Paging {
            generation,
            ..Default::default()
        };
    }
    l.store.remove_all();
    l.title.set_title(l.scope.get().title());
    l.title.set_subtitle("");
    l.stack.set_visible_child_name("loading");
    load_more(l);
}

fn load_more(l: &L) {
    let (cursor, generation) = {
        let mut p = l.paging.borrow_mut();
        if p.loading || p.done {
            return;
        }
        p.loading = true;
        (p.next.clone(), p.generation)
    };
    let (s, scope) = (l.s.clone(), l.scope.get());
    let limit = api::rules::DEFAULT_TIMELINE_LIMIT.to_string();
    let l = l.clone();
    ui::spawn(
        move || {
            if scope == Scope::Deleted {
                return s.get::<Timeline>(api::paths::PHOTOS_DELETED, &[]);
            }
            let mut q = vec![("limit", limit.as_str())];
            if !cursor.is_empty() {
                q.push(("cursor", cursor.as_str()));
            }
            match scope {
                Scope::Favorites => q.push(("fav", "1")),
                Scope::Videos => q.push(("kind", "video")),
                _ => {}
            }
            s.get::<Timeline>(api::paths::PHOTOS_TIMELINE, &q)
        },
        move |r| {
            let mut p = l.paging.borrow_mut();
            if p.generation != generation {
                return;
            }
            p.loading = false;
            match r {
                Ok(t) => {
                    // One splice, so the days regroup once per page.
                    let page: Vec<_> = t
                        .assets
                        .into_iter()
                        .map(glib::BoxedAnyObject::new)
                        .collect();
                    l.store.splice(l.store.n_items(), 0, &page);
                    p.done = t.next.is_empty();
                    p.next = t.next;
                }
                Err(e) => {
                    p.done = true;
                    ui::toast(&l.stack, &e);
                }
            }
            drop(p);
            show_count(l.as_ref());
        },
    );
}

fn show_count(l: &Lib) {
    let n = l.store.n_items();
    // Counted only once every page is in, so it never shows a partial total.
    let done = l.paging.borrow().done;
    l.title.set_subtitle(&if n == 0 || !done {
        String::new()
    } else {
        format!("{n} 個項目")
    });
    l.stack
        .set_visible_child_name(if n == 0 { "empty" } else { "grid" });
}

// ---- viewer ----

/// Opens the item at `pos` full size, with the previous and next ones a key or a click away.
fn open_viewer(l: &L, pos: u32) {
    let pic = gtk::Picture::builder()
        .content_fit(gtk::ContentFit::Contain)
        .can_shrink(true)
        .hexpand(true)
        .vexpand(true)
        .build();
    let play = gtk::Button::builder()
        .icon_name("media-playback-start-symbolic")
        .tooltip_text("播放")
        .halign(gtk::Align::Center)
        .valign(gtk::Align::Center)
        .css_classes(["osd", "circular", "viewer-play"])
        .build();
    let prev = ui::icon_button("go-previous-symbolic", "上一個");
    let next = ui::icon_button("go-next-symbolic", "下一個");
    for (b, side) in [(&prev, gtk::Align::Start), (&next, gtk::Align::End)] {
        b.add_css_class("osd");
        b.add_css_class("circular");
        b.add_css_class("viewer-step");
        b.set_halign(side);
        b.set_valign(gtk::Align::Center);
    }
    let stage = gtk::Overlay::builder()
        .child(&pic)
        .css_classes(["photo-viewer"])
        .build();
    for w in [&play, &prev, &next] {
        stage.add_overlay(w);
    }

    let title = adw::WindowTitle::new("", "");
    let header = adw::HeaderBar::builder().title_widget(&title).build();
    let deleted = l.scope.get() == Scope::Deleted;
    let fav = gtk::ToggleButton::builder()
        .icon_name("nc-heart-symbolic")
        .tooltip_text("我的最愛")
        .visible(!deleted)
        .build();
    let download = ui::icon_button("folder-download-symbolic", "下載");
    let remove = ui::icon_button(
        "user-trash-symbolic",
        if deleted { "永久刪除" } else { "刪除" },
    );
    let restore = gtk::Button::builder()
        .label("還原")
        .visible(deleted)
        .build();
    header.pack_end(&remove);
    header.pack_end(&download);
    header.pack_end(&fav);
    header.pack_end(&restore);

    let view = adw::ToolbarView::builder()
        .top_bar_style(adw::ToolbarStyle::Raised)
        .content(&stage)
        .build();
    view.add_top_bar(&header);
    let page = adw::NavigationPage::builder()
        .title("相片")
        .child(&view)
        .build();

    let at = Rc::new(Cell::new(pos));
    // Set while showing, so the heart's toggled signal from showing an item doesn't send a change.
    let quiet = Rc::new(Cell::new(false));
    let show: Rc<dyn Fn()> = {
        let (l, at, quiet) = (l.clone(), at.clone(), quiet.clone());
        let (pic, play, prev, next, fav, title) = (
            pic.clone(),
            play.clone(),
            prev.clone(),
            next.clone(),
            fav.clone(),
            title.clone(),
        );
        Rc::new(move || {
            let n = l.store.n_items();
            if n == 0 {
                l.nav.pop();
                return;
            }
            let i = at.get().min(n - 1);
            at.set(i);
            let Some(a) = asset_at(l.store.item(i)) else {
                return;
            };
            title.set_title(&a.taken_at.as_deref().map(api::fmt_time).unwrap_or_default());
            title.set_subtitle(a.place.as_deref().unwrap_or(a.name()));
            prev.set_visible(i > 0);
            next.set_visible(i + 1 < n);
            play.set_visible(a.kind == "video");
            quiet.set(true);
            fav.set_active(l.favs.borrow().contains(&a.id));
            quiet.set(false);
            pic.set_paintable(None::<&gdk::Paintable>);
            // The thumbnail first, then the original over it once decoded; a video keeps its thumbnail.
            ui::load_into(&pic, &l.s, &api::paths::photo_thumb(&a.id), 600);
            if a.kind != "video" {
                let (s, id, weak, at, want) =
                    (l.s.clone(), a.id.clone(), pic.downgrade(), at.clone(), i);
                ui::spawn(
                    move || {
                        s.bytes(&api::paths::photo_original(&id), &[])
                            .ok()
                            .and_then(|b| ui::decode(b, VIEWER_MAX))
                    },
                    move |t| {
                        // Formats the system can't decode (RAW, HEIC without a loader) keep the thumbnail.
                        if let (Some(p), Some(t), true) = (weak.upgrade(), t, at.get() == want) {
                            p.set_paintable(Some(&t));
                        }
                    },
                );
            }
        })
    };
    let step: Rc<dyn Fn(i64)> = {
        let (l, at, show) = (l.clone(), at.clone(), show.clone());
        Rc::new(move |d: i64| {
            let i = at.get() as i64 + d;
            if i < 0 || i >= l.store.n_items() as i64 {
                return;
            }
            at.set(i as u32);
            show();
            // Keep loading the timeline as the viewer nears its end.
            if i + 5 >= l.store.n_items() as i64 {
                load_more(&l);
            }
        })
    };
    let st = step.clone();
    prev.connect_clicked(move |_| st(-1));
    let st = step.clone();
    next.connect_clicked(move |_| st(1));
    let keys = gtk::EventControllerKey::new();
    let st = step.clone();
    keys.connect_key_pressed(move |_, key, _, _| match key {
        gdk::Key::Left => {
            st(-1);
            glib::Propagation::Stop
        }
        gdk::Key::Right => {
            st(1);
            glib::Propagation::Stop
        }
        _ => glib::Propagation::Proceed,
    });
    page.add_controller(keys);

    let current = {
        let (l, at) = (l.clone(), at.clone());
        move || asset_at(l.store.item(at.get()))
    };

    let (cur, l2) = (current.clone(), l.clone());
    play.connect_clicked(move |b| {
        if let Some(a) = cur() {
            open_original(b, &l2.s, &a);
        }
    });

    let (cur, l2, at2) = (current.clone(), l.clone(), at.clone());
    fav.connect_toggled(move |b| {
        let Some(a) = cur().filter(|_| !quiet.get()) else {
            return;
        };
        let on = b.is_active();
        let (s, id, l3, b2, pos) = (l2.s.clone(), a.id.clone(), l2.clone(), b.clone(), at2.get());
        ui::spawn(
            move || {
                let path = if on {
                    api::paths::photo_favorite_put(&id)
                } else {
                    api::paths::photo_favorite_delete(&id)
                };
                s.send(if on { "PUT" } else { "DELETE" }, &path, &[], None)
                    .map(|_| id)
            },
            move |r| match r {
                Ok(id) => {
                    if on {
                        l3.favs.borrow_mut().insert(id);
                    } else {
                        l3.favs.borrow_mut().remove(&id);
                    }
                    if pos < l3.store.n_items() {
                        l3.store.items_changed(pos, 1, 1);
                    }
                }
                Err(e) => {
                    ui::toast(&b2, &e);
                    b2.set_active(!on);
                }
            },
        );
    });

    let cur = current.clone();
    let s2 = l.s.clone();
    download.connect_clicked(move |b| {
        let Some(a) = cur() else { return };
        let dest = api::unique_download_path(a.name());
        ui::toast(b, &format!("正在下載「{}」…", a.name()));
        let (s, id, b2) = (s2.clone(), a.id.clone(), b.clone());
        ui::spawn(
            move || {
                s.download_to(&api::paths::photo_original(&id), &[], &dest)
                    .map(|_| dest)
            },
            move |r| match r {
                Ok(d) => ui::toast(
                    &b2,
                    &format!(
                        "已下載「{}」",
                        d.file_name().unwrap_or_default().to_string_lossy()
                    ),
                ),
                Err(e) => ui::toast(&b2, &e),
            },
        );
    });

    // Removing, restoring or permanently deleting takes the item out of this view and shows the next one.
    let drop_current: Rc<Remover> = {
        let (l, at, show) = (l.clone(), at.clone(), show.clone());
        Rc::new(move |b, method, path, query| {
            let (s, l2, at2, show2, b2) =
                (l.s.clone(), l.clone(), at.clone(), show.clone(), b.clone());
            let pos = at.get();
            ui::spawn(
                move || s.send(method, &path, &query, None),
                move |r| match r {
                    Ok(()) => {
                        if pos < l2.store.n_items() {
                            l2.store.remove(pos);
                        }
                        at2.set(pos);
                        show_count(l2.as_ref());
                        show2();
                    }
                    Err(e) => ui::toast(&b2, &e),
                },
            );
        })
    };
    let (cur, dc) = (current.clone(), drop_current.clone());
    remove.connect_clicked(move |b| {
        let Some(a) = cur() else { return };
        if !deleted {
            return dc(b, "DELETE", api::paths::photo_delete(&a.id), vec![]);
        }
        let (dc, b2) = (dc.clone(), b.clone());
        ui::confirm(
            b,
            &format!("永久刪除「{}」？", a.name()),
            "這個動作無法復原。",
            "刪除",
            move || {
                dc(
                    &b2,
                    "DELETE",
                    api::paths::photo_delete(&a.id),
                    vec![("permanent", "1")],
                )
            },
        );
    });
    let (cur, dc) = (current, drop_current);
    restore.connect_clicked(move |b| {
        if let Some(a) = cur() {
            dc(b, "POST", api::paths::photo_restore(&a.id), vec![]);
        }
    });

    show();
    l.nav.push(&page);
    page.grab_focus();
}

/// Downloads the original to the cache and opens it in the default app; videos play there.
fn open_original(w: &gtk::Button, s: &Session, a: &Asset) {
    let dest = glib::user_cache_dir()
        .join("neko-cloud")
        .join("open")
        .join(a.name());
    let _ = std::fs::create_dir_all(dest.parent().unwrap());
    let (s, id, d2) = (s.clone(), a.id.clone(), dest.clone());
    let win = w.root().and_downcast::<gtk::Window>();
    let w2 = w.clone();
    ui::spawn(
        move || s.download_to(&api::paths::photo_original(&id), &[], &d2),
        move |r| match r {
            Ok(()) => gtk::FileLauncher::new(Some(&gio::File::for_path(&dest))).launch(
                win.as_ref(),
                gio::Cancellable::NONE,
                |_| {},
            ),
            Err(e) => ui::toast(&w2, &e),
        },
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    fn d(t: &str, s: u32, n: u32) -> Day {
        (t.into(), s, n)
    }

    #[test]
    fn day_splice_touches_only_what_changed() {
        let old = [d("a", 0, 2), d("b", 2, 3), d("c", 5, 1)];
        // A heart on item 3 redraws only day b.
        assert_eq!(day_splice(&old, &old, 3), (1, 1, 2));
        // A page continuing day c and adding day e replaces c and appends e.
        let new = [d("a", 0, 2), d("b", 2, 3), d("c", 5, 4), d("e", 9, 1)];
        assert_eq!(day_splice(&old, &new, 6), (2, 1, 4));
        // Removing item 0 shifts every later day.
        let new = [d("a", 0, 1), d("b", 1, 3), d("c", 4, 1)];
        assert_eq!(day_splice(&old, &new, 0), (0, 3, 3));
        // Emptied by a reload.
        assert_eq!(day_splice(&old, &[], 0), (0, 3, 0));
    }
}
