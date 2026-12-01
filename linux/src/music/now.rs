//! The player: the capsule floating over the page (transport, the song, 歌詞, 待播清單, 訊號路徑,
//! output and volume), the 正在播放 / 歌詞 / 待播清單 column beside the page, and full-screen lyrics.

use super::model::*;
use super::player::{Player, Repeat};
use super::table::{self, RowCtx};
use super::{M, Pane, Route, player};
use crate::api;
use crate::ui;
use adw::prelude::*;
use gtk::{gdk, glib};
use std::cell::{Cell, RefCell};
use std::rc::Rc;

thread_local! {
    /// 全螢幕歌詞 shows translations; saved, on at first as on the Mac.
    static TRANSLATE: Cell<bool> = Cell::new(api::load_settings().lyric_translation.unwrap_or(true));
    /// 日文讀音 above each line; saved, off at first as on the Mac.
    static READING: Cell<Reading> = Cell::new(Reading::from_key(&api::load_settings().lyric_reading));
}

fn clock(sec: f64) -> String {
    api::fmt_duration(Some((sec.max(0.0) * 1000.0) as u64))
}

/// A thin line that seeks where it is clicked or dragged.
fn progress(class: &str) -> gtk::Scale {
    let s = gtk::Scale::with_range(gtk::Orientation::Horizontal, 0.0, 1.0, 0.001);
    s.set_draw_value(false);
    s.add_css_class("progress-line");
    s.add_css_class(class);
    s.set_hexpand(true);
    s.update_property(&[gtk::accessible::Property::Label("播放進度")]);
    s.connect_change_value(|_, _, v| {
        let p = player();
        let d = p.st.borrow().duration;
        p.seek(v.clamp(0.0, 1.0) * d);
        glib::Propagation::Proceed
    });
    let weak = s.downgrade();
    player().tick.add(move || {
        let Some(s) = weak.upgrade() else {
            return false;
        };
        let p = player();
        let st = p.st.borrow();
        s.set_value(if st.duration > 0.0 {
            (st.elapsed / st.duration).clamp(0.0, 1.0)
        } else {
            0.0
        });
        true
    });
    s
}

fn control(icon: &str, tooltip: &str) -> gtk::Button {
    let b = ui::icon_button(icon, tooltip);
    b.add_css_class("capsule-btn");
    b.set_valign(gtk::Align::Center);
    b
}

fn set_on(w: &impl IsA<gtk::Widget>, on: bool) {
    if on {
        w.add_css_class("on")
    } else {
        w.remove_css_class("on")
    }
}

// ---- capsule ----

pub fn capsule(m: &M) -> gtk::Widget {
    let bar = ui::hbox(2);
    bar.add_css_class("capsule");
    bar.set_valign(gtk::Align::End);
    bar.set_visible(false);

    let shuffle = control("media-playlist-shuffle-symbolic", "隨機播放");
    let prev = control("media-skip-backward-symbolic", "上一首");
    let play = control("media-playback-start-symbolic", "播放");
    play.add_css_class("capsule-play");
    let next = control("media-skip-forward-symbolic", "下一首");
    let repeat = control("media-playlist-repeat-symbolic", "重複播放");
    shuffle.add_css_class("mode");
    repeat.add_css_class("mode");
    for b in [&shuffle, &prev, &play, &next, &repeat] {
        bar.append(b);
    }

    // The song: the cover opens 正在播放, the title the signal path. It takes all the room the
    // buttons leave, so the progress bar is the capsule's widest part.
    // 42 of the capsule's 54px, as the Mac's: the progress bar runs along its bottom.
    let display = ui::hbox(10);
    display.add_css_class("capsule-display");
    display.set_hexpand(true);
    display.set_height_request(42);
    display.set_valign(gtk::Align::Center);
    let cover = gtk::Button::builder()
        .valign(gtk::Align::Center)
        .css_classes(["flat", "capsule-cover"])
        .tooltip_text("正在播放")
        .build();
    let (art, pic) = ui::art(34, "track-art", "folder-music-symbolic");
    cover.set_child(Some(&art));
    display.append(&cover);
    let texts = ui::vbox(0);
    texts.set_hexpand(true);
    let title_line = ui::hbox(4);
    let title = ui::label("", &["capsule-title"]);
    let fav = gtk::Image::from_icon_name("nc-heart-filled-symbolic");
    fav.add_css_class("accent");
    fav.add_css_class("mini-heart");
    title_line.append(&title);
    title_line.append(&fav);
    let sub = ui::label("", &["dim-label", "capsule-sub"]);
    let title_btn = gtk::MenuButton::builder()
        .valign(gtk::Align::Center)
        .css_classes(["flat", "capsule-title-btn"])
        .tooltip_text("訊號路徑與音質")
        .build();
    let tb = ui::vbox(0);
    tb.append(&title_line);
    tb.append(&sub);
    title_btn.set_child(Some(&tb));
    title_btn.set_vexpand(true);
    texts.append(&title_btn);
    texts.append(&progress("capsule-progress"));
    display.append(&texts);
    bar.append(&display);
    bar.append(
        &gtk::Separator::builder()
            .orientation(gtk::Orientation::Vertical)
            .margin_top(16)
            .margin_bottom(16)
            .margin_start(4)
            .margin_end(4)
            .build(),
    );

    let lyrics = control("nc-lyrics-symbolic", "歌詞");
    let queue = control("view-list-bullet-symbolic", "待播清單");
    let signal = gtk::MenuButton::builder()
        .valign(gtk::Align::Center)
        .icon_name("nc-sliders-symbolic")
        .tooltip_text("訊號路徑與音質")
        .css_classes(["flat", "capsule-btn"])
        .build();
    let output = gtk::MenuButton::builder()
        .valign(gtk::Align::Center)
        .icon_name("nc-cast-symbolic")
        .tooltip_text("輸出裝置")
        .css_classes(["flat", "capsule-btn"])
        .build();
    let volume = gtk::MenuButton::builder()
        .valign(gtk::Align::Center)
        .icon_name("audio-volume-high-symbolic")
        .tooltip_text("音量")
        .css_classes(["flat", "capsule-btn"])
        .build();
    for w in [
        lyrics.upcast_ref::<gtk::Widget>(),
        queue.upcast_ref(),
        signal.upcast_ref(),
        output.upcast_ref(),
        volume.upcast_ref(),
    ] {
        bar.append(w);
    }

    // Popovers are filled when they open, so they show the state of that moment.
    let signal_pop = gtk::Popover::new();
    signal.set_popover(Some(&signal_pop));
    signal_pop.connect_show(|p| p.set_child(Some(&signal_path())));
    let title_pop = gtk::Popover::new();
    title_btn.set_popover(Some(&title_pop));
    title_pop.connect_show(|p| p.set_child(Some(&signal_path())));
    let out_pop = gtk::Popover::new();
    output.set_popover(Some(&out_pop));
    out_pop.connect_show(|p| p.set_child(Some(&outputs(p))));
    let vol = gtk::Scale::with_range(gtk::Orientation::Horizontal, 0.0, 1.0, 0.01);
    vol.set_draw_value(false);
    vol.set_size_request(160, -1);
    vol.set_value(player().st.borrow().volume);
    vol.update_property(&[gtk::accessible::Property::Label("音量")]);
    let vb = volume.clone();
    vol.connect_value_changed(move |s| {
        player().set_volume(s.value());
        vb.set_icon_name(if s.value() == 0.0 {
            "audio-volume-muted-symbolic"
        } else {
            "audio-volume-high-symbolic"
        });
    });
    volume.set_popover(Some(&gtk::Popover::builder().child(&vol).build()));

    shuffle.connect_clicked(|_| {
        let p = player();
        let on = !p.st.borrow().shuffle;
        p.set_shuffle(on);
    });
    prev.connect_clicked(|_| player().previous());
    play.connect_clicked(|_| player().toggle());
    next.connect_clicked(|_| player().next());
    repeat.connect_clicked(|_| player().cycle_repeat());
    let m2 = m.clone();
    cover.connect_clicked(move |_| m2.toggle_pane(Pane::NowPlaying));
    let m2 = m.clone();
    lyrics.connect_clicked(move |_| m2.toggle_pane(Pane::Lyrics));
    let m2 = m.clone();
    queue.connect_clicked(move |_| m2.toggle_pane(Pane::Queue));

    let update = {
        let (m, bar, shuffle, play, repeat, pic, title, fav, sub, lyrics, queue, signal) = (
            m.clone(),
            bar.clone(),
            shuffle.clone(),
            play.clone(),
            repeat.clone(),
            pic.clone(),
            title.clone(),
            fav.clone(),
            sub.clone(),
            lyrics.clone(),
            queue.clone(),
            signal.clone(),
        );
        let shown = RefCell::new(String::new());
        Rc::new(move || {
            let p = player();
            let st = p.st.borrow();
            let Some(t) = st.current().cloned() else {
                bar.set_visible(false);
                return;
            };
            bar.set_visible(true);
            set_on(&shuffle, st.shuffle);
            set_on(&repeat, st.repeat != Repeat::Off);
            repeat.set_icon_name(if st.repeat == Repeat::One {
                "media-playlist-repeat-song-symbolic"
            } else {
                "media-playlist-repeat-symbolic"
            });
            play.set_icon_name(if st.playing {
                "media-playback-pause-symbolic"
            } else {
                "media-playback-start-symbolic"
            });
            play.set_tooltip_text(Some(if st.playing { "暫停" } else { "播放" }));
            title.set_label(&t.title);
            fav.set_visible(st.favs.contains(&t.id));
            sub.set_label(&if t.album.is_empty() {
                t.artist.clone()
            } else {
                format!("{} — {}", t.artist, t.album)
            });
            set_on(
                &signal,
                st.rate != 1.0 || st.has_sleep() || st.ab.0.is_some(),
            );
            set_on(&lyrics, m.pane() == Some(Pane::Lyrics));
            set_on(&queue, m.pane() == Some(Pane::Queue));
            if *shown.borrow() != t.id {
                *shown.borrow_mut() = t.id.clone();
                pic.set_paintable(None::<&gdk::Paintable>);
                if let Some(c) = t.cover_id() {
                    ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 68);
                }
            }
        })
    };
    update();
    let u = update.clone();
    player().changed.watch(&bar, move |_| u());
    let u = update.clone();
    m.layout.watch(&bar, move |_| u());
    bar.upcast()
}

