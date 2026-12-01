//! 檔案: the Mac's sidebar sections (檔案, 位置, 這台電腦) beside a folder list (design frames 01, 02 and 04).

use crate::api::{self, Entry, Library, Listing, R, Session, TrashItem};
use crate::ui;
use adw::prelude::*;
use gtk::{gdk, gio, glib};
use serde::Deserialize;
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;

/// What the content column shows.
#[derive(Clone, PartialEq)]
enum Place {
    Home,
    Recent,
    Shared,
    Trash,
    Folder { lib: Library, path: String },
    Search { lib: Option<Library>, q: String },
    Backup,
}

/// One row of the list, whatever it came from.
#[derive(Clone, Default)]
struct Item {
    name: String,
    dir: bool,
    size: u64,
    items: Option<u32>,
    when: String,
    lib: String,
    path: String,
    asset: String,
    /// A library on 首頁 or 共用: opens it.
    library: Option<Library>,
    /// In 最近刪除: where it was.
    from: Option<String>,
}

impl From<Entry> for Item {
    fn from(e: Entry) -> Self {
        Item {
            name: e.name,
            dir: e.dir,
            size: e.size,
            items: e.items,
            when: e.mtime,
            lib: e.lib,
            path: e.path,
            asset: e.asset,
            ..Default::default()
        }
    }
}

#[derive(Deserialize)]
struct SharedList {
    #[serde(default)]
    entries: Vec<SharedItem>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SharedItem {
    kind: String,
    #[serde(default)]
    lib: String,
    #[serde(default)]
    lib_name: String,
    #[serde(default)]
    path: String,
    name: String,
    #[serde(default)]
    dir: bool,
    #[serde(default)]
    size: u64,
    #[serde(default)]
    items: Option<u32>,
    #[serde(default)]
    mtime: Option<String>,
    #[serde(default)]
    asset: String,
}

#[derive(Deserialize)]
struct TrashList {
    #[serde(default)]
    entries: Vec<TrashItem>,
}

#[derive(Clone, Copy, PartialEq)]
enum Sort {
    Name,
    Size,
    When,
}

struct State {
    s: Session,
    libs: Vec<Library>,
    place: Place,
    items: Vec<Item>,
    sort: (Sort, bool), // key, ascending
    /// Bumped on every navigation, so a slow listing for a folder left behind is dropped.
    generation: u32,
}

struct Ui {
    win: adw::ApplicationWindow,
    split: adw::NavigationSplitView,
    sidebar: gtk::ListBox,
    content: gtk::Stack,
    crumbs: gtk::Box,
    title: adw::WindowTitle,
    back: gtk::Button,
    upload: gtk::Button,
    empty_trash: gtk::Button,
    more: gtk::MenuButton,
    search_bar: gtk::SearchBar,
    search: gtk::SearchEntry,
    list: gtk::ListView,
    store: gio::ListStore,
    selection: gtk::SingleSelection,
    header_row: gtk::Box,
    body: gtk::Stack,
    empty: adw::StatusPage,
    progress: gtk::DrawingArea,
    progress_value: Rc<Cell<f64>>,
    menu: gtk::PopoverMenu,
}

type Files = Rc<(RefCell<State>, Ui)>;

pub fn build(s: &Session, win: &adw::ApplicationWindow) -> gtk::Widget {
    let split = adw::NavigationSplitView::builder()
        .min_sidebar_width(220.0)
        .max_sidebar_width(260.0)
        .build();

    // Sidebar
    let sidebar = gtk::ListBox::builder()
        .css_classes(["navigation-sidebar"])
        .build();
    let side_view = adw::ToolbarView::new();
    side_view.add_top_bar(
        &adw::HeaderBar::builder()
            .title_widget(&adw::WindowTitle::new("檔案", ""))
            .show_end_title_buttons(false)
            .build(),
    );
    side_view.set_content(Some(
        &gtk::ScrolledWindow::builder()
            .hscrollbar_policy(gtk::PolicyType::Never)
            .child(&sidebar)
            .build(),
    ));
    split.set_sidebar(Some(
        &adw::NavigationPage::builder()
            .title("檔案")
            .child(&side_view)
            .build(),
    ));

    // Header
    let header = adw::HeaderBar::new();
    let back = ui::icon_button("go-previous-symbolic", "上一層");
    let upload = ui::content_button("nc-upload-symbolic", "上傳");
    upload.set_tooltip_text(Some("上傳檔案"));
    upload.add_css_class("raised");
    header.pack_start(&back);
    header.pack_start(&upload);
    let crumbs = ui::hbox(0);
    crumbs.add_css_class("crumbs");
    let title = adw::WindowTitle::new("", "");
    let title_stack = gtk::Stack::new();
    title_stack.add_named(&crumbs, Some("crumbs"));
    title_stack.add_named(&title, Some("title"));
    header.set_title_widget(Some(&title_stack));
    let more_menu = gio::Menu::new();
    more_menu.append(Some("新資料夾"), Some("files.mkdir"));
    more_menu.append(Some("重新整理"), Some("files.refresh"));
    let more = gtk::MenuButton::builder()
        .icon_name("view-more-symbolic")
        .menu_model(&more_menu)
        .tooltip_text("更多")
        .css_classes(["flat"])
        .build();
    let search_btn = gtk::ToggleButton::builder()
        .icon_name("system-search-symbolic")
        .tooltip_text("搜尋")
        .css_classes(["flat"])
        .build();
    let empty_trash = gtk::Button::builder()
        .label("清空垃圾桶")
        .css_classes(["destructive-action"])
        .visible(false)
        .build();
    let progress_value = Rc::new(Cell::new(0.0));
    let progress = gtk::DrawingArea::builder()
        .content_width(18)
        .content_height(18)
        .visible(false)
        .tooltip_text("正在上傳")
        .valign(gtk::Align::Center)
        .build();
    let pv = progress_value.clone();
    progress.set_draw_func(move |w, cr, width, height| {
        // The upload pie: a faint disc, filled clockwise from 12 o'clock as files go up.
        let c = w.color();
        let (x, y, r) = (
            width as f64 / 2.0,
            height as f64 / 2.0,
            width.min(height) as f64 / 2.0 - 1.0,
        );
        cr.set_source_rgba(c.red() as f64, c.green() as f64, c.blue() as f64, 0.2);
        cr.arc(x, y, r, 0.0, std::f64::consts::TAU);
        let _ = cr.fill();
        cr.set_source_rgba(c.red() as f64, c.green() as f64, c.blue() as f64, 0.9);
        cr.move_to(x, y);
        cr.arc(
            x,
            y,
            r,
            -std::f64::consts::FRAC_PI_2,
            -std::f64::consts::FRAC_PI_2 + std::f64::consts::TAU * pv.get(),
        );
        let _ = cr.fill();
    });
    header.pack_end(&more);
    header.pack_end(&search_btn);
    header.pack_end(&empty_trash);
    header.pack_end(&progress);

    let search = gtk::SearchEntry::builder()
        .placeholder_text("搜尋檔案")
        .hexpand(true)
        .build();
    let search_bar = gtk::SearchBar::builder()
        .child(
            &adw::Clamp::builder()
                .maximum_size(480)
                .child(&search)
                .build(),
        )
        .build();
    search_bar.connect_entry(&search);
    search_btn
        .bind_property("active", &search_bar, "search-mode-enabled")
        .bidirectional()
        .build();

    // List
    let store = gio::ListStore::new::<glib::BoxedAnyObject>();
    let selection = gtk::SingleSelection::builder()
        .model(&store)
        .autoselect(false)
        .can_unselect(true)
        .build();
    let factory = gtk::SignalListItemFactory::new();
    let list = gtk::ListView::builder()
        .model(&selection)
        .factory(&factory)
        .css_classes(["files-list"])
        .single_click_activate(false)
        .build();
    let header_row = ui::hbox(12);
    header_row.add_css_class("files-head");
    let scroller = gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::Never)
        .child(&list)
        .vexpand(true)
        .build();
    let listing = ui::vbox(0);
    listing.append(&header_row);
    listing.append(&scroller);
    let empty = adw::StatusPage::builder()
        .icon_name("folder-symbolic")
        .vexpand(true)
        .build();
    let loading = adw::Spinner::builder()
        .width_request(32)
        .height_request(32)
        .halign(gtk::Align::Center)
        .valign(gtk::Align::Center)
        .build();
    let body = gtk::Stack::new();
    body.add_named(&listing, Some("list"));
    body.add_named(&empty, Some("empty"));
    body.add_named(&loading, Some("loading"));

