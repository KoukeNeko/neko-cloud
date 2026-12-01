//! Sign-in: server, account and password, or a pairing link from the web app (design frame 05).

use crate::api::{self, PairOutcome, Session};
use crate::ui;
use adw::prelude::*;
use gtk::{gdk, gdk_pixbuf, gio, glib};
use std::rc::Rc;
use std::time::{Duration, Instant};

const ICON: &[u8] = include_bytes!("../data/cloud.neko.NekoCloud.svg");

pub fn logo(size: i32) -> gtk::Image {
    let stream = gio::MemoryInputStream::from_bytes(&glib::Bytes::from_static(ICON));
    let img = gtk::Image::new();
    if let Ok(pb) = gdk_pixbuf::Pixbuf::from_stream_at_scale(
        &stream,
        size * 2,
        size * 2,
        true,
        gio::Cancellable::NONE,
    ) {
        #[allow(deprecated)] // the pixbuf is only a decode step for the bundled SVG
        img.set_paintable(Some(&gdk::Texture::for_pixbuf(&pb)));
    }
    img.set_pixel_size(size);
    img
}

pub fn build(win: &adw::ApplicationWindow, toasts: &adw::ToastOverlay) -> gtk::Widget {
    let page = ui::vbox(0);
    page.add_css_class("login");
    let header = adw::HeaderBar::builder().show_title(false).build();
    header.add_css_class("flat");
    let view = adw::ToolbarView::new();
    view.add_top_bar(&header);

    let col = ui::vbox(0);
    col.set_valign(gtk::Align::Center);
    col.append(&logo(104));
    let title = gtk::Label::builder()
        .label("Neko Cloud")
        .css_classes(["title-1"])
        .margin_top(18)
        .build();
    col.append(&title);
    let sub = gtk::Label::builder()
        .label("連線到 NAS，管理檔案、備份這台電腦。")
        .css_classes(["dim-label"])
        .margin_top(6)
        .wrap(true)
        .justify(gtk::Justification::Center)
        .build();
    col.append(&sub);

    let stack = gtk::Stack::builder()
        .transition_type(gtk::StackTransitionType::Crossfade)
        .vhomogeneous(false)
        .margin_top(28)
        .build();
    col.append(&stack);

    // Account and password.
    let creds = ui::vbox(0);
    let list = gtk::ListBox::builder()
        .selection_mode(gtk::SelectionMode::None)
        .css_classes(["boxed-list"])
        .build();
    let server = adw::EntryRow::builder()
        .title("伺服器位址")
        .text(
            api::load_settings()
                .last_server
                .trim_start_matches("http://"),
        )
        .build();
    server.set_input_purpose(gtk::InputPurpose::Url);
    let user = adw::EntryRow::builder().title("帳號").build();
    let pass = adw::PasswordEntryRow::builder().title("密碼").build();
    list.append(&server);
    list.append(&user);
    list.append(&pass);
    creds.append(&list);
    let error = gtk::Label::builder()
        .css_classes(["error"])
        .wrap(true)
        .visible(false)
        .margin_top(12)
        .build();
    creds.append(&error);
    let go = gtk::Button::builder()
        .label("登入")
        .css_classes(["pill", "suggested-action"])
        .halign(gtk::Align::Center)
        .margin_top(28)
        .build();
    creds.append(&go);
    let to_pair = gtk::Button::builder()
        .label("改用網頁配對連結登入")
        .css_classes(["flat", "link-button"])
        .halign(gtk::Align::Center)
        .margin_top(8)
        .build();
    creds.append(&to_pair);
    stack.add_named(&creds, Some("creds"));

    // Pairing link.
    let pair = ui::vbox(0);
    let plist = gtk::ListBox::builder()
        .selection_mode(gtk::SelectionMode::None)
        .css_classes(["boxed-list"])
        .build();
    let link = adw::EntryRow::builder().title("配對連結").build();
    plist.append(&link);
    pair.append(&plist);
    let perror = gtk::Label::builder()
        .css_classes(["error"])
        .wrap(true)
        .visible(false)
        .margin_top(12)
        .build();
    pair.append(&perror);
    let pgo = gtk::Button::builder()
        .label("連線")
        .css_classes(["pill", "suggested-action"])
        .halign(gtk::Align::Center)
        .margin_top(28)
        .build();
    pair.append(&pgo);
    let to_creds = gtk::Button::builder()
        .label("改用帳號密碼登入")
        .css_classes(["flat", "link-button"])
        .halign(gtk::Align::Center)
        .margin_top(8)
        .build();
    pair.append(&to_creds);
    stack.add_named(&pair, Some("pair"));

    // Waiting for the web app to approve the pairing.
    let wait = ui::vbox(8);
    wait.append(
        &gtk::Label::builder()
            .label("等待網頁核准")
            .css_classes(["title-4"])
            .build(),
    );
    let code = gtk::Label::builder()
        .css_classes(["verify-code"])
        .selectable(true)
        .build();
    wait.append(&code);
    wait.append(
        &gtk::Label::builder()
            .label("在網頁上核對這組號碼後按「核准」。")
            .css_classes(["dim-label"])
            .wrap(true)
            .justify(gtk::Justification::Center)
            .build(),
    );
    let cancel = gtk::Button::builder()
        .label("取消")
        .css_classes(["pill"])
        .halign(gtk::Align::Center)
        .margin_top(20)
        .build();
    wait.append(&cancel);
    stack.add_named(&wait, Some("wait"));

    let clamp = adw::Clamp::builder()
        .maximum_size(380)
        .child(&col)
        .margin_start(16)
        .margin_end(16)
        .margin_bottom(32)
        .build();
    let scroll = gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::Never)
        .child(&clamp)
        .vexpand(true)
        .build();
    view.set_content(Some(&scroll));
    page.append(&view);
    view.set_vexpand(true);

    let s = stack.clone();
    to_pair.connect_clicked(move |_| s.set_visible_child_name("pair"));
    let s = stack.clone();
    to_creds.connect_clicked(move |_| s.set_visible_child_name("creds"));

    // A newer pairing attempt (or 取消) makes an older poll loop stop.
    let attempt = Rc::new(std::cell::Cell::new(0u32));

    let done = {
        let (win, toasts) = (win.clone(), toasts.clone());
        Rc::new(move |s: Session| {
            // The keyring can take seconds to unlock or time out; keep the window responsive.
            let (saved, t) = (s.clone(), toasts.clone());
            ui::spawn(
                move || api::save_session(&saved),
                move |r| {
                    if let Err(e) = r {
                        ui::toast(&t, &format!("{e}。下次開啟需要重新登入。"));
                    }
                },
            );
            crate::show(&win, &toasts, Some(s));
        })
    };

    let submit = {
        let (server, user, pass, error, go, done) = (
            server.clone(),
            user.clone(),
            pass.clone(),
            error.clone(),
            go.clone(),
            done.clone(),
        );
        move || {
            let (srv, u, p) = (
                server.text().trim().to_string(),
                user.text().trim().to_string(),
                pass.text().to_string(),
            );
            if srv.is_empty() || u.is_empty() || p.is_empty() {
                error.set_label("請填寫伺服器位址、帳號與密碼。");
                error.set_visible(true);
                return;
            }
            go.set_sensitive(false);
            error.set_visible(false);
            let (error, go, done) = (error.clone(), go.clone(), done.clone());
            ui::spawn(
                move || api::login(&srv, &u, &p),
                move |r| {
                    go.set_sensitive(true);
                    match r {
                        Ok(s) => done(s),
                        Err(e) => {
                            error.set_label(&e);
                            error.set_visible(true);
                        }
                    }
                },
            );
        }
    };
    let submit = Rc::new(submit);
    let f = submit.clone();
    go.connect_clicked(move |_| f());
    for row in [
        server.upcast_ref::<adw::EntryRow>(),
        user.upcast_ref(),
        pass.upcast_ref(),
    ] {
        let f = submit.clone();
        row.connect_entry_activated(move |_| f());
    }

    let pair_submit = {
        let (link, perror, pgo, stack, code, done, attempt) = (
            link.clone(),
            perror.clone(),
            pgo.clone(),
            stack.clone(),
            code.clone(),
            done.clone(),
            attempt.clone(),
        );
        Rc::new(move || {
            let uri = link.text().trim().to_string();
            if uri.is_empty() {
                return;
            }
            pgo.set_sensitive(false);
            perror.set_visible(false);
            attempt.set(attempt.get() + 1);
            let mine = attempt.get();
            let (perror, pgo, stack, code, done, attempt) = (
                perror.clone(),
                pgo.clone(),
                stack.clone(),
                code.clone(),
                done.clone(),
                attempt.clone(),
            );
            ui::spawn(
                move || api::claim_pair_uri(&uri),
                move |r| {
                    pgo.set_sensitive(true);
                    match r {
                        Ok(PairOutcome::Approved(s)) => done(s),
                        Ok(PairOutcome::Pending {
                            base,
                            id,
                            verify_code,
                            poll_token,
                            wan,
                            lan,
                        }) => {
                            code.set_label(&verify_code);
                            stack.set_visible_child_name("wait");
                            poll(
                                base,
                                id,
                                poll_token,
                                wan,
                                lan,
                                Instant::now(),
                                mine,
                                attempt,
                                stack,
                                perror,
                                done,
                            );
                        }
                        Err(e) => {
                            perror.set_label(&e);
                            perror.set_visible(true);
                        }
                    }
                },
            );
        })
    };
    let f = pair_submit.clone();
    pgo.connect_clicked(move |_| f());
    let f = pair_submit.clone();
    link.connect_entry_activated(move |_| f());
    let (s, a) = (stack.clone(), attempt.clone());
    cancel.connect_clicked(move |_| {
        a.set(a.get() + 1);
        s.set_visible_child_name("pair");
    });

    page.upcast()
}