/// 訊號路徑與音質: the file, how it is played, where it goes, and the listening tools.
fn signal_path() -> gtk::Widget {
    let p = player();
    let st = p.st.borrow();
    let Some(t) = st.current().cloned() else {
        return gtk::Box::new(gtk::Orientation::Vertical, 0).upcast();
    };
    let col = ui::vbox(12);
    col.add_css_class("signal-path");
    col.append(&ui::label("訊號路徑與音質", &["title-4"]));

    let path = adw::PreferencesGroup::new();
    let spec = detailed_spec(&t);
    let row = |title: &str, detail: &str, icon: &str, tint: &str| {
        let r = adw::ActionRow::builder()
            .title(title)
            .subtitle(detail)
            .build();
        let i = gtk::Image::builder()
            .icon_name(icon)
            .css_classes(["path-icon", tint])
            .valign(gtk::Align::Center)
            .build();
        r.add_prefix(&i);
        r
    };
    path.add(&row(
        "來源檔案",
        if spec.is_empty() {
            "音訊檔案"
        } else {
            &spec
        },
        "folder-music-symbolic",
        "tint-pink",
    ));
    path.add(&row(
        "解碼",
        st.quality(&t).title(),
        "nc-waveform-symbolic",
        "tint-indigo",
    ));
    path.add(&row(
        "輸出裝置",
        st.output.as_deref().unwrap_or("系統預設輸出"),
        "audio-speakers-symbolic",
        "tint-green",
    ));
    col.append(&path);

    let tools = adw::PreferencesGroup::new();
    let gapless = adw::SwitchRow::builder()
        .title("無縫播放（Gapless）")
        .subtitle("預先載入下一首歌曲，讓現場錄音與古典樂章無間隙銜接。")
        .active(st.gapless)
        .build();
    gapless.connect_active_notify(|r| player().set_gapless(r.is_active()));
    tools.add(&gapless);
    let match_rate = adw::SwitchRow::builder()
        .title("對齊外接 DAC 取樣率")
        .active(st.match_rate)
        .build();
    match_rate.connect_active_notify(|r| player().set_match_rate(r.is_active()));
    tools.add(&match_rate);
    let rates = [0.75, 1.0, 1.25, 1.5];
    let speed = adw::ComboRow::builder()
        .title("播放速度")
        .model(&gtk::StringList::new(&["0.75x", "1.0x", "1.25x", "1.5x"]))
        .build();
    speed.set_selected(rates.iter().position(|r| *r == st.rate).unwrap_or(1) as u32);
    speed.connect_selected_notify(move |r| player().set_rate(rates[r.selected() as usize]));
    tools.add(&speed);
    let sleep_state = if st.sleep_after {
        "播完這首停止".to_string()
    } else if let Some(end) = st.sleep_end {
        format!(
            "剩餘 {}",
            clock(
                end.saturating_duration_since(std::time::Instant::now())
                    .as_secs_f64()
            )
        )
    } else {
        "關閉".to_string()
    };
    let sleep = adw::ActionRow::builder().title("睡眠定時器").build();
    let menu = gtk::gio::Menu::new();
    menu.append(Some("播完這首停止"), Some("sleep.track"));
    for m in [15, 30, 60] {
        menu.append(Some(&format!("{m} 分鐘")), Some(&format!("sleep.min({m})")));
    }
    if st.has_sleep() {
        menu.append(Some("關閉定時器"), Some("sleep.off"));
    }
    let sleep_btn = gtk::MenuButton::builder()
        .label(&sleep_state)
        .menu_model(&menu)
        .valign(gtk::Align::Center)
        .build();
    sleep.add_suffix(&sleep_btn);
    let group = gtk::gio::SimpleActionGroup::new();
    let a = gtk::gio::SimpleAction::new("track", None);
    a.connect_activate(|_, _| player().set_sleep_after_track());
    group.add_action(&a);
    let a = gtk::gio::SimpleAction::new("min", Some(glib::VariantTy::INT32));
    a.connect_activate(|_, v| {
        if let Some(m) = v.and_then(|v| v.get::<i32>()) {
            player().set_sleep_minutes(m as u64);
        }
    });
    group.add_action(&a);
    let a = gtk::gio::SimpleAction::new("off", None);
    a.connect_activate(|_, _| player().clear_sleep());
    group.add_action(&a);
    col.insert_action_group("sleep", Some(&group));
    tools.add(&sleep);
    col.append(&tools);

    // One card, as the design's: the loop and its state on a row, then a row per set of buttons.
    let ab = adw::PreferencesGroup::new();
    let ab_row = adw::ActionRow::builder().title("A-B 段落循環").build();
    if let Some(a) = st.ab.0 {
        let state = match st.ab.1 {
            Some(b) => format!("{} → {}", clock(a), clock(b)),
            None => format!("起點 {}", clock(a)),
        };
        ab_row.add_suffix(&ui::label(&state, &["dim-label", "numeric"]));
    }
    ab.add(&ab_row);
    let buttons = ui::hbox(6);
    let set_a = gtk::Button::with_label(if st.ab.0.is_none() {
        "設定起點 A"
    } else {
        "重設 A"
    });
    let set_b = gtk::Button::builder()
        .label(if st.ab.1.is_none() {
            "設定終點 B"
        } else {
            "重設 B"
        })
        .sensitive(st.ab.0.is_some())
        .build();
    buttons.append(&set_a);
    buttons.append(&set_b);
    if st.ab.0.is_some() || st.ab.1.is_some() {
        let clear = gtk::Button::with_label("取消 A-B 循環");
        clear.connect_clicked(|b| {
            player().clear_loop();
            refill(b);
        });
        buttons.append(&clear);
    }
    set_a.connect_clicked(|b| {
        player().set_loop_a();
        refill(b);
    });
    set_b.connect_clicked(|b| {
        player().set_loop_b();
        refill(b);
    });
    let nudges = ui::hbox(6);
    let back5 = ui::content_button("media-seek-backward-symbolic", "-5 秒");
    let fwd5 = ui::content_button("media-seek-forward-symbolic", "+5 秒");
    back5.connect_clicked(|_| player().nudge(-5.0));
    fwd5.connect_clicked(|_| player().nudge(5.0));
    nudges.append(&back5);
    nudges.append(&fwd5);
    for set in [&buttons, &nudges] {
        set.add_css_class("ab-buttons");
        ab.add(
            &adw::PreferencesRow::builder()
                .activatable(false)
                .child(set)
                .build(),
        );
    }
    col.append(&ab);
    // As wide as the design's popover; longer subtitles wrap instead of widening it.
    adw::Clamp::builder()
        .maximum_size(340)
        .tightening_threshold(340)
        .child(&col)
        .build()
        .upcast()
}

