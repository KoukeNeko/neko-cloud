//! The signed-in window: the app rail on the far left (相片, 音樂, 檔案, and the account at the bottom),
//! and the chosen app beside it (design frames 01 and 04).

use crate::api::{self, ServerUpdateStatus, Session, User};
use crate::ui;
use adw::prelude::*;
use gtk::glib;
use std::cell::RefCell;
use std::rc::Rc;
use std::time::Duration;

const APPS: [(&str, &str, &str); 3] = [
    ("photos", "image-x-generic-symbolic", "相片"),
    ("music", "folder-music-symbolic", "音樂"),
    ("files", "folder-symbolic", "檔案"),
];

pub fn build(win: &adw::ApplicationWindow, toasts: &adw::ToastOverlay, s: Session) -> gtk::Widget {
    let root = ui::hbox(0);
    root.add_css_class("shell");
    let rail = ui::vbox(10);
    rail.add_css_class("rail");
    let stack = gtk::Stack::builder()
        .transition_type(gtk::StackTransitionType::Crossfade)
        .hexpand(true)
        .build();

    // Each app is built the first time it is opened, so Photos and Music cost nothing until used.
    let built: Rc<RefCell<Vec<&'static str>>> = Rc::default();
    let items: Rc<RefCell<Vec<(&'static str, gtk::Box)>>> = Rc::default();
    let open: Rc<dyn Fn(&'static str)> = {
        let (stack, built, items, s, win) = (
            stack.clone(),
            built.clone(),
            items.clone(),
            s.clone(),
            win.clone(),
        );
        Rc::new(move |app: &'static str| {
            if !built.borrow().contains(&app) {
                built.borrow_mut().push(app);
                let page: gtk::Widget = match app {
                    "photos" => crate::photos::build(&s),
                    "music" => crate::music::build(&s, &win),
                    _ => crate::files::build(&s, &win),
                };
                stack.add_named(&page, Some(app));
            }
            stack.set_visible_child_name(app);
            for (name, item) in items.borrow().iter() {
                if *name == app {
                    item.add_css_class("active")
                } else {
                    item.remove_css_class("active")
                }
            }
            // Music keeps Music.app's red as its accent, as the Mac app does; the rest keep the system's.
            if app == "music" {
                win.add_css_class("music-accent")
            } else {
                win.remove_css_class("music-accent")
            }
        })
    };

    let handle = gtk::WindowHandle::new();
    let top = ui::vbox(10);
    for (name, icon, title) in APPS {
        let item = ui::hbox(0);
        item.add_css_class("rail-item");
        item.add_css_class(name);
        let ind = gtk::Box::builder()
            .css_classes(["ind"])
            .valign(gtk::Align::Center)
            .build();
        let b = gtk::Button::from_icon_name(icon);
        b.add_css_class("rail-btn");
        b.set_tooltip_text(Some(title));
        b.update_property(&[gtk::accessible::Property::Label(title)]);
        let f = open.clone();
        b.connect_clicked(move |_| f(name));
        item.append(&ind);
        item.append(&b);
        top.append(&item);
        items.borrow_mut().push((name, item));
    }
    handle.set_child(Some(&top));
    handle.set_vexpand(true);
    rail.append(&handle);
    rail.append(&account(win, toasts, &s));

    root.append(&rail);
    root.append(&stack);
    open("files");

    // Ctrl+1/2/3 switch apps, in rail order.
    let keys = gtk::ShortcutController::new();
    keys.set_scope(gtk::ShortcutScope::Managed);
    for (i, (name, ..)) in APPS.iter().enumerate() {
        let f = open.clone();
        let name: &'static str = name;
        keys.add_shortcut(gtk::Shortcut::new(
            gtk::ShortcutTrigger::parse_string(&format!("<Control>{}", i + 1)),
            Some(gtk::CallbackAction::new(move |_, _| {
                f(name);
                glib::Propagation::Stop
            })),
        ));
    }
    root.add_controller(keys);
    root.upcast()
}