/// Asks every two seconds whether the web app approved the pairing, for up to five minutes.
#[allow(clippy::too_many_arguments)]
fn poll(
    base: String,
    id: String,
    tok: String,
    wan: String,
    lan: String,
    started: Instant,
    mine: u32,
    attempt: Rc<std::cell::Cell<u32>>,
    stack: gtk::Stack,
    perror: gtk::Label,
    done: Rc<dyn Fn(Session)>,
) {
    glib::timeout_add_local_once(Duration::from_secs(2), move || {
        if attempt.get() != mine {
            return; // cancelled or replaced
        }
        let fail = |stack: &gtk::Stack, perror: &gtk::Label, e: String| {
            perror.set_label(&e);
            perror.set_visible(true);
            stack.set_visible_child_name("pair");
        };
        if started.elapsed() > Duration::from_secs(300) {
            return fail(
                &stack,
                &perror,
                "等待網頁核准逾時，請重新產生配對連結。".into(),
            );
        }
        let (b, i, t, w, l) = (
            base.clone(),
            id.clone(),
            tok.clone(),
            wan.clone(),
            lan.clone(),
        );
        ui::spawn(
            move || api::poll_pair(&b, &i, &t, &w, &l),
            move |r| {
                if attempt.get() != mine {
                    return;
                }
                match r {
                    Ok(PairOutcome::Approved(s)) => done(s),
                    Ok(PairOutcome::Pending { .. }) => poll(
                        base, id, tok, wan, lan, started, mine, attempt, stack, perror, done,
                    ),
                    Err(e) => fail(&stack, &perror, e),
                }
            },
        );
    });
}