/// Redraws the signal path popover around `w` after an A-B change.
fn refill(w: &gtk::Button) {
    if let Some(p) = w
        .ancestor(gtk::Popover::static_type())
        .and_downcast::<gtk::Popover>()
    {
        p.set_child(Some(&signal_path()));
    }
}

/// 輸出裝置: the system default, or any sound output GStreamer can see.
fn outputs(pop: &gtk::Popover) -> gtk::Widget {
    let col = ui::vbox(2);
    col.add_css_class("outputs");
    col.append(&ui::label("輸出裝置", &["heading"]));
    let chosen = player().st.borrow().output.clone();
    let def = gtk::CheckButton::builder()
        .label("系統預設輸出")
        .active(chosen.is_none())
        .build();
    col.append(&def);
    let p2 = pop.clone();
    def.connect_toggled(move |c| {
        if c.is_active() {
            player().set_output(None);
            p2.popdown();
        }
    });
    for (dev, name, bt) in Player::outputs() {
        let c = gtk::CheckButton::builder()
            .label(&name)
            .group(&def)
            .active(chosen.as_deref() == Some(name.as_str()))
            .build();
        let p2 = pop.clone();
        c.connect_toggled(move |c| {
            if c.is_active() {
                player().set_output(Some((&dev, &name, bt)));
                p2.popdown();
            }
        });
        col.append(&c);
    }
    col.upcast()
}

// ---- panes ----

pub fn pane(m: &M, kind: Pane) -> gtk::Widget {
    let (title, body) = match kind {
        Pane::NowPlaying => {
            let t = ui::label("", &["heading"]);
            let set = |l: &gtk::Label| {
                l.set_label(player().st.borrow().source.as_deref().unwrap_or("正在播放"))
            };
            set(&t);
            player().changed.watch(&t, set);
            (t, now_playing(m))
        }
        Pane::Lyrics => return lyrics_pane(m),
        Pane::Queue => (ui::label("待播清單", &["heading"]), queue(m)),
    };
    let v = adw::ToolbarView::new();
    v.add_top_bar(&pane_bar(Some(&title)));
    v.set_content(Some(&body));
    v.upcast()
}

/// The column's header bar. The column sits in the window's corner, so this bar carries the
/// window buttons; the column itself closes from the capsule or, when it floats, a click outside.
fn pane_bar(title: Option<&gtk::Label>) -> adw::HeaderBar {
    let h = adw::HeaderBar::builder().show_title(false).build();
    if let Some(t) = title {
        h.pack_start(t);
    }
    h
}

/// Rebuilds `fill` into `holder` whenever the player changes, while `holder` is shown.
fn live(holder: &adw::Bin, fill: impl Fn() -> gtk::Widget + 'static) {
    holder.set_child(Some(&fill()));
    player()
        .changed
        .watch(holder, move |h| h.set_child(Some(&fill())));
}