    let browser = adw::ToolbarView::new();
    browser.add_top_bar(&header);
    browser.add_top_bar(&search_bar);
    browser.set_content(Some(&body));
    let content = gtk::Stack::builder()
        .transition_type(gtk::StackTransitionType::Crossfade)
        .build();
    content.add_named(&browser, Some("browser"));
    let backup_page = crate::backup::build(s);
    content.add_named(&backup_page, Some("backup"));
    split.set_content(Some(
        &adw::NavigationPage::builder()
            .title("檔案")
            .child(&content)
            .build(),
    ));

    let menu = gtk::PopoverMenu::from_model(None::<&gio::MenuModel>);
    menu.set_has_arrow(false);
    menu.add_css_class("file-menu");
    menu.set_halign(gtk::Align::Start);
    menu.set_parent(&list);

    let files: Files = Rc::new((
        RefCell::new(State {
            s: s.clone(),
            libs: vec![],
            place: Place::Home,
            items: vec![],
            sort: (Sort::Name, true),
            generation: 0,
        }),
        Ui {
            win: win.clone(),
            split: split.clone(),
            sidebar: sidebar.clone(),
            content,
            crumbs,
            title,
            back: back.clone(),
            upload: upload.clone(),
            empty_trash: empty_trash.clone(),
            more,
            search_bar: search_bar.clone(),
            search: search.clone(),
            list: list.clone(),
            store,
            selection,
            header_row,
            body,
            empty,
            progress,
            progress_value,
            menu,
        },
    ));
    let title_stack2 = title_stack.clone();
    let f = files.clone();
    files.1.content.connect_visible_child_name_notify(move |_| {
        title_stack2.set_visible_child_name(if matches!(f.0.borrow().place, Place::Folder { .. }) {
            "crumbs"
        } else {
            "title"
        })
    });
    title_stack.set_visible_child_name("title");

    setup_rows(&files, &factory);
    setup_actions(&files, &split);
    setup_sidebar(&files);

    let f = files.clone();
    back.connect_clicked(move |_| go_up(&f));
    let f = files.clone();
    upload.connect_clicked(move |_| pick_upload(&f));
    let f = files.clone();
    empty_trash.connect_clicked(move |b| {
        let f = f.clone();
        ui::confirm(
            b,
            "清空垃圾桶？",
            "垃圾桶裡的項目會永久刪除，無法復原。",
            "清空",
            move || {
                let s = f.0.borrow().s.clone();
                let f = f.clone();
                ui::spawn(
                    move || s.send("DELETE", api::paths::FILE_TRASH_EMPTY, &[], None),
                    move |r| done(&f, r.map(|_| "已清空垃圾桶".into())),
                );
            },
        );
    });
    let f = files.clone();
    list.connect_activate(move |_, pos| activate(&f, pos));
    let f = files.clone();
    search.connect_search_changed(move |e| {
        let q = e.text().trim().to_string();
        let cur = f.0.borrow().place.clone();
        match (&cur, q.is_empty()) {
            (Place::Search { lib, .. }, true) => {
                let back = match lib {
                    Some(l) => Place::Folder {
                        lib: l.clone(),
                        path: String::new(),
                    },
                    None => Place::Home,
                };
                navigate(&f, back)
            }
            (_, true) => {}
            (Place::Search { lib, .. }, false) => navigate(
                &f,
                Place::Search {
                    lib: lib.clone(),
                    q,
                },
            ),
            (Place::Folder { lib, .. }, false) => navigate(
                &f,
                Place::Search {
                    lib: Some(lib.clone()),
                    q,
                },
            ),
            (_, false) => navigate(&f, Place::Search { lib: None, q }),
        }
    });