/// The avatar at the bottom of the rail: account, server updates, shortcuts, about and sign out.
fn account(win: &adw::ApplicationWindow, toasts: &adw::ToastOverlay, s: &Session) -> gtk::Widget {
    let initial: String = s
        .username
        .chars()
        .next()
        .map(|c| c.to_uppercase().collect())
        .unwrap_or_else(|| "?".into());
    let avatar = gtk::Overlay::new();
    let face = gtk::Label::builder()
        .label(&initial)
        .css_classes(["avatar"])
        .build();
    avatar.set_child(Some(&face));
    let dot = gtk::Box::builder()
        .css_classes(["update-dot"])
        .halign(gtk::Align::End)
        .valign(gtk::Align::Start)
        .visible(false)
        .build();
    avatar.add_overlay(&dot);

    let pop = gtk::Popover::builder()
        .css_classes(["account-menu"])
        .build();
    let menu = ui::vbox(0);
    let who = ui::hbox(12);
    who.add_css_class("who");
    who.append(
        &gtk::Label::builder()
            .label(&initial)
            .css_classes(["avatar", "small"])
            .build(),
    );
    let names = ui::vbox(0);
    names.append(&ui::label(&s.username, &["heading"]));
    names.append(&ui::label(
        s.server
            .trim_start_matches("https://")
            .trim_start_matches("http://"),
        &["caption", "dim-label"],
    ));
    who.append(&names);
    menu.append(&who);
    menu.append(&gtk::Separator::new(gtk::Orientation::Horizontal));

    let row = |text: &str| {
        let b = gtk::Button::builder()
            .css_classes(["flat", "menu-row"])
            .build();
        let line = ui::hbox(8);
        line.append(
            &gtk::Label::builder()
                .label(text)
                .xalign(0.0)
                .hexpand(true)
                .build(),
        );
        b.set_child(Some(&line));
        (b, line)
    };
    let (updates, uline) = row("伺服器更新");
    updates.set_visible(false);
    let badge = gtk::Label::builder()
        .css_classes(["badge"])
        .visible(false)
        .build();
    uline.append(&badge);
    let (shortcuts, _) = row("鍵盤快捷鍵");
    let (about, _) = row("關於 Neko Cloud");
    let (logout, _) = row("登出");
    menu.append(&updates);
    menu.append(&shortcuts);
    menu.append(&about);
    menu.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
    menu.append(&logout);
    pop.set_child(Some(&menu));

    let button = gtk::MenuButton::builder()
        .child(&avatar)
        .popover(&pop)
        // The menu button, not the popover, decides where the popover opens.
        .direction(gtk::ArrowType::Right)
        .css_classes(["flat", "account"])
        .tooltip_text("帳戶")
        .halign(gtk::Align::Center)
        .build();

    // Admins see server updates; the dot says one is ready.
    let (s2, u, d, b) = (s.clone(), updates.clone(), dot.clone(), badge.clone());
    ui::spawn(
        move || {
            let admin = s2
                .get::<User>(api::paths::ME, &[])
                .is_ok_and(|u| u.is_admin);
            admin.then(|| {
                s2.get::<ServerUpdateStatus>(api::paths::SERVER_UPDATE_STATUS, &[])
                    .ok()
            })
        },
        move |r| {
            let Some(st) = r else { return };
            u.set_visible(true);
            if let Some(st) = st.filter(|st| st.available && st.ready) {
                b.set_label(&format!("v{}", st.latest));
                b.set_visible(true);
                d.set_visible(true);
            }
        },
    );

    let (p, w, s2, d, b) = (
        pop.clone(),
        win.clone(),
        s.clone(),
        dot.clone(),
        badge.clone(),
    );
    updates.connect_clicked(move |_| {
        p.popdown();
        update_dialog(&w, &s2, d.clone(), b.clone());
    });
    let (p, w) = (pop.clone(), win.clone());
    shortcuts.connect_clicked(move |_| {
        p.popdown();
        shortcuts_dialog().present(Some(&w));
    });
    let (p, w) = (pop.clone(), win.clone());
    about.connect_clicked(move |_| {
        p.popdown();
        let a = adw::AboutDialog::builder()
            .application_name("Neko Cloud")
            .application_icon("cloud.neko.NekoCloud")
            .version(env!("CARGO_PKG_VERSION"))
            .developer_name("Neko Cloud")
            .website("https://github.com/KoukeNeko/neko-cloud")
            .license_type(gtk::License::Custom)
            .build();
        a.present(Some(&w));
    });
    let (p, w, t, s2) = (pop.clone(), win.clone(), toasts.clone(), s.clone());
    logout.connect_clicked(move |_| {
        p.popdown();
        crate::music::player().stop();
        let s3 = s2.clone();
        ui::spawn(
            move || {
                s3.logout();
                api::forget_session(&s3);
            },
            |_| {},
        );
        ui::clear_textures();
        crate::show(&w, &t, None);
    });
    button.upcast()
}

fn shortcuts_dialog() -> adw::ShortcutsDialog {
    let d = adw::ShortcutsDialog::new();
    let section = |title: &str, items: &[(&str, &str)]| {
        let sec = adw::ShortcutsSection::new(Some(title));
        for (name, accel) in items {
            sec.add(adw::ShortcutsItem::new(name, accel));
        }
        sec
    };
    d.add(section(
        "一般",
        &[
            ("相片", "<Control>1"),
            ("音樂", "<Control>2"),
            ("檔案", "<Control>3"),
            ("搜尋", "<Control>f"),
            ("結束", "<Control>q"),
        ],
    ));
    d.add(section(
        "檔案",
        &[
            ("上傳", "<Control>u"),
            ("新資料夾", "<Control><Shift>n"),
            ("上一層", "<Alt>Up"),
            ("移到垃圾桶", "Delete"),
        ],
    ));
    d.add(section(
        "音樂",
        &[
            ("播放／暫停", "<Control>space"),
            ("下一首", "<Control>Right"),
            ("上一首", "<Control>Left"),
            ("全螢幕歌詞", "<Control>l"),
        ],
    ));
    d
}