fn now_playing(m: &M) -> gtk::Widget {
    let holder = adw::Bin::new();
    let m2 = m.clone();
    live(&holder, move || now_playing_body(&m2));
    holder.upcast()
}

fn now_playing_body(m: &M) -> gtk::Widget {
    let p = player();
    let st = p.st.borrow();
    let Some(t) = st.current().cloned() else {
        return adw::StatusPage::builder()
            .icon_name("folder-music-symbolic")
            .title("沒有播放中的歌曲")
            .build()
            .upcast();
    };
    let fav = st.favs.contains(&t.id);
    drop(st);
    p.load_lyric_versions();
    let col = ui::vbox(0);
    col.add_css_class("pane");
    let (holder, pic) = ui::art(0, "cover-large", "folder-music-symbolic");
    if let Some(c) = t.cover_id() {
        ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 900);
    }
    col.append(&ui::square(&holder));
    let line = ui::hbox(8);
    line.add_css_class("np-title-line");
    let texts = ui::vbox(2);
    texts.set_hexpand(true);
    texts.append(
        &gtk::Label::builder()
            .label(&t.title)
            .xalign(0.0)
            .wrap(true)
            .lines(2)
            .ellipsize(gtk::pango::EllipsizeMode::End)
            .css_classes(["title-2"])
            .build(),
    );
    texts.append(&ui::label(&t.artist, &["dim-label"]));
    line.append(&texts);
    let heart = gtk::Button::builder()
        .icon_name(if fav {
            "nc-heart-filled-symbolic"
        } else {
            "nc-heart-symbolic"
        })
        .tooltip_text(if fav {
            "取消喜好項目"
        } else {
            "加入喜好項目"
        })
        .css_classes(["flat", "circular", "heart", "big-heart"])
        .valign(gtk::Align::Center)
        .build();
    if fav {
        heart.add_css_class("pinned");
    }
    let id = t.id.clone();
    heart.connect_clicked(move |_| player().toggle_fav(&id));
    line.append(&heart);
    col.append(&line);
    let spec = detailed_spec(&t);
    if !spec.is_empty() {
        col.append(
            &gtk::Label::builder()
                .label(&spec)
                .halign(gtk::Align::Start)
                .css_classes(["spec-chip"])
                .build(),
        );
    }
    if let Some(card) = lyric_preview(m) {
        col.append(&card);
    }
    if !t.artist_id.is_empty() {
        let aid = t.artist_id.clone();
        m.fetch(
            &format!("artist:{aid}"),
            move |s| s.get::<ArtistDetail>(&api::paths::music_artist(&aid), &[]),
            |c, d| {
                c.artist_details.insert(d.artist.id.clone(), d);
            },
        );
        if let Some(a) = m
            .cache
            .borrow()
            .artist_details
            .get(&t.artist_id)
            .map(|d| d.artist.clone())
        {
            col.append(&artist_card(m, &a));
        }
    }
    gtk::ScrolledWindow::builder()
        .child(&col)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .vexpand(true)
        .build()
        .upcast()
}

/// 歌詞 in 正在播放: six lines around the one being sung.
fn lyric_preview(m: &M) -> Option<gtk::Widget> {
    let lyrics = player().st.borrow().lyrics().cloned()?;
    if lyrics.lines.is_empty() {
        return None;
    }
    let card = ui::vbox(8);
    card.add_css_class("pane-card");
    let head = ui::hbox(0);
    let t = ui::label("歌詞", &["heading"]);
    t.set_hexpand(true);
    head.append(&t);
    let all = gtk::Button::builder()
        .label("顯示全部")
        .css_classes(["flat", "dim-label", "more-link"])
        .build();
    let m2 = m.clone();
    all.connect_clicked(move |_| m2.set_pane(Some(Pane::Lyrics)));
    head.append(&all);
    card.append(&head);
    let lines = ui::vbox(2);
    card.append(&lines);
    let draw = {
        let lines = lines.clone();
        let shown = Cell::new(usize::MAX);
        move || {
            let cur = lyrics.current(player().st.borrow().elapsed);
            let i = cur.unwrap_or(0);
            if shown.get() == i && lines.first_child().is_some() {
                return;
            }
            shown.set(i);
            ui::clear(&lines);
            let from = i
                .saturating_sub(1)
                .min(lyrics.lines.len().saturating_sub(6));
            for (k, l) in lyrics.lines.iter().enumerate().skip(from).take(6) {
                let b = ui::vbox(0);
                b.append(
                    &gtk::Label::builder()
                        .label(if l.text.is_empty() { "♪" } else { &l.text })
                        .xalign(0.0)
                        .wrap(true)
                        .css_classes(["preview-line"])
                        .build(),
                );
                if !l.translation.is_empty() {
                    b.append(
                        &gtk::Label::builder()
                            .label(&l.translation)
                            .xalign(0.0)
                            .wrap(true)
                            .css_classes(["caption"])
                            .build(),
                    );
                }
                if Some(k) != cur {
                    b.add_css_class("dim-line");
                }
                lines.append(&b);
            }
        }
    };
    draw();
    player().tick.watch(&card, move |_| draw());
    Some(card.upcast())
}

/// 關於演出者: the playing song's artist, with the way to their page.
fn artist_card(m: &M, a: &Artist) -> gtk::Widget {
    let card = ui::vbox(0);
    card.add_css_class("pane-card");
    card.add_css_class("artist-card");
    let o = gtk::Overlay::builder()
        .height_request(150)
        .overflow(gtk::Overflow::Hidden)
        .build();
    let pic = gtk::Picture::builder()
        .content_fit(gtk::ContentFit::Cover)
        .can_shrink(true)
        .build();
    if let Some(c) = &a.cover_id {
        ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 700);
    }
    o.set_child(Some(&pic));
    o.add_overlay(
        &gtk::Label::builder()
            .label("關於演出者")
            .css_classes(["about-artist"])
            .halign(gtk::Align::Start)
            .valign(gtk::Align::Start)
            .build(),
    );
    card.append(&o);
    let texts = ui::vbox(3);
    texts.add_css_class("artist-card-texts");
    texts.append(&ui::label(&a.name, &["heading"]));
    texts.append(&ui::label(
        &format!("{} 首歌曲・{} 張專輯", a.tracks, a.albums),
        &["dim-label", "caption"],
    ));
    let go = gtk::Button::builder()
        .label("前往演出者")
        .css_classes(["pill", "small"])
        .halign(gtk::Align::Start)
        .build();
    let (m2, id) = (m.clone(), a.id.clone());
    go.connect_clicked(move |_| m2.navigate(Route::Artist(id.clone())));
    texts.append(&go);
    card.append(&texts);
    card.upcast()
}