    // Files dropped from the desktop are uploaded to the open folder.
    let drop = gtk::DropTarget::new(gdk::FileList::static_type(), gdk::DragAction::COPY);
    let f = files.clone();
    drop.connect_drop(move |_, v, _, _| {
        let Ok(list) = v.get::<gdk::FileList>() else {
            return false;
        };
        let paths: Vec<PathBuf> = list.files().iter().filter_map(|f| f.path()).collect();
        upload_files(&f, paths);
        true
    });
    browser.add_controller(drop);

    // Keyboard: Delete trashes, Alt+Up goes up, Ctrl+U uploads, Ctrl+Shift+N makes a folder, Ctrl+F searches.
    let keys = gtk::ShortcutController::new();
    let add = |accel: &str, action: &str| {
        keys.add_shortcut(gtk::Shortcut::new(
            gtk::ShortcutTrigger::parse_string(accel),
            Some(gtk::NamedAction::new(action)),
        ))
    };
    add("<Alt>Up", "files.up");
    add("<Control>u", "files.upload");
    add("<Control><Shift>n", "files.mkdir");
    let s2 = search_bar.clone();
    keys.add_shortcut(gtk::Shortcut::new(
        gtk::ShortcutTrigger::parse_string("<Control>f"),
        Some(gtk::CallbackAction::new(move |_, _| {
            s2.set_search_mode(true);
            glib::Propagation::Stop
        })),
    ));
    browser.add_controller(keys);
    let list_keys = gtk::ShortcutController::new();
    list_keys.add_shortcut(gtk::Shortcut::new(
        gtk::ShortcutTrigger::parse_string("Delete"),
        Some(gtk::NamedAction::new("files.trash")),
    ));
    list.add_controller(list_keys);

    load_libraries(&files, true);
    split.upcast()
}

// ---- sidebar ----

const PLACES: [(&str, &str, &str); 4] = [
    ("home", "user-home-symbolic", "首頁"),
    ("recent", "document-open-recent-symbolic", "最近項目"),
    ("shared", "folder-publicshare-symbolic", "共用"),
    ("trash", "user-trash-symbolic", "最近刪除"),
];

fn side_row(id: &str, icon: &str, text: &str) -> gtk::ListBoxRow {
    let b = ui::hbox(12);
    b.append(&gtk::Image::from_icon_name(icon));
    b.append(&ui::label(text, &[]));

    gtk::ListBoxRow::builder().child(&b).name(id).build()
}

fn side_heading(text: &str) -> gtk::ListBoxRow {
    gtk::ListBoxRow::builder()
        .child(&ui::label(text, &["heading", "side-heading"]))
        .selectable(false)
        .activatable(false)
        .build()
}

fn setup_sidebar(f: &Files) {
    let sb = &f.1.sidebar;
    let f2 = f.clone();
    sb.connect_row_activated(move |_, row| {
        let id = row.widget_name().to_string();
        let place = match id.as_str() {
            "home" => Place::Home,
            "recent" => Place::Recent,
            "shared" => Place::Shared,
            "trash" => Place::Trash,
            "backup" => Place::Backup,
            lib => match f2
                .0
                .borrow()
                .libs
                .iter()
                .find(|l| format!("lib:{}", l.id) == lib)
                .cloned()
            {
                Some(l) => Place::Folder {
                    lib: l,
                    path: String::new(),
                },
                None => return,
            },
        };
        f2.1.search.set_text("");
        f2.1.search_bar.set_search_mode(false);
        navigate(&f2, place);
        f2.1.split.set_show_content(true);
    });
    fill_sidebar(f);
}

fn fill_sidebar(f: &Files) {
    let sb = &f.1.sidebar;
    while let Some(c) = sb.first_child() {
        sb.remove(&c);
    }
    sb.append(&side_heading("檔案"));
    for (id, icon, text) in PLACES {
        sb.append(&side_row(id, icon, text));
    }
    let libs = f.0.borrow().libs.clone();
    if !libs.is_empty() {
        sb.append(&side_heading("位置"));
        for l in &libs {
            sb.append(&side_row(
                &format!("lib:{}", l.id),
                "drive-harddisk-symbolic",
                &l.name,
            ));
        }
    }
    sb.append(&side_heading("這台電腦"));
    sb.append(&side_row("backup", "nc-backup-symbolic", "備份"));
    select_side(f);
}

/// Marks the sidebar row of the current place.
fn select_side(f: &Files) {
    let want = match &f.0.borrow().place {
        Place::Home => "home".to_string(),
        Place::Recent => "recent".into(),
        Place::Shared => "shared".into(),
        Place::Trash => "trash".into(),
        Place::Backup => "backup".into(),
        Place::Folder { lib, .. } => format!("lib:{}", lib.id),
        Place::Search { lib: Some(lib), .. } => format!("lib:{}", lib.id),
        Place::Search { lib: None, .. } => String::new(),
    };
    let mut row = f.1.sidebar.first_child();
    while let Some(r) = row {
        if let Some(lr) = r.downcast_ref::<gtk::ListBoxRow>()
            && lr.widget_name() == want.as_str()
        {
            f.1.sidebar.select_row(Some(lr));
            return;
        }
        row = r.next_sibling();
    }
    f.1.sidebar.unselect_all();
}