/// 伺服器更新: the running and latest versions, and the update the Compose updater can apply.
fn update_dialog(win: &adw::ApplicationWindow, s: &Session, dot: gtk::Box, badge: gtk::Label) {
    let body = ui::vbox(6);
    body.set_margin_start(24);
    body.set_margin_end(24);
    body.set_margin_bottom(24);
    let versions = gtk::Label::builder().xalign(0.0).build();
    let status = gtk::Label::builder()
        .label("正在讀取…")
        .xalign(0.0)
        .wrap(true)
        .css_classes(["dim-label"])
        .margin_top(6)
        .build();
    let buttons = ui::hbox(8);
    buttons.set_margin_top(18);
    buttons.set_halign(gtk::Align::End);
    let check = gtk::Button::builder()
        .label("檢查更新")
        .css_classes(["pill"])
        .build();
    let apply = gtk::Button::builder()
        .label("更新伺服器")
        .css_classes(["pill", "suggested-action"])
        .visible(false)
        .build();
    buttons.append(&check);
    buttons.append(&apply);
    body.append(&versions);
    body.append(&status);
    body.append(&buttons);
    let view = adw::ToolbarView::new();
    view.add_top_bar(&adw::HeaderBar::new());
    view.set_content(Some(&body));
    let d = adw::Dialog::builder()
        .title("伺服器更新")
        .content_width(380)
        .child(&view)
        .build();
    let shown: Rc<RefCell<Option<ServerUpdateStatus>>> = Rc::default();

    let render = {
        let (versions, status, apply, check, shown) = (
            versions.clone(),
            status.clone(),
            apply.clone(),
            check.clone(),
            shown.clone(),
        );
        Rc::new(move |r: api::R<ServerUpdateStatus>| {
            check.set_sensitive(true);
            match r {
                Ok(st) => {
                    let busy = matches!(st.state.as_str(), "queued" | "running");
                    status.set_label(&match st.state.as_str() {
                        "queued" => format!("已排程更新至 v{}", st.target),
                        "running" => format!("正在更新至 v{}", st.target),
                        "done" => format!("已完成 v{} 更新", st.target),
                        "failed" => format!("更新至 v{} 失敗，請查看 updater 日誌。", st.target),
                        _ if !st.ready => "Compose 更新服務尚未啟用。".into(),
                        _ if st.available => format!("有可用更新 v{}", st.latest),
                        _ => "沒有可直接套用的穩定版更新。".into(),
                    });
                    let latest = if st.latest.is_empty() {
                        "—"
                    } else {
                        st.latest.as_str()
                    };
                    versions.set_label(&format!("目前版本 {}\n最新穩定版 {latest}", st.current));
                    apply.set_visible(st.ready && st.available && !busy);
                    *shown.borrow_mut() = Some(st);
                }
                // While the server restarts it cannot answer; that is the update going ahead.
                Err(e) => status.set_label(
                    if shown.borrow().as_ref().is_some_and(|s| s.state == "queued") {
                        "正在等待伺服器重新啟動…"
                    } else {
                        &e
                    },
                ),
            }
        })
    };
    let fetch = {
        let (s, render, d) = (s.clone(), render.clone(), d.downgrade());
        Rc::new(move |check: bool, delay: bool| {
            let (s, render, d) = (s.clone(), render.clone(), d.clone());
            ui::spawn(
                move || {
                    if delay {
                        std::thread::sleep(Duration::from_secs(3));
                    }
                    let q: &[(&str, &str)] = if check { &[("check", "1")] } else { &[] };
                    s.get::<ServerUpdateStatus>(api::paths::SERVER_UPDATE_STATUS, q)
                },
                move |r| {
                    if d.upgrade().is_some() {
                        render(r)
                    }
                },
            );
        })
    };
    fetch(false, false);
    let f = fetch.clone();
    check.connect_clicked(move |b| {
        b.set_sensitive(false);
        f(true, false);
    });
    let (f, s2, status2) = (fetch.clone(), s.clone(), status.clone());
    apply.connect_clicked(move |b| {
        let Some(st) = shown.borrow().clone() else {
            return;
        };
        b.set_visible(false);
        status2.set_label("更新期間，Neko Cloud 與 ML 服務可能暫時無法連線。");
        dot.set_visible(false);
        badge.set_visible(false);
        let (s3, f, status3) = (s2.clone(), f.clone(), status2.clone());
        let target = st.latest.clone();
        ui::spawn(
            move || {
                s3.send(
                    "POST",
                    api::paths::SERVER_UPDATE_APPLY,
                    &[],
                    Some(serde_json::json!({ "target": target, "scope": "" })),
                )
            },
            move |r| match r {
                Ok(()) => f(false, true),
                Err(e) => status3.set_label(&e),
            },
        );
    });
    d.present(Some(win));
}