/// Lyrics lines that follow the song: the sung line bright, the ones further ahead blurred, a click
/// plays from a line. `big` is the full-screen stage's size.
struct LyricView {
    scroll: gtk::ScrolledWindow,
    holder: gtk::Box,
    lines: RefCell<Vec<gtk::Box>>,
    shown: RefCell<(u64, usize, bool, bool, Reading)>,
    current: Cell<Option<usize>>,
    big: bool,
}

impl LyricView {
    fn new(big: bool) -> Rc<LyricView> {
        let holder = ui::vbox(if big { 28 } else { 22 });
        holder.add_css_class(if big { "stage-lines" } else { "pane-lines" });
        let scroll = gtk::ScrolledWindow::builder()
            .child(&holder)
            .hscrollbar_policy(gtk::PolicyType::Never)
            // Still scrolls by wheel and touch, as the Mac's lyrics do, without a bar.
            .vscrollbar_policy(gtk::PolicyType::External)
            .vexpand(true)
            .build();
        let v = Rc::new(LyricView {
            scroll,
            holder,
            lines: RefCell::default(),
            shown: RefCell::new((u64::MAX, usize::MAX, false, true, Reading::Off)),
            current: Cell::new(None),
            big,
        });
        v.rebuild();
        let w = Rc::downgrade(&v);
        player().changed.watch(&v.scroll, move |_| {
            if let Some(v) = w.upgrade() {
                v.rebuild();
            }
        });
        let w = Rc::downgrade(&v);
        player().tick.watch(&v.scroll, move |_| {
            if let Some(v) = w.upgrade() {
                v.follow(false);
            }
        });
        v
    }

    fn rebuild(&self) {
        let p = player();
        let st = p.st.borrow();
        let key = (
            st.lyrics_rev,
            st.selected_lyrics,
            st.lyrics_loaded,
            TRANSLATE.with(Cell::get) || !self.big,
            READING.with(Cell::get),
        );
        if *self.shown.borrow() == key {
            return;
        }
        *self.shown.borrow_mut() = key;
        ui::clear(&self.holder);
        self.lines.borrow_mut().clear();
        self.current.set(None);
        let Some(l) = st.lyrics().cloned().filter(|l| !l.lines.is_empty()) else {
            let text = if st.current().is_some() && !st.lyrics_loaded {
                "正在載入歌詞…"
            } else {
                "沒有歌詞"
            };
            self.holder.append(
                &gtk::Label::builder()
                    .label(text)
                    .css_classes(["no-lyrics"])
                    .vexpand(true)
                    .valign(gtk::Align::Center)
                    .build(),
            );
            return;
        };
        drop(st);
        for line in &l.lines {
            let b = ui::vbox(if self.big { 6 } else { 2 });
            b.add_css_class("lyric-line");
            // Each kanji run's reading sits over it; without the pieces, the whole line's
            // reading sits above the line, as on the Mac.
            let ruby = key.4 != Reading::Off
                && !line.ruby.is_empty()
                && line
                    .ruby
                    .iter()
                    .map(|r| r.text.as_str())
                    .collect::<String>()
                    == line.text;
            if ruby {
                b.append(&ruby_line(&line.ruby, key.4));
            } else if key.4 != Reading::Off && !line.kana.is_empty() {
                b.append(
                    &gtk::Label::builder()
                        .label(key.4.text(&line.kana))
                        .xalign(0.0)
                        .wrap(true)
                        .css_classes(["lyric-kana"])
                        .build(),
                );
            }
            if !ruby {
                b.append(
                    &gtk::Label::builder()
                        .label(if line.text.is_empty() {
                            "♪"
                        } else {
                            &line.text
                        })
                        .xalign(0.0)
                        .wrap(true)
                        .css_classes(["lyric-text"])
                        .build(),
                );
            }
            if key.3 && !line.translation.is_empty() {
                b.append(
                    &gtk::Label::builder()
                        .label(&line.translation)
                        .xalign(0.0)
                        .wrap(true)
                        .css_classes(["lyric-tr"])
                        .build(),
                );
            }
            if let Some(t) = line.time {
                let click = gtk::GestureClick::new();
                click.connect_released(move |_, _, _, _| player().seek(t));
                b.add_controller(click);
                b.set_cursor_from_name(Some("pointer"));
            }
            if !l.synced {
                b.add_css_class("on");
            }
            self.holder.append(&b);
            self.lines.borrow_mut().push(b);
        }
        self.follow(true);
    }

    /// Marks the line being sung and scrolls it to the reading height.
    fn follow(&self, force: bool) {
        let p = player();
        let st = p.st.borrow();
        let Some(l) = st.lyrics() else { return };
        if !l.synced {
            return;
        }
        let cur = l.current(st.elapsed);
        drop(st);
        if cur == self.current.get() && !force {
            return;
        }
        self.current.set(cur);
        let lines = self.lines.borrow();
        let at = cur.unwrap_or(0);
        for (i, b) in lines.iter().enumerate() {
            set_on(b, Some(i) == cur);
            for k in 1..=4 {
                b.remove_css_class(&format!("blur-{k}"));
            }
            // Lines further below blur more, as Music.app's do.
            let ahead = i.saturating_sub(at + 2).min(4);
            if ahead > 0 {
                b.add_css_class(&format!("blur-{ahead}"));
            }
        }
        let Some(target) = lines.get(at).cloned() else {
            return;
        };
        drop(lines);
        let (scroll, big) = (self.scroll.clone(), self.big);
        // After layout, so the line has its place. Measured in the scrolled window, which doesn't
        // move, plus how far it is scrolled: the lines' own box would leave out its padding.
        glib::idle_add_local_once(move || {
            let Some(pt) = target.compute_point(&scroll, &gtk::graphene::Point::new(0.0, 0.0))
            else {
                return;
            };
            let adj = scroll.vadjustment();
            let anchor = if big { 0.4 } else { 0.35 };
            let to = (pt.y() as f64 + adj.value() - adj.page_size() * anchor)
                .clamp(0.0, (adj.upper() - adj.page_size()).max(0.0));
            let anim = adw::TimedAnimation::new(
                &scroll,
                adj.value(),
                to,
                450,
                adw::PropertyAnimationTarget::new(&adj, "value"),
            );
            anim.set_easing(adw::Easing::EaseOutCubic);
            anim.play();
        });
    }
}