fn load_libraries(f: &Files, open_first: bool) {
    let s = f.0.borrow().s.clone();
    let f = f.clone();
    ui::spawn(
        move || s.get::<Vec<Library>>(api::paths::LIBRARIES, &[]),
        move |r| match r {
            Ok(libs) => {
                f.0.borrow_mut().libs = libs;
                fill_sidebar(&f);
                if open_first {
                    navigate(&f, Place::Home);
                }
            }
            Err(e) => {
                ui::toast(&f.1.list, &e);
                if open_first {
                    navigate(&f, Place::Home);
                }
            }
        },
    );
}

// ---- navigation ----

fn navigate(f: &Files, place: Place) {
    let generation = {
        let mut st = f.0.borrow_mut();
        st.place = place.clone();
        st.generation += 1;
        st.generation
    };
    select_side(f);
    let u = &f.1;
    if place == Place::Backup {
        u.content.set_visible_child_name("backup");
        return;
    }
    u.content.set_visible_child_name("browser");
    let in_folder = matches!(place, Place::Folder { .. });
    u.back.set_visible(in_folder);
    u.upload.set_visible(in_folder);
    u.more.set_visible(in_folder);
    u.empty_trash.set_visible(place == Place::Trash);
    if let Some(ts) = u.crumbs.parent().and_downcast::<gtk::Stack>() {
        ts.set_visible_child_name(if in_folder { "crumbs" } else { "title" });
    }
    u.title.set_title(match &place {
        Place::Home => "首頁",
        Place::Recent => "最近項目",
        Place::Shared => "共用",
        Place::Trash => "最近刪除",
        Place::Search { .. } => "搜尋結果",
        _ => "",
    });
    u.title.set_subtitle(match &place {
        Place::Search { lib: Some(l), .. } => l.name.as_str(),
        _ => "",
    });
    draw_crumbs(f);
    draw_header(f);
    u.body.set_visible_child_name("loading");

    let s = f.0.borrow().s.clone();
    let libs = f.0.borrow().libs.clone();
    let f = f.clone();
    let place2 = place.clone();
    ui::spawn(
        move || -> R<Vec<Item>> {
            Ok(match &place2 {
                Place::Home => libs
                    .iter()
                    .map(|l| Item {
                        name: l.name.clone(),
                        dir: true,
                        size: l.total.saturating_sub(l.free),
                        lib: l.id.clone(),
                        library: Some(l.clone()),
                        ..Default::default()
                    })
                    .collect(),
                Place::Recent => s
                    .get::<Listing>(api::paths::FILE_RECENT, &[])?
                    .entries
                    .into_iter()
                    .map(Item::from)
                    .collect(),
                Place::Shared => s
                    .get::<SharedList>(api::paths::FILES_SHARED_WITH_ME, &[])?
                    .entries
                    .into_iter()
                    .filter(|x| x.kind != "album")
                    .map(|x| {
                        let library = (x.kind == "library").then(|| Library {
                            id: x.lib.clone(),
                            name: x.lib_name.clone(),
                            ..Default::default()
                        });
                        Item {
                            name: x.name,
                            dir: x.dir || library.is_some(),
                            size: x.size,
                            items: x.items,
                            when: x.mtime.unwrap_or_default(),
                            lib: x.lib,
                            path: x.path,
                            asset: x.asset,
                            library,
                            from: None,
                        }
                    })
                    .collect(),
                Place::Trash => s
                    .get::<TrashList>(api::paths::FILE_TRASH, &[])?
                    .entries
                    .into_iter()
                    .map(|t| Item {
                        name: t.name,
                        dir: t.dir,
                        size: t.size,
                        when: t.deleted_at,
                        lib: t.lib,
                        path: t.path,
                        from: Some(t.from),
                        ..Default::default()
                    })
                    .collect(),
                Place::Folder { lib, path } => s
                    .get::<Listing>(api::paths::FILES, &[("lib", &lib.id), ("path", path)])?
                    .entries
                    .into_iter()
                    .map(Item::from)
                    .collect(),
                Place::Search { lib, q } => {
                    let mut query = vec![("q", q.as_str())];
                    if let Some(l) = lib {
                        query.push(("lib", l.id.as_str()));
                    }
                    s.get::<Listing>(api::paths::FILE_SEARCH, &query)?
                        .entries
                        .into_iter()
                        .map(Item::from)
                        .collect()
                }
                Place::Backup => vec![],
            })
        },
        move |r| {
            if f.0.borrow().generation != generation {
                return; // the user has moved on
            }
            match r {
                Ok(items) => {
                    f.0.borrow_mut().items = items;
                    show_items(&f);
                }
                Err(e) => {
                    f.0.borrow_mut().items.clear();
                    show_items(&f);
                    f.1.empty.set_title("無法載入");
                    f.1.empty.set_description(Some(&e));
                    f.1.empty.set_child(None::<&gtk::Widget>);
                }
            }
        },
    );
}

fn go_up(f: &Files) {
    let place = f.0.borrow().place.clone();
    if let Place::Folder { lib, path } = place {
        if path.is_empty() || path == "." {
            navigate(f, Place::Home);
        } else {
            let parent = path
                .rsplit_once('/')
                .map(|(p, _)| p.to_string())
                .unwrap_or_default();
            navigate(f, Place::Folder { lib, path: parent });
        }
    }
}

