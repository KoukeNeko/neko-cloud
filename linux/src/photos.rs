//! 相片: the library timeline as a thumbnail grid, newest first; a photo opens in the default viewer.
//! The design has no Photos frames yet, so this stays a plain browser.

use crate::api::{self, Asset, Session, Timeline};
use crate::ui;
use adw::prelude::*;
use gtk::{gio, glib};
use std::cell::RefCell;
use std::rc::Rc;

const THUMB: i32 = 160;

#[derive(Default)]
struct Paging {
    next: String,
    loading: bool,
    done: bool,
}

pub fn build(s: &Session) -> gtk::Widget {
    let store = gio::ListStore::new::<glib::BoxedAnyObject>();
    let factory = gtk::SignalListItemFactory::new();
    let s2 = s.clone();
    factory.connect_setup(|_, li| {
        let li = li.downcast_ref::<gtk::ListItem>().unwrap();
        let (holder, _) = ui::art(THUMB, "thumb", "image-x-generic-symbolic");
        li.set_child(Some(&holder));
    });
    factory.connect_bind(move |_, li| {
        let li = li.downcast_ref::<gtk::ListItem>().unwrap();
        let Some(obj) = li.item().and_downcast::<glib::BoxedAnyObject>() else {
            return;
        };
        let a = obj.borrow::<Asset>().clone();
        let holder = li.child().and_downcast::<gtk::Overlay>().unwrap();
        let pic = holder.last_child().and_downcast::<gtk::Picture>().unwrap();
        pic.set_paintable(None::<&gtk::gdk::Paintable>);
        holder.set_tooltip_text(Some(a.name()));
        ui::load_into(&pic, &s2, &api::paths::photo_thumb(&a.id), THUMB * 2);
    });
    let grid = gtk::GridView::builder()
        .model(&gtk::NoSelection::new(Some(store.clone())))
        .factory(&factory)
        .max_columns(12)
        .min_columns(2)
        .single_click_activate(false)
        .css_classes(["photo-grid"])
        .build();
    let scroll = gtk::ScrolledWindow::builder()
        .child(&grid)
        .vexpand(true)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .build();

    let empty = adw::StatusPage::builder()
        .icon_name("image-x-generic-symbolic")
        .title("沒有相片")
        .build();
    let stack = gtk::Stack::new();
    stack.add_named(&adw::Spinner::new(), Some("loading"));
    stack.add_named(&scroll, Some("grid"));
    stack.add_named(&empty, Some("empty"));

    let view = adw::ToolbarView::new();
    view.add_top_bar(
        &adw::HeaderBar::builder()
            .title_widget(&adw::WindowTitle::new("相片", ""))
            .build(),
    );
    view.set_content(Some(&stack));

    let paging: Rc<RefCell<Paging>> = Rc::default();
    let load_more: Rc<dyn Fn()> = {
        let (s, store, stack, paging) = (s.clone(), store.clone(), stack.clone(), paging.clone());
        Rc::new(move || {
            {
                let mut p = paging.borrow_mut();
                if p.loading || p.done {
                    return;
                }
                p.loading = true;
            }
            let cursor = paging.borrow().next.clone();
            let s = s.clone();
            let (store, stack, paging) = (store.clone(), stack.clone(), paging.clone());
            let limit = api::rules::DEFAULT_TIMELINE_LIMIT.to_string();
            ui::spawn(
                move || {
                    let mut q = vec![("limit", limit.as_str())];
                    if !cursor.is_empty() {
                        q.push(("cursor", cursor.as_str()));
                    }
                    s.get::<Timeline>(api::paths::PHOTOS_TIMELINE, &q)
                },
                move |r| {
                    let mut p = paging.borrow_mut();
                    p.loading = false;
                    match r {
                        Ok(t) => {
                            for a in t.assets {
                                store.append(&glib::BoxedAnyObject::new(a));
                            }
                            p.done = t.next.is_empty();
                            p.next = t.next;
                        }
                        Err(e) => {
                            p.done = true;
                            ui::toast(&stack, &e);
                        }
                    }
                    stack.set_visible_child_name(if store.n_items() == 0 {
                        "empty"
                    } else {
                        "grid"
                    });
                },
            );
        })
    };
    load_more();
    let more = load_more.clone();
    scroll.connect_edge_reached(move |_, pos| {
        if pos == gtk::PositionType::Bottom {
            more();
        }
    });

    let (s2, store2) = (s.clone(), store.clone());
    grid.connect_activate(move |g, pos| {
        let Some(a) = store2
            .item(pos)
            .and_downcast::<glib::BoxedAnyObject>()
            .map(|o| o.borrow::<Asset>().clone())
        else {
            return;
        };
        open_original(g, &s2, &a);
    });

    view.upcast()
}

/// Downloads the original to the cache and opens it in the default viewer.
fn open_original(w: &gtk::GridView, s: &Session, a: &Asset) {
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