/// The lyric source menu (本機歌詞, LRCLIB …), when there is more than one version.
fn source_menu(class: &str) -> gtk::MenuButton {
    let b = gtk::MenuButton::builder()
        .icon_name("nc-quote-symbolic")
        .tooltip_text("歌詞來源")
        .css_classes(["flat", "circular", class])
        .build();
    let update = {
        let b = b.clone();
        let shown = Cell::new((u64::MAX, usize::MAX));
        move || {
            let p = player();
            let st = p.st.borrow();
            // Redrawn only when the versions change, so an open menu isn't swapped under the pointer.
            if shown.replace((st.lyrics_rev, st.selected_lyrics))
                == (st.lyrics_rev, st.selected_lyrics)
            {
                return;
            }
            b.set_visible(st.lyrics.len() > 1);
            let col = ui::vbox(2);
            let mut first: Option<gtk::CheckButton> = None;
            for (i, v) in st.lyrics.iter().enumerate() {
                let c = gtk::CheckButton::builder()
                    .label(
                        v.source_name()
                            .map(str::to_string)
                            .unwrap_or_else(|| format!("歌詞版本 {}", i + 1)),
                    )
                    .active(i == st.selected_lyrics)
                    .build();
                if let Some(f) = &first {
                    c.set_group(Some(f));
                } else {
                    first = Some(c.clone());
                }
                c.connect_toggled(move |c| {
                    if c.is_active() {
                        player().select_lyrics(i);
                    }
                });
                col.append(&c);
            }
            b.set_popover(Some(&gtk::Popover::builder().child(&col).build()));
        }
    };
    update();
    player().changed.watch(&b, move |_| update());
    b
}

/// A lyric line as pieces, each kanji run with its reading over it. Kana and punctuation go
/// one character at a time and Latin a word at a time, so the line still wraps like text.
fn ruby_line(pieces: &[Ruby], style: Reading) -> ui::Flow {
    let flow = ui::Flow::new();
    let piece = |text: &str, kana: &str| {
        ui::ruby(
            &gtk::Label::builder()
                .label(kana)
                .css_classes(["lyric-kana"])
                .build(),
            &gtk::Label::builder()
                .label(text)
                .css_classes(["lyric-text"])
                .build(),
        )
    };
    for p in pieces {
        if !p.kana.is_empty() {
            flow.append(&piece(&p.text, &style.text(&p.kana)));
            continue;
        }
        let mut word = String::new();
        for c in p.text.chars() {
            word.push(c);
            if !c.is_ascii_alphanumeric() {
                flow.append(&piece(&word, ""));
                word.clear();
            }
        }
        if !word.is_empty() {
            flow.append(&piece(&word, ""));
        }
    }
    flow
}

/// 日文讀音 for the stage: shown when the lyrics carry readings, as on the Mac.
fn reading_menu() -> gtk::MenuButton {
    let col = ui::vbox(2);
    let mut first: Option<gtk::CheckButton> = None;
    for r in Reading::ALL {
        let c = gtk::CheckButton::builder()
            .label(r.title())
            .active(READING.with(Cell::get) == r)
            .build();
        if let Some(f) = &first {
            c.set_group(Some(f));
        } else {
            first = Some(c.clone());
        }
        c.connect_toggled(move |c| {
            if c.is_active() {
                READING.with(|x| x.set(r));
                api::update_settings(|s| s.lyric_reading = r.key().into());
                // Every lyric view redraws on this.
                player().changed.emit();
            }
        });
        col.append(&c);
    }
    let b = gtk::MenuButton::builder()
        .child(&gtk::Label::new(Some("あ")))
        .tooltip_text("日文讀音")
        .css_classes(["flat", "circular", "stage-round"])
        .popover(&gtk::Popover::builder().child(&col).build())
        .build();
    let has_kana = |b: &gtk::MenuButton| {
        let p = player();
        let st = p.st.borrow();
        b.set_visible(
            st.lyrics()
                .is_some_and(|l| l.lines.iter().any(|x| !x.kana.is_empty())),
        );
    };
    has_kana(&b);
    player().changed.watch(&b, has_kana);
    b
}

fn lyrics_pane(m: &M) -> gtk::Widget {
    player().load_lyric_versions();
    let o = gtk::Overlay::new();
    o.add_css_class("lyrics-pane");
    o.set_child(Some(&backdrop(m, 120, false)));
    let view = LyricView::new(false);
    o.add_overlay(&view.scroll);
    let bar = pane_bar(None);
    bar.add_css_class("lyrics-bar");
    bar.set_valign(gtk::Align::Start);
    let full = ui::icon_button("view-fullscreen-symbolic", "全螢幕");
    let m2 = m.clone();
    full.connect_clicked(move |_| m2.show_stage(true));
    bar.pack_end(&full);
    bar.pack_end(&source_menu("flat"));
    o.add_overlay(&bar);
    // Keeps the view alive with its widgets.
    let keep = view.clone();
    o.connect_destroy(move |_| {
        let _ = &keep;
    });
    o.upcast()
}

/// The cover's average colour, as the Mac's dominantColor; a dark grey without one.
fn ambient_color(t: &gdk::Texture) -> (f64, f64, f64) {
    let (w, h) = (t.width() as usize, t.height() as usize);
    let mut buf = vec![0u8; w * h * 4];
    t.download(&mut buf, w * 4);
    // GDK_MEMORY_DEFAULT: B, G, R, A in memory.
    let mut sum = [0u64; 3];
    for px in buf.as_chunks::<4>().0 {
        sum[0] += px[2] as u64;
        sum[1] += px[1] as u64;
        sum[2] += px[0] as u64;
    }
    let n = (w * h).max(1) as f64 * 255.0;
    (sum[0] as f64 / n, sum[1] as f64 / n, sum[2] as f64 / n)
}

const NO_AMBIENT: (f64, f64, f64) = (0.14, 0.14, 0.14);