/// 家庭相片 / 2026 / 京都 2026 秋: each part opens that folder.
fn draw_crumbs(f: &Files) {
    let c = &f.1.crumbs;
    ui::clear(c);
    let Place::Folder { lib, path } = f.0.borrow().place.clone() else {
        return;
    };
    let parts: Vec<String> = path
        .split('/')
        .filter(|p| !p.is_empty() && *p != ".")
        .map(String::from)
        .collect();
    let mut targets = vec![(lib.name.clone(), String::new())];
    for (i, p) in parts.iter().enumerate() {
        targets.push((p.clone(), parts[..=i].join("/")));
    }
    let last = targets.len() - 1;
    for (i, (name, target)) in targets.into_iter().enumerate() {
        if i > 0 {
            c.append(
                &gtk::Label::builder()
                    .label("/")
                    .css_classes(["dim-label", "crumb-sep"])
                    .build(),
            );
        }
        let b = gtk::Button::builder()
            .label(&name)
            .css_classes(["flat", "crumb"])
            .build();
        if i == last {
            b.add_css_class("current");
        }
        let (f2, lib) = (f.clone(), lib.clone());
        b.connect_clicked(move |_| {
            navigate(
                &f2,
                Place::Folder {
                    lib: lib.clone(),
                    path: target.clone(),
                },
            )
        });
        c.append(&b);
    }
}

/// 名稱 ↓ · 大小 · 修改日期: each title sorts by itself, a second click reverses.
fn draw_header(f: &Files) {
    let h = &f.1.header_row;
    ui::clear(h);
    let (sort, place) = (f.0.borrow().sort, f.0.borrow().place.clone());
    let when_title = if place == Place::Trash {
        "刪除日期"
    } else {
        "修改日期"
    };
    let size_title = if place == Place::Home {
        "已使用"
    } else {
        "大小"
    };
    for (key, text, class) in [
        (Sort::Name, "名稱", "c-name"),
        (Sort::Size, size_title, "c-size"),
        (Sort::When, when_title, "c-when"),
    ] {
        let b = gtk::Button::builder()
            .css_classes(["flat", "col-head", class])
            .build();
        let line = ui::hbox(4);
        line.append(&gtk::Label::new(Some(text)));
        if sort.0 == key {
            line.append(&gtk::Image::from_icon_name(if sort.1 {
                "pan-down-symbolic"
            } else {
                "pan-up-symbolic"
            }));
            b.add_css_class("sorted");
        }
        b.set_child(Some(&line));
        if key == Sort::Name {
            b.set_hexpand(true);
        }
        let f2 = f.clone();
        b.connect_clicked(move |_| {
            {
                let mut st = f2.0.borrow_mut();
                st.sort = if st.sort.0 == key {
                    (key, !st.sort.1)
                } else {
                    (key, key == Sort::Name)
                };
            }
            draw_header(&f2);
            show_items(&f2);
        });
        h.append(&b);
    }
}

fn show_items(f: &Files) {
    let (mut items, sort, place) = {
        let st = f.0.borrow();
        (st.items.clone(), st.sort, st.place.clone())
    };
    // Folders first, as Files and Finder list them; recent and trash keep the server's newest-first order until sorted.
    let keep_order = matches!(place, Place::Recent | Place::Trash) && sort == (Sort::Name, true);
    if !keep_order {
        items.sort_by(|a, b| {
            let o = match sort.0 {
                Sort::Name => natural(&a.name, &b.name),
                Sort::Size => a.size.cmp(&b.size),
                Sort::When => a.when.cmp(&b.when),
            };
            b.dir.cmp(&a.dir).then(if sort.1 { o } else { o.reverse() })
        });
    }
    let u = &f.1;
    u.store.remove_all();
    let objs: Vec<glib::BoxedAnyObject> =
        items.into_iter().map(glib::BoxedAnyObject::new).collect();
    u.store.extend_from_slice(&objs);
    if objs.is_empty() {
        let (title, icon, desc): (&str, &str, &str) = match place {
            Place::Home => (
                "沒有儲存空間",
                "drive-harddisk-symbolic",
                "請管理員在網頁管理介面新增。",
            ),
            Place::Recent => ("沒有最近項目", "document-open-recent-symbolic", ""),
            Place::Shared => ("沒有共用項目", "folder-publicshare-symbolic", ""),
            Place::Trash => ("垃圾桶是空的", "user-trash-symbolic", ""),
            Place::Search { .. } => ("找不到符合的檔案", "system-search-symbolic", ""),
            _ => ("資料夾是空的", "folder-symbolic", ""),
        };
        u.empty.set_title(title);
        u.empty.set_icon_name(Some(icon));
        u.empty.set_description((!desc.is_empty()).then_some(desc));
        if matches!(place, Place::Folder { .. }) {
            let b = gtk::Button::builder()
                .label("上傳檔案…")
                .css_classes(["pill", "suggested-action"])
                .halign(gtk::Align::Center)
                .build();
            let f2 = f.clone();
            b.connect_clicked(move |_| pick_upload(&f2));
            u.empty.set_child(Some(&b));
        } else {
            u.empty.set_child(None::<&gtk::Widget>);
        }
        u.body.set_visible_child_name("empty");
    } else {
        u.body.set_visible_child_name("list");
    }
    u.empty_trash.set_sensitive(!objs.is_empty());
}

/// "IMG_9" before "IMG_10", ignoring case.
fn natural(a: &str, b: &str) -> std::cmp::Ordering {
    collate_key(a).cmp(&collate_key(b))
}

fn collate_key(s: &str) -> Vec<u8> {
    use glib::translate::ToGlibPtr;
    // glib-rs doesn't wrap g_utf8_collate_key_for_filename. The key is bytes, not UTF-8 (so not a
    // GString), and ours to free.
    unsafe {
        let p = glib::ffi::g_utf8_collate_key_for_filename(s.to_glib_none().0, -1);
        let key = std::ffi::CStr::from_ptr(p).to_bytes().to_vec();
        glib::ffi::g_free(p.cast());
        key
    }
}