/// The room behind the lyrics, as on the Mac: the pane's is the cover blurred over black, the
/// stage's the cover's colour (the stage lays its own cover over it).
fn backdrop(m: &M, px: i32, stage: bool) -> gtk::Widget {
    let pic = gtk::Picture::builder()
        .content_fit(gtk::ContentFit::Cover)
        .can_shrink(true)
        .css_classes(["backdrop-art"])
        .build();
    let tint = Rc::new(Cell::new(if stage { NO_AMBIENT } else { (0.0, 0.0, 0.0) }));
    let area = gtk::DrawingArea::new();
    let t2 = tint.clone();
    area.set_draw_func(move |_, cr, w, h| {
        let (r, g, b) = t2.get();
        cr.set_source_rgb(r, g, b);
        cr.rectangle(0.0, 0.0, w as f64, h as f64);
        if let Err(e) = cr.fill() {
            eprintln!("backdrop: {e}");
        }
    });
    let s = m.s.clone();
    let update = {
        let (pic, area) = (pic.clone(), area.clone());
        let shown = RefCell::new(None::<String>);
        move || {
            let cover = player()
                .st
                .borrow()
                .current()
                .and_then(|t| t.cover_id().map(str::to_string));
            if *shown.borrow() == cover {
                return;
            }
            *shown.borrow_mut() = cover.clone();
            pic.set_paintable(None::<&gdk::Paintable>);
            if stage {
                tint.set(NO_AMBIENT);
                area.queue_draw();
            }
            if let Some(c) = cover {
                let (pw, aw, tint) = (pic.downgrade(), area.downgrade(), tint.clone());
                ui::texture(&s, &api::paths::music_cover(&c), &[], px, move |t| {
                    if let (Some(p), Some(a), Some(t)) = (pw.upgrade(), aw.upgrade(), t) {
                        if stage {
                            tint.set(ambient_color(&t));
                            a.queue_draw();
                        } else {
                            p.set_paintable(Some(&t));
                        }
                    }
                });
            }
        }
    };
    update();
    let o = gtk::Overlay::builder()
        .child(&area)
        .css_classes(["backdrop"])
        .overflow(gtk::Overflow::Hidden)
        .build();
    if !stage {
        o.add_overlay(&pic);
    }
    let dim = if stage { "stage-dim" } else { "backdrop-dim" };
    o.add_overlay(&gtk::Box::builder().css_classes([dim]).build());
    player().changed.watch(&o, move |_| update());
    o.upcast()
}

fn queue(m: &M) -> gtk::Widget {
    let holder = adw::Bin::new();
    let m2 = m.clone();
    live(&holder, move || queue_body(&m2));
    holder.upcast()
}

fn queue_body(m: &M) -> gtk::Widget {
    let p = player();
    let st = p.st.borrow();
    let col = ui::vbox(0);
    col.add_css_class("pane");
    let next: Vec<Track> = st.up_next().to_vec();
    let hand = st.hand_queued.min(next.len());
    let source = st.source.clone();
    let current = st.current().cloned();
    let autoplay = st.autoplay;
    drop(st);
    if let Some(t) = current {
        col.append(&queue_heading("正在播放", None));
        col.append(&queue_row(m, &t, None));
    }
    // Songs added with 插播下一首 come first, apart from the rest.
    if hand > 0 {
        col.append(&queue_heading(
            "接下來播放",
            Some(Box::new(move || player().remove_up_next(0..hand))),
        ));
        for (i, t) in next.iter().enumerate().take(hand) {
            col.append(&queue_row(m, t, Some(i)));
        }
    }
    if next.len() > hand {
        let len = next.len();
        let (title, clear): (String, Option<Box<dyn Fn()>>) = match &source {
            Some(s) => (format!("來自「{s}」"), None),
            None if hand > 0 => ("之後播放".into(), None),
            None => (
                "接下來播放".into(),
                Some(Box::new(move || player().remove_up_next(0..len))),
            ),
        };
        col.append(&queue_heading(&title, clear));
        // shortcut: draws at most 200 upcoming songs; a ListView would be needed for endless queues.
        for (i, t) in next.iter().enumerate().skip(hand).take(200) {
            col.append(&queue_row(m, t, Some(i)));
        }
    }
    let auto = adw::SwitchRow::builder()
        .title("自動播放")
        .active(autoplay)
        .build();
    auto.connect_active_notify(|r| player().set_autoplay(r.is_active()));
    let list = gtk::ListBox::builder()
        .css_classes(["boxed-list"])
        .selection_mode(gtk::SelectionMode::None)
        .margin_top(14)
        .build();
    list.append(&auto);
    col.append(&list);
    gtk::ScrolledWindow::builder()
        .child(&col)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .vexpand(true)
        .build()
        .upcast()
}

fn queue_heading(title: &str, clear: Option<Box<dyn Fn()>>) -> gtk::Widget {
    let h = ui::hbox(0);
    h.add_css_class("queue-heading");
    let t = ui::label(title, &["heading"]);
    t.set_hexpand(true);
    h.append(&t);
    if let Some(f) = clear {
        let b = gtk::Button::builder()
            .label("清除")
            .css_classes(["flat", "link-button"])
            .build();
        b.connect_clicked(move |_| f());
        h.append(&b);
    }
    h.upcast()
}

/// A song in the queue; `up_next` is its place after the current song. Click plays it, right click
/// opens its actions, and it drags to a new place.
fn queue_row(m: &M, t: &Track, up_next: Option<usize>) -> gtk::Widget {
    let row = ui::hbox(10);
    row.add_css_class("queue-row");
    let (holder, pic) = ui::art(36, "track-art", "folder-music-symbolic");
    if let Some(c) = t.cover_id() {
        ui::load_into(&pic, &m.s, &api::paths::music_cover(c), 72);
    }
    row.append(&holder);
    let texts = ui::vbox(1);
    texts.set_hexpand(true);
    texts.set_valign(gtk::Align::Center);
    texts.append(&ui::label(&t.title, &["track-title"]));
    texts.append(&ui::label(&t.artist, &["dim-label", "caption"]));
    row.append(&texts);
    let cell = Rc::new(RefCell::new(Some((
        RowCtx {
            track: t.clone(),
            playlist: None,
            up_next,
        },
        up_next.unwrap_or(0),
    ))));
    table::install_actions(m, &row, &cell, None);
    let menu_click = gtk::GestureClick::builder()
        .button(gdk::BUTTON_SECONDARY)
        .build();
    let c2 = cell.clone();
    menu_click.connect_pressed(move |g, _, x, y| {
        if let (Some(w), Some((c, _))) = (g.widget(), c2.borrow().clone()) {
            table::popup_menu(&w, &table::menu_for(&c), x, y);
        }
    });
    row.add_controller(menu_click);
    if let Some(i) = up_next {
        let click = gtk::GestureClick::new();
        click.connect_released(move |_, _, _, _| player().jump_up_next(i));
        row.add_controller(click);
        row.set_cursor_from_name(Some("pointer"));
        // Dragged by position: a song may be in the queue twice.
        let drag = gtk::DragSource::builder()
            .actions(gdk::DragAction::MOVE)
            .build();
        drag.connect_prepare(move |_, _, _| {
            Some(gdk::ContentProvider::for_value(&(i as u32).to_value()))
        });
        row.add_controller(drag);
        let drop = gtk::DropTarget::new(u32::static_type(), gdk::DragAction::MOVE);
        drop.connect_drop(move |_, v, _, _| {
            let Ok(from) = v.get::<u32>() else {
                return false;
            };
            if from as usize == i {
                return false;
            }
            player().move_up_next(from as usize, i);
            true
        });
        row.add_controller(drop);
    }
    row.upcast()
}