// ---- rows ----

fn item_at(f: &Files, pos: u32) -> Option<Item> {
    f.1.store
        .item(pos)
        .and_downcast::<glib::BoxedAnyObject>()
        .map(|o| o.borrow::<Item>().clone())
}

fn selected(f: &Files) -> Option<Item> {
    let pos = f.1.selection.selected();
    (pos != gtk::INVALID_LIST_POSITION)
        .then(|| item_at(f, pos))
        .flatten()
}

fn file_icon(it: &Item) -> gio::Icon {
    if it.library.is_some() {
        return gio::ThemedIcon::new("drive-harddisk").upcast();
    }
    if it.dir {
        return gio::ThemedIcon::new("folder").upcast();
    }
    let (ctype, _) = gio::content_type_guess(Some(it.name.as_str()), None::<&[u8]>);
    gio::content_type_get_icon(&ctype)
}

fn setup_rows(f: &Files, factory: &gtk::SignalListItemFactory) {
    let f1 = f.clone();
    factory.connect_setup(move |_, li| {
        let li = li.downcast_ref::<gtk::ListItem>().unwrap();
        let row = ui::hbox(12);
        row.add_css_class("file-row");
        let icon = gtk::Image::builder()
            .pixel_size(32)
            .css_classes(["file-icon"])
            .build();
        // A bare Picture would ask for the thumbnail's own size and outgrow the row.
        let (thumb, _) = ui::art(32, "file-thumb", "image-x-generic-symbolic");
        thumb.set_visible(false);
        let name = ui::label("", &["c-name"]);
        name.set_hexpand(true);
        let size = gtk::Label::builder()
            .xalign(1.0)
            .css_classes(["dim-label", "c-size", "numeric"])
            .build();
        let when = gtk::Label::builder()
            .xalign(0.0)
            .css_classes(["dim-label", "c-when", "numeric"])
            .build();
        row.append(&icon);
        row.append(&thumb);
        row.append(&name);
        row.append(&size);
        row.append(&when);
        li.set_child(Some(&row));
        // Right click: select this row and open the menu where the pointer is.
        let click = gtk::GestureClick::builder()
            .button(gdk::BUTTON_SECONDARY)
            .build();
        let (f2, weak) = (f1.clone(), li.downgrade());
        click.connect_pressed(move |g, _, x, y| {
            let Some(li) = weak.upgrade() else { return };
            let Some(row) = g.widget() else { return };
            f2.1.selection.set_selected(li.position());
            let p = row
                .compute_point(&f2.1.list, &gtk::graphene::Point::new(x as f32, y as f32))
                .unwrap_or(gtk::graphene::Point::new(x as f32, y as f32));
            open_menu(&f2, p.x() as f64, p.y() as f64);
            g.set_state(gtk::EventSequenceState::Claimed);
        });
        row.add_controller(click);
    });
    let f2 = f.clone();
    factory.connect_bind(move |_, li| {
        let li = li.downcast_ref::<gtk::ListItem>().unwrap();
        let Some(it) = li
            .item()
            .and_downcast::<glib::BoxedAnyObject>()
            .map(|o| o.borrow::<Item>().clone())
        else {
            return;
        };
        let row = li.child().and_downcast::<gtk::Box>().unwrap();
        let icon = row.first_child().and_downcast::<gtk::Image>().unwrap();
        let thumb = icon.next_sibling().and_downcast::<gtk::Overlay>().unwrap();
        let pic = thumb.last_child().and_downcast::<gtk::Picture>().unwrap();
        let name = thumb.next_sibling().and_downcast::<gtk::Label>().unwrap();
        let size = name.next_sibling().and_downcast::<gtk::Label>().unwrap();
        let when = size.next_sibling().and_downcast::<gtk::Label>().unwrap();
        icon.set_from_gicon(&file_icon(&it));
        icon.set_visible(true);
        thumb.set_visible(false);
        pic.set_paintable(None::<&gdk::Paintable>);
        if !it.asset.is_empty() {
            // Indexed photos and videos show their thumbnail; the icon stays until it arrives.
            let (tw, pw, iw) = (thumb.downgrade(), pic.downgrade(), icon.downgrade());
            let s = f2.0.borrow().s.clone();
            ui::texture(&s, &api::paths::photo_thumb(&it.asset), &[], 96, move |t| {
                if let (Some(tp), Some(pp), Some(ip), Some(t)) =
                    (tw.upgrade(), pw.upgrade(), iw.upgrade(), t)
                {
                    pp.set_paintable(Some(&t));
                    tp.set_visible(true);
                    ip.set_visible(false);
                }
            });
        }
        name.set_label(&it.name);
        name.set_tooltip_text(
            it.from
                .as_deref()
                .map(|p| format!("原位置：{p}"))
                .as_deref(),
        );
        size.set_label(&if let Some(l) = &it.library {
            if l.total > 0 {
                format!("{} / {}", api::fmt_bytes(it.size), api::fmt_bytes(l.total))
            } else {
                String::new()
            }
        } else if it.dir {
            it.items.map(|n| format!("{n} 個項目")).unwrap_or_default()
        } else {
            api::fmt_bytes(it.size)
        });
        when.set_label(&api::fmt_time(&it.when));
    });
}

fn open_menu(f: &Files, x: f64, y: f64) {
    let place = f.0.borrow().place.clone();
    let it = selected(f);
    let m = gio::Menu::new();
    if place == Place::Trash {
        m.append(Some("還原"), Some("files.restore"));
        let sec = gio::Menu::new();
        sec.append(Some("永久刪除"), Some("files.delete-forever"));
        m.append_section(None, &sec);
    } else if it.as_ref().is_some_and(|i| i.library.is_none()) {
        if !it.as_ref().unwrap().dir {
            m.append(Some("下載"), Some("files.download"));
        }
        let sec = gio::Menu::new();
        let del = gio::MenuItem::new(Some("移到垃圾桶"), Some("files.trash"));
        del.set_attribute_value("accel", Some(&"Delete".to_variant()));
        sec.append_item(&del);
        m.append_section(None, &sec);
    } else {
        return;
    }
    f.1.menu.set_menu_model(Some(&m));
    f.1.menu
        .set_pointing_to(Some(&gdk::Rectangle::new(x as i32, y as i32, 1, 1)));
    f.1.menu.popup();
}

fn activate(f: &Files, pos: u32) {
    let Some(it) = item_at(f, pos) else { return };
    if let Some(lib) = it.library {
        return navigate(
            f,
            Place::Folder {
                lib,
                path: String::new(),
            },
        );
    }
    if f.0.borrow().place == Place::Trash {
        return;
    }
    let lib =
        f.0.borrow()
            .libs
            .iter()
            .find(|l| l.id == it.lib)
            .cloned()
            .or_else(|| match &f.0.borrow().place {
                Place::Folder { lib, .. } => Some(lib.clone()),
                _ => None,
            });
    if it.dir {
        if let Some(lib) = lib {
            navigate(f, Place::Folder { lib, path: it.path });
        }
        return;
    }
    // A file opens in its default app from a temporary copy.
    let s = f.0.borrow().s.clone();
    let dest = glib::user_cache_dir()
        .join("neko-cloud")
        .join("open")
        .join(&it.name);
    let _ = std::fs::create_dir_all(dest.parent().unwrap());
    let (f2, d2) = (f.clone(), dest.clone());
    ui::toast(&f.1.list, &format!("正在開啟「{}」…", it.name));
    ui::spawn(
        move || {
            s.download_to(
                api::paths::FILE_DOWNLOAD,
                &[("lib", &it.lib), ("path", &it.path)],
                &d2,
            )
        },
        move |r| match r {
            Ok(()) => {
                gtk::FileLauncher::new(Some(&gio::File::for_path(&dest))).launch(
                    Some(&f2.1.win),
                    gio::Cancellable::NONE,
                    |_| {},
                );
            }
            Err(e) => ui::toast(&f2.1.list, &e),
        },
    );
}

// ---- actions ----

fn setup_actions(f: &Files, on: &impl IsA<gtk::Widget>) {
    let group = gio::SimpleActionGroup::new();
    let add = |name: &str, run: Box<dyn Fn(&Files)>| {
        let a = gio::SimpleAction::new(name, None);
        let f2 = f.clone();
        a.connect_activate(move |_, _| run(&f2));
        group.add_action(&a);
    };
    add("up", Box::new(go_up));
    add(
        "upload",
        Box::new(|f| {
            if matches!(f.0.borrow().place, Place::Folder { .. }) {
                pick_upload(f)
            }
        }),
    );
    add(
        "refresh",
        Box::new(|f| {
            let p = f.0.borrow().place.clone();
            navigate(f, p)
        }),
    );
    add(
        "mkdir",
        Box::new(|f| {
            let Place::Folder { lib, path } = f.0.borrow().place.clone() else {
                return;
            };
            let f2 = f.clone();
            ui::ask_name(&f.1.list, "新資料夾", "", "建立", move |name| {
                if name.contains(['/', '\\']) {
                    return ui::toast(&f2.1.list, "資料夾名稱不能有斜線。");
                }
                let (s, target, lib_id) =
                    (f2.0.borrow().s.clone(), join(&path, &name), lib.id.clone());
                let f3 = f2.clone();
                ui::spawn(
                    move || {
                        s.send(
                            "POST",
                            api::paths::FILE_MKDIR,
                            &[],
                            Some(serde_json::json!({ "lib": lib_id, "path": target })),
                        )
                    },
                    move |r| done(&f3, r.map(|_| String::new())),
                );
            });
        }),
    );
    add(
        "download",
        Box::new(|f| {
            let Some(it) = selected(f).filter(|i| !i.dir) else {
                return;
            };
            let s = f.0.borrow().s.clone();
            let dest = api::unique_download_path(&it.name);
            let f2 = f.clone();
            ui::toast(&f.1.list, &format!("正在下載「{}」…", it.name));
            ui::spawn(
                move || {
                    s.download_to(
                        api::paths::FILE_DOWNLOAD,
                        &[("lib", &it.lib), ("path", &it.path)],
                        &dest,
                    )
                    .map(|_| dest)
                },
                move |r| match r {
                    Ok(dest) => {
                        let name = dest
                            .file_name()
                            .map(|n| n.to_string_lossy().to_string())
                            .unwrap_or_default();
                        let win = f2.1.win.clone();
                        ui::toast_with(
                            &f2.1.list,
                            &format!("已下載「{name}」"),
                            "在「檔案」中顯示",
                            move || {
                                gtk::FileLauncher::new(Some(&gio::File::for_path(&dest)))
                                    .open_containing_folder(
                                        Some(&win),
                                        gio::Cancellable::NONE,
                                        |_| {},
                                    );
                            },
                        );
                    }
                    Err(e) => ui::toast(&f2.1.list, &e),
                },
            );
        }),
    );
    add(
        "trash",
        Box::new(|f| {
            if matches!(f.0.borrow().place, Place::Trash | Place::Home) {
                return;
            }
            let Some(it) = selected(f).filter(|i| i.library.is_none()) else {
                return;
            };
            let s = f.0.borrow().s.clone();
            let f2 = f.clone();
            ui::spawn(
                move || {
                    s.send(
                        "DELETE",
                        api::paths::FILE_DELETE,
                        &[("lib", &it.lib), ("path", &it.path)],
                        None,
                    )
                    .map(|_| format!("已把「{}」移到垃圾桶", it.name))
                },
                move |r| done(&f2, r),
            );
        }),
    );
    add(
        "restore",
        Box::new(|f| {
            let Some(it) = selected(f) else { return };
            let s = f.0.borrow().s.clone();
            let f2 = f.clone();
            ui::spawn(
                move || {
                    s.send(
                        "POST",
                        api::paths::FILE_RESTORE,
                        &[],
                        Some(serde_json::json!({ "lib": it.lib, "path": it.path })),
                    )
                    .map(|_| format!("已還原「{}」", it.name))
                },
                move |r| done(&f2, r),
            );
        }),
    );
    add(
        "delete-forever",
        Box::new(|f| {
            let Some(it) = selected(f) else { return };
            let f2 = f.clone();
            ui::confirm(
                &f.1.list,
                &format!("永久刪除「{}」？", it.name),
                "這個動作無法復原。",
                "刪除",
                move || {
                    let (s, it) = (f2.0.borrow().s.clone(), it.clone());
                    let f3 = f2.clone();
                    ui::spawn(
                        move || {
                            s.send(
                                "DELETE",
                                api::paths::FILE_DELETE,
                                &[("lib", &it.lib), ("path", &it.path), ("permanent", "1")],
                                None,
                            )
                            .map(|_| String::new())
                        },
                        move |r| done(&f3, r),
                    );
                },
            );
        }),
    );
    on.insert_action_group("files", Some(&group));
}