// ---- full-screen lyrics ----

/// 全螢幕歌詞: the cover from the left edge fading into the room, the lyrics down the right, the
/// song and its controls along the bottom.
pub fn stage(m: &M) -> gtk::Widget {
    let o = gtk::Overlay::new();
    o.add_css_class("stage");
    o.set_child(Some(&backdrop(m, 120, true)));
    let cover = gtk::Picture::builder()
        .content_fit(gtk::ContentFit::Cover)
        .can_shrink(true)
        .css_classes(["stage-cover"])
        .halign(gtk::Align::Start)
        .build();
    let cover_box = ui::fade_right(
        &gtk::Overlay::builder()
            .child(&cover)
            .overflow(gtk::Overflow::Hidden)
            .build(),
    );
    cover_box.set_halign(gtk::Align::Start);
    o.add_overlay(&cover_box);
    // The cover takes the left half of the stage, whatever its size.
    let cb = cover_box.clone();
    o.connect_get_child_position(move |o, w| {
        if w == cb.upcast_ref::<gtk::Widget>() {
            return Some(gdk::Rectangle::new(0, 0, o.width() / 2, o.height()));
        }
        None
    });
    let view: Rc<RefCell<Option<Rc<LyricView>>>> = Rc::default();
    let lyric_box = adw::Bin::builder().css_classes(["stage-lyrics"]).build();
    o.add_overlay(&lyric_box);
    let lb = lyric_box.clone();
    o.connect_get_child_position(move |o, w| {
        if w == lb.upcast_ref::<gtk::Widget>() {
            let x = (o.width() as f64 * 0.46) as i32;
            return Some(gdk::Rectangle::new(
                x,
                0,
                (o.width() - x - 56).max(100),
                (o.height() - 90).max(100),
            ));
        }
        None
    });

    let top = ui::hbox(8);
    top.set_halign(gtk::Align::End);
    top.set_valign(gtk::Align::Start);
    top.add_css_class("stage-top");
    top.append(&source_menu("stage-round"));
    let translate = gtk::ToggleButton::builder()
        .icon_name("nc-translate-symbolic")
        .tooltip_text("翻譯")
        .css_classes(["circular", "stage-round"])
        .active(TRANSLATE.with(Cell::get))
        .build();
    let v2 = view.clone();
    translate.connect_toggled(move |b| {
        TRANSLATE.with(|t| t.set(b.is_active()));
        let on = b.is_active();
        api::update_settings(|s| s.lyric_translation = Some(on));
        if let Some(v) = v2.borrow().as_ref() {
            v.rebuild();
        }
    });
    top.append(&translate);
    top.append(&reading_menu());
    let close = gtk::Button::builder()
        .icon_name("go-down-symbolic")
        .tooltip_text("關閉")
        .css_classes(["circular", "stage-round"])
        .build();
    let m2 = m.clone();
    close.connect_clicked(move |_| m2.show_stage(false));
    top.append(&close);
    o.add_overlay(&top);

    // The song, transport and audio spec in one strip, over a hairline of the song's progress.
    let strip = ui::vbox(0);
    strip.set_valign(gtk::Align::End);
    strip.add_css_class("stage-strip");
    let line = ui::hbox(16);
    let texts = ui::vbox(1);
    texts.set_hexpand(true);
    let title = ui::label("", &["stage-title"]);
    let artist = ui::label("", &["stage-artist"]);
    texts.append(&title);
    texts.append(&artist);
    line.append(&texts);
    let transport = ui::hbox(22);
    let prev = ui::icon_button("media-skip-backward-symbolic", "上一首");
    let play = ui::icon_button("media-playback-start-symbolic", "播放");
    play.add_css_class("stage-play");
    let next = ui::icon_button("media-skip-forward-symbolic", "下一首");
    prev.connect_clicked(|_| player().previous());
    play.connect_clicked(|_| player().toggle());
    next.connect_clicked(|_| player().next());
    transport.append(&prev);
    transport.append(&play);
    transport.append(&next);
    line.append(&transport);
    let spec = gtk::Label::builder()
        .xalign(1.0)
        .hexpand(true)
        .css_classes(["stage-spec"])
        .ellipsize(gtk::pango::EllipsizeMode::End)
        .build();
    line.append(&spec);
    strip.append(&line);
    strip.append(&progress("hairline"));
    o.add_overlay(&strip);

    let keys = gtk::EventControllerKey::new();
    let m2 = m.clone();
    keys.connect_key_pressed(move |_, k, _, _| {
        if k == gdk::Key::Escape {
            m2.show_stage(false);
            return glib::Propagation::Stop;
        }
        glib::Propagation::Proceed
    });
    o.add_controller(keys);

    let update = {
        let (m, cover, title, artist, spec, play, translate) = (
            m.clone(),
            cover.clone(),
            title.clone(),
            artist.clone(),
            spec.clone(),
            play.clone(),
            translate.clone(),
        );
        let shown = RefCell::new(String::new());
        move || {
            let p = player();
            let st = p.st.borrow();
            let Some(t) = st.current().cloned() else {
                drop(st);
                if m.outer.visible_child_name().as_deref() == Some("stage") {
                    m.show_stage(false);
                }
                return;
            };
            title.set_label(&t.title);
            artist.set_label(&t.artist);
            spec.set_label(&detailed_spec(&t));
            translate.set_visible(st.lyrics().is_some_and(|l| l.has_translation()));
            play.set_icon_name(if st.playing {
                "media-playback-pause-symbolic"
            } else {
                "media-playback-start-symbolic"
            });
            if *shown.borrow() != t.id {
                *shown.borrow_mut() = t.id.clone();
                cover.set_paintable(None::<&gdk::Paintable>);
                if let Some(c) = t.cover_id() {
                    ui::load_into(&cover, &m.s, &api::paths::music_cover(c), 1400);
                }
            }
        }
    };
    update();
    player().changed.watch(&o, move |_| update());
    // The lyrics are built while the stage shows, and dropped when it closes.
    let (m2, lb, v2, o2) = (m.clone(), lyric_box.clone(), view.clone(), o.clone());
    m.layout.watch(&o, move |_| {
        let on = m2.outer.visible_child_name().as_deref() == Some("stage");
        if on && v2.borrow().is_none() {
            player().load_lyric_versions();
            let v = LyricView::new(true);
            lb.set_child(Some(&v.scroll));
            *v2.borrow_mut() = Some(v);
            o2.grab_focus();
        } else if !on {
            lb.set_child(None::<&gtk::Widget>);
            v2.borrow_mut().take();
        }
    });
    o.set_focusable(true);
    o.upcast()
}