/// After a change: says what happened (or what failed) and lists the place again.
fn done(f: &Files, r: R<String>) {
    match r {
        Ok(msg) if !msg.is_empty() => ui::toast(&f.1.list, &msg),
        Ok(_) => {}
        Err(e) => ui::toast(&f.1.list, &e),
    }
    let p = f.0.borrow().place.clone();
    navigate(f, p);
}

fn join(dir: &str, name: &str) -> String {
    if dir.is_empty() || dir == "." {
        name.to_string()
    } else {
        format!("{dir}/{name}")
    }
}

// ---- upload ----

fn pick_upload(f: &Files) {
    let dialog = gtk::FileDialog::builder()
        .title("上傳檔案")
        .accept_label("上傳")
        .modal(true)
        .build();
    let f2 = f.clone();
    dialog.open_multiple(Some(&f.1.win), gio::Cancellable::NONE, move |r| {
        let Ok(list) = r else { return }; // dismissed
        let paths: Vec<PathBuf> = (0..list.n_items())
            .filter_map(|i| list.item(i).and_downcast::<gio::File>())
            .filter_map(|f| f.path())
            .collect();
        upload_files(&f2, paths);
    });
}

fn upload_files(f: &Files, paths: Vec<PathBuf>) {
    let Place::Folder { lib, path } = f.0.borrow().place.clone() else {
        return ui::toast(&f.1.list, "請先開啟一個資料夾，再上傳檔案。");
    };
    let files: Vec<PathBuf> = paths.into_iter().filter(|p| p.is_file()).collect();
    if files.is_empty() {
        return ui::toast(&f.1.list, "只能上傳檔案。要上傳整個資料夾，請用「備份」。");
    }
    let s = f.0.borrow().s.clone();
    let total = files.len();
    let (tx, rx) = std::sync::mpsc::channel::<usize>();
    f.1.progress_value.set(0.0);
    f.1.progress.set_visible(true);
    f.1.progress.queue_draw();
    // The pie follows the uploads as they finish.
    let f2 = f.clone();
    glib::timeout_add_local(std::time::Duration::from_millis(200), move || {
        let mut last = None;
        while let Ok(n) = rx.try_recv() {
            last = Some(n);
        }
        if let Some(n) = last {
            f2.1.progress_value.set(n as f64 / total as f64);
            f2.1.progress.queue_draw();
        }
        if f2.1.progress.is_visible() {
            glib::ControlFlow::Continue
        } else {
            glib::ControlFlow::Break
        }
    });
    let f2 = f.clone();
    ui::spawn(
        move || {
            let (mut ok, mut skipped) = (0, 0);
            for (i, p) in files.iter().enumerate() {
                let name = p
                    .file_name()
                    .unwrap_or_default()
                    .to_string_lossy()
                    .to_string();
                match s.upload(&lib.id, &join(&path, &name), p) {
                    Ok(true) => ok += 1,
                    Ok(false) => skipped += 1,
                    Err(e) => return Err(format!("「{name}」上傳失敗：{e}")),
                }
                let _ = tx.send(i + 1);
            }
            Ok(if skipped > 0 {
                format!("已上傳 {ok} 個檔案，{skipped} 個同名檔案已存在，未覆寫")
            } else {
                format!("已上傳 {ok} 個檔案")
            })
        },
        move |r| {
            f2.1.progress.set_visible(false);
            done(&f2, r);
        },
    );
}

#[cfg(test)]
mod tests {
    #[test]
    fn natural_order_takes_any_name() {
        use std::cmp::Ordering::Less;
        unsafe extern "C" {
            fn setlocale(category: i32, locale: *const std::ffi::c_char) -> *mut std::ffi::c_char;
        }
        // GTK sets the user's locale; under it the collation keys are bytes, not UTF-8.
        const LC_ALL: i32 = 6; // glibc
        unsafe { setlocale(LC_ALL, c"en_US.UTF-8".as_ptr()) };
        assert_eq!(super::natural("IMG_9", "IMG_10"), Less);
        let mut names = ["夏草が邪魔をする", "京都 2026 秋", "Ａ", "édith", "music"];
        names.sort_by(|a, b| super::natural(a, b));
        assert_eq!(names.len(), 5);
    }
}
