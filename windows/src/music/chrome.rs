//! What stays around the page, laid out as the Mac app's: the sidebar with search, the floating
//! player, the 正在播放 / 歌詞 / 待播清單 column, full-screen lyrics and the playlist dialogs.

use super::live::{Clock, LyricsMode, LyricsView};
use super::parts::*;
use super::*;

impl Music {
    /// As the Mac app's: the sidebar, the page with the player floating over its foot, and the
    /// 正在播放 / 歌詞 / 待播清單 column beside it. The window's title bar belongs to Neko Cloud.
    pub fn shell(&self, cx: &Cx) -> View {
        if self.full {
            return Grid::new().children((self.full_view(cx), self.dialog_view(cx))).into();
        }
        let panel: View = match self.panel {
            Some(p) => Border::new()
                .grid_column(2)
                .width(PANEL_W)
                .border_thickness(Thickness::new(1.0, 0.0, 0.0, 0.0))
                .border_brush(ThemeBrush::CardStroke)
                .background(ThemeBrush::CardBackground)
                .content(self.panel_view(p, cx))
                .into(),
            None => View::empty(),
        };
        let notice = InfoBar::new()
            .is_open(self.error.is_some())
            .severity(InfoBarSeverity::Error)
            .title(t!("common.error_title"))
            .message(self.error.clone().unwrap_or_default())
            .on_closed(cx.message(Msg::Dismiss));
        let foot = |v: View, bottom: f64, across: bool| {
            // The player runs across the content, 16 in from each side, as the Mac's.
            let h = if across { HorizontalAlignment::Stretch } else { HorizontalAlignment::Center };
            Border::new().grid_row(1).vertical_alignment(VerticalAlignment::Bottom).horizontal_alignment(h).margin(Thickness::new(16.0, 0.0, 16.0, bottom)).content(v)
        };
        // The page sits on a layer, as WinUI pages do, with the sidebar on the window's backdrop.
        let page = Border::new()
            .grid_column(1)
            .background(ThemeBrush::CardBackground)
            .border_thickness(Thickness::new(1.0, 1.0, 0.0, 0.0))
            .border_brush(ThemeBrush::CardStroke)
            .corner_radius(CornerRadius::new(8.0, 0.0, 0.0, 0.0))
            .content(Grid::new().rows([GridLength::Auto, GridLength::STAR]).children((
                self.nav_bar(cx),
                Border::new().grid_row(1).content(self.page(cx)),
                foot(self.capsule(cx), 16.0, true),
                foot(Border::new().max_width(560.0).content(notice).into(), if self.current().is_some() { 86.0 } else { 16.0 }, false),
            )));
        Grid::new()
            .columns([GridLength::Pixel(SIDEBAR_W), GridLength::STAR, GridLength::Auto])
            .children((self.sidebar(cx), page, panel, self.dialog_view(cx)))
            .into()
    }

    /// The Mac's toolbar above the page: 上一頁 / 下一頁 at the left, search in the middle, 重新整理 at the right.
    fn nav_bar(&self, cx: &Cx) -> View {
        let step = |glyph: &str, name: &str, on: bool, msg: Msg| Button::new().resource_overrides(flat()).is_enabled(on).automation_name(name.to_string()).on_click(cx.message(msg)).content(icon(glyph)).tooltip(name.to_string());
        let search = AutoSuggestBox::new().placeholder_text(t!("music.search.prompt")).text(self.query.clone()).on_text_changed(cx.callback(Msg::Query));
        Grid::new()
            .columns([GridLength::Auto, GridLength::STAR, GridLength::Auto])
            .column_spacing(12.0)
            .margin(Thickness::new(20.0, 10.0, 20.0, 4.0))
            .children((
                StackPanel::new().orientation(Orientation::Horizontal).spacing(2.0).vertical_alignment(VerticalAlignment::Center).children((
                    step("\u{E76B}", t!("common.back"), !self.history.is_empty(), Msg::Back),
                    step("\u{E76C}", t!("common.forward"), !self.ahead.is_empty(), Msg::Forward),
                )),
                Border::new().grid_column(1).max_width(736.0).content(search),
                // As the Mac's: 上傳音樂 when the server names a music folder, then 重新整理.
                StackPanel::new().grid_column(2).orientation(Orientation::Horizontal).spacing(2.0).vertical_alignment(VerticalAlignment::Center).children((
                    if self.summary.as_ref().is_some_and(|s| s.upload_lib.is_some()) { step("\u{E898}", t!("music.upload.title"), true, Msg::Upload) } else { View::empty() },
                    step("\u{E72C}", t!("common.refresh"), true, Msg::Refresh),
                )),
            ))
            .into()
    }

    /// 音樂來源, beside 資料庫 as the Mac's: which libraries the pages list, red once narrowed.
    fn source_menu(&self, cx: &Cx) -> View {
        let Some(sum) = &self.summary else { return View::empty() };
        let libs = sum.libraries.clone().unwrap_or_default();
        if libs.is_empty() {
            return View::empty();
        }
        let chosen = sum.music_libs.clone().unwrap_or_default();
        let on: Vec<&MusicLibrary> = libs.iter().filter(|l| chosen.contains(&l.id)).collect();
        let all = on.is_empty() || on.len() == libs.len();
        let name = match on.len() {
            _ if all => t!("music.source.all").to_string(),
            1 => on[0].name.clone(),
            n => t!("music.source.n", n = n),
        };
        let mark = |yes: bool, s: String| if yes { format!("{CHECK}{s}") } else { s };
        let mut items = vec![MenuItem::item("all", mark(all, t!("music.source.all").into())), MenuItem::separator("sep")];
        items.extend(libs.iter().map(|l| MenuItem::item(l.id.clone(), mark(all || chosen.contains(&l.id), source_label(l)))));
        let label = StackPanel::new().orientation(Orientation::Horizontal).spacing(4.0).children((
            Viewbox::new().width(12.0).height(12.0).vertical_alignment(VerticalAlignment::Center).slots([SlotView::new(ViewboxSlot::Child, icon("\u{EDA2}"))]),
            text(name, 11.0).font_weight(FontWeight::MEDIUM),
            Viewbox::new().width(8.0).height(8.0).vertical_alignment(VerticalAlignment::Center).slots([SlotView::new(ViewboxSlot::Child, icon("\u{E70D}"))]),
        ));
        Button::new()
            .resource_overrides(toggle_colors(!all))
            .vertical_alignment(VerticalAlignment::Center)
            .automation_name(t!("music.source.title"))
            .content(pad(6.0, 2.0, 6.0, 2.0, label))
            .tooltip(t!("music.source.title"))
            .menu(Menu::new(items, cx.callback(Msg::Source)))
    }

    /// 輸出裝置, as the Mac's AirPlay button: the system default or any sound output Windows sees.
    fn output_menu(&self, cx: &Cx) -> View {
        let mark = |yes: bool, s: &str| if yes { format!("{CHECK}{s}") } else { s.to_string() };
        let mut items = vec![MenuItem::item("default", mark(self.output.is_none(), t!("music.output.default")))];
        if !self.outputs.is_empty() {
            items.push(MenuItem::separator("sep"));
        }
        items.extend(self.outputs.iter().map(|(id, n)| MenuItem::item(id.clone(), mark(self.output.as_deref() == Some(id), n))));
        menu_tool("\u{E7F5}", t!("music.output.title"), Menu::new(items, cx.callback(Msg::Output)))
    }

    // ---------------- sidebar ----------------

    fn sidebar(&self, cx: &Cx) -> View {
        let at = |r: &Route| -> bool {
            match (&self.route, r) {
                (Route::Album(_), Route::Albums) | (Route::Artist(_), Route::Artists) => true,
                (Route::Search, Route::Home) => false,
                (a, b) => a == b,
            }
        };
        // The Mac's rows: red icons, and a rounded fill (the text colour at 10%) on the chosen one.
        let row = |key: &str, name: &str, lead: View, label: View, route: Route| -> KeyedView {
            let on = at(&route);
            let b = Button::new()
                .horizontal_alignment(HorizontalAlignment::Stretch)
                .horizontal_content_alignment(HorizontalAlignment::Stretch)
                .resource_overrides(toggle_colors(true))
                .automation_name(name.to_string())
                .on_click(cx.message(Msg::Nav(route.clone())))
                .content(pad(10.0, 6.0, 10.0, 6.0, Grid::new().columns([GridLength::Pixel(24.0), GridLength::STAR]).column_spacing(10.0).children((lead, Border::new().grid_column(1).vertical_alignment(VerticalAlignment::Center).content(label)))));
            let bg: View = if on { Border::new().corner_radius(CornerRadius::uniform(7.0)).background(if theme().1 { Color::argb(26, 255, 255, 255) } else { Color::argb(20, 0, 0, 0) }).into() } else { View::empty() };
            KeyedView::new(key.to_string(), Grid::new().margin(Thickness::new(0.0, 1.0, 0.0, 1.0)).children((bg, b)))
        };
        let label = |s: &str| text(s, 13.5).foreground(ThemeBrush::PrimaryText);
        let item = |key: &str, glyph: &str, name: &str, route: Route| row(key, name, icon(glyph).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center).into(), label(name).into(), route);
        let header = |key: &str, name: &str, add: bool| -> KeyedView {
            // 播放清單 gets its +, 資料庫 the 音樂來源 menu.
            let plus: View = if add { tool("\u{E710}", t!("music.playlist.new"), None, Msg::Ask(Dialog::NewPlaylist(vec![])), cx) } else { self.source_menu(cx) };
            KeyedView::new(
                key.to_string(),
                Grid::new().columns([GridLength::STAR, GridLength::Auto]).margin(Thickness::new(10.0, 16.0, 0.0, 2.0)).min_height(28.0).children((
                    semi(name, 11.5).opacity(0.55).vertical_alignment(VerticalAlignment::Center),
                    Border::new().grid_column(1).content(plus),
                )),
            )
        };
        let list_row = |key: String, art: View, name: String, sub: String, route: Route| -> KeyedView {
            let lines = StackPanel::new().children((text(name.clone(), 13.0).font_weight(FontWeight::MEDIUM).foreground(ThemeBrush::PrimaryText), dim(sub, 11.5).foreground(ThemeBrush::PrimaryText)));
            row(&key, &name, Border::new().width(40.0).height(40.0).margin(Thickness::new(-8.0, 0.0, 0.0, 0.0)).content(art).into(), Border::new().margin(Thickness::new(8.0, 0.0, 0.0, 0.0)).content(lines).into(), route)
        };
        let mut rows = vec![
            item("home", "\u{E80F}", t!("music.home.title"), Route::Home),
            item("radio", G_RADIO, t!("music.radio.title"), Route::Radio),
            header("lib", t!("music.sidebar.library"), false),
            item("albums", "\u{E93C}", t!("music.albums.title"), Route::Albums),
            item("artists", "\u{E77B}", t!("music.artists.title"), Route::Artists),
            item("songs", "\u{EC4F}", t!("music.songs.title"), Route::Songs(List::All)),
            item("playlists", "\u{E8FD}", t!("music.playlists.title"), Route::Playlists),
            header("pl", t!("music.playlists.title"), true),
        ];
        let favs = self.tracks.iter().filter(|t| t.fav).count();
        let heart = Border::new().width(40.0).height(40.0).corner_radius(CornerRadius::uniform(6.0)).background(accent()).content(bold("♥", 17.0).foreground(WHITE).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center));
        rows.push(list_row("fav".into(), heart.into(), t!("music.favorites.title").into(), t!("music.n_songs", n = favs), Route::Favorites));
        for p in &self.playlists {
            rows.push(list_row(format!("p{}", p.id), self.art(p.cover_id.as_deref(), 40.0, 6.0), p.name.clone(), t!("music.n_songs", n = p.tracks), Route::Playlist(p.id.clone())));
        }
        ScrollViewer::new().content(StackPanel::new().margin(Thickness::new(10.0, 8.0, 10.0, 16.0)).keyed_children(rows)).into()
    }

    // ---------------- the floating player ----------------

    /// The time and seek bar, or a bare progress line in colour `line`. Its tick also moves the queue on.
    pub(super) fn clock(&self, line: Option<Color>, cx: &Cx) -> View {
        match (&self.player, self.current()) {
            (Some(p), Some(t)) => View::component::<Clock>((p.clone(), t.id.clone(), t.duration_ms, cx.callback(Msg::Clock), self.ab, line)),
            _ => View::empty(),
        }
    }

    /// The floating player, laid out as the Mac's and drawn as a WinUI flyout surface: transport, the song with a thin progress line, then lyrics,
    /// queue, the signal path and volume. Nothing until a song is chosen.
    fn capsule(&self, cx: &Cx) -> View {
        let Some(t) = self.current() else { return View::empty() };
        let repeat_name = match self.repeat {
            Repeat::Off => t!("music.repeat.off"),
            Repeat::All => t!("music.repeat.all"),
            Repeat::One => t!("music.repeat.one"),
        };
        let heart: View = if t.fav { text("♥", 10.0).foreground(accent()).vertical_alignment(VerticalAlignment::Center).into() } else { View::empty() };
        let by = if t.album.is_empty() { t.artist.clone() } else { t!("music.by_line", artist = t.artist, album = t.album) };
        let display = Grid::new().grid_column(5).min_width(140.0).columns([GridLength::Auto, GridLength::STAR]).column_spacing(10.0).margin(Thickness::xy(6.0, 0.0)).children((
            Button::new()
                .resource_overrides(flat())
                .vertical_alignment(VerticalAlignment::Center)
                .automation_name(t!("music.panel.now"))
                .on_click(cx.message(Msg::ShowPane(Pane::Now)))
                .content(pad(0.0, 0.0, 0.0, 0.0, self.art(t.cover_id(), 34.0, 6.0)))
                .tooltip(t!("music.panel.now")),
            Grid::new().grid_column(1).rows([GridLength::STAR, GridLength::Auto]).height(42.0).children((
                StackPanel::new().vertical_alignment(VerticalAlignment::Center).children((
                    StackPanel::new().orientation(Orientation::Horizontal).spacing(4.0).children((semi(t.title.clone(), 12.5), heart)),
                    dim(by, 11.0),
                )),
                Border::new().grid_row(1).height(4.0).margin(Thickness::new(0.0, 2.0, 4.0, 3.0)).content(self.clock(Some(if theme().1 { WHITE } else { Color::rgb(0, 0, 0) }), cx)),
            )),
        ));
        let divider = Border::new().width(1.0).height(22.0).margin(Thickness::xy(4.0, 0.0)).background(ThemeBrush::CardStroke).vertical_alignment(VerticalAlignment::Center);
        let changed = self.rate != 1.0 || self.sleep != Sleep::Off || self.ab.is_some();
        let signal = toggle(
            changed,
            Button::new()
                .resource_overrides(toggle_colors(changed))
                .automation_name(t!("music.signal.title"))
                .content(icon("\u{E9E9}"))
                .flyout_with(Flyout::rich(self.signal_view(t, cx)).placement(FlyoutPlacement::Top)),
        );
        let volume = Button::new()
            .resource_overrides(flat())
            .automation_name(t!("music.volume"))
            .content(icon(if self.volume <= 0.0 { "\u{E74F}" } else { "\u{E767}" }))
            .flyout_with(Flyout::rich(Slider::new().width(160.0).minimum(0.0).maximum(100.0).value(self.volume * 100.0).on_value_changed(cx.callback(Msg::Volume))).placement(FlyoutPlacement::Top));
        // The controls keep their size; the song in the middle takes the rest of the width.
        let at = |i: i32, v: View| Border::new().grid_column(i).vertical_alignment(VerticalAlignment::Center).content(v);
        let row = Grid::new()
            .columns([
                GridLength::Auto, GridLength::Auto, GridLength::Auto, GridLength::Auto, GridLength::Auto,
                GridLength::STAR,
                GridLength::Auto, GridLength::Auto, GridLength::Auto, GridLength::Auto, GridLength::Auto, GridLength::Auto,
            ])
            .column_spacing(2.0)
            .vertical_alignment(VerticalAlignment::Center)
            .children((
                at(0, tool(G_SHUFFLE, t!("music.shuffle"), Some(self.shuffle), Msg::Shuffle, cx)),
                at(1, tool("\u{E892}", t!("music.previous"), None, Msg::Prev, cx)),
                at(2, tool(if self.playing { G_PAUSE } else { G_PLAY }, if self.playing { t!("music.pause") } else { t!("music.play") }, None, Msg::Toggle, cx)),
                at(3, tool("\u{E893}", t!("music.next"), None, Msg::Next, cx)),
                at(4, tool(if self.repeat == Repeat::One { "\u{E8ED}" } else { "\u{E8EE}" }, repeat_name, Some(self.repeat != Repeat::Off), Msg::Repeat, cx)),
                display,
                at(6, divider.into()),
                at(7, tool("\u{E8BD}", t!("music.panel.lyrics"), Some(self.panel == Some(Pane::Lyrics)), Msg::ShowPane(Pane::Lyrics), cx)),
                at(8, tool("\u{E8FD}", t!("music.panel.queue"), Some(self.panel == Some(Pane::Queue)), Msg::ShowPane(Pane::Queue), cx)),
                at(9, signal),
                at(10, self.output_menu(cx)),
                at(11, volume.into()),
            ));
        let dark = theme().1;
        Border::new()
            .height(54.0)
            .corner_radius(CornerRadius::uniform(8.0)) // WinUI's overlay radius
            .padding(Thickness::xy(8.0, 0.0))
            .background(ThemeBrush::AcrylicInApp) // the page shows blurred through it, as the Mac's material
            .border_thickness(Thickness::uniform(1.0))
            .border_brush(if dark { Color::argb(51, 0, 0, 0) } else { Color::argb(15, 0, 0, 0) })
            .content(row)
            .into()
    }

    /// The 訊號路徑與音質 flyout: what happens to the sound, said plainly, and the playback tools.
    fn signal_view(&self, t: &Track, cx: &Cx) -> View {
        let step = |k: &str, v: String| -> KeyedView {
            KeyedView::new(k.to_string(), StackPanel::new().children((dim(k, 12.0), TextBlock::new().text(v).font_size(13.0).text_wrapping(TextWrapping::Wrap))))
        };
        let dsd = { let c = t.codec.to_uppercase(); c.contains("DSD") || c.contains("DSF") };
        let decode = if dsd { t!("music.signal.no_dsd").to_string() } else { quality(t).to_string() };
        let rates: Vec<KeyedView> = [0.75, 1.0, 1.25, 1.5].into_iter().map(|r| KeyedView::new(format!("{r}"), chip(&format!("{r}x"), self.rate == r, Msg::Rate(r), cx))).collect();
        // Chips, not a menu: a menu nested in this flyout makes the reactor fail with StructureUnsupported.
        let chips = |xs: &[(&str, &str, Sleep)]| -> View {
            let v: Vec<KeyedView> = xs.iter().map(|&(k, l, s)| KeyedView::new(k, chip(l, self.sleep == s, Msg::Sleep(l.to_string()), cx))).collect();
            StackPanel::new().orientation(Orientation::Horizontal).spacing(6.0).keyed_children(v).into()
        };
        let sleep = StackPanel::new().spacing(6.0).children((
            chips(&[("off", t!("music.sleep.off"), Sleep::Off), ("end", t!("music.sleep.end_of_track"), Sleep::EndOfTrack)]),
            chips(&[("15", t!("music.sleep.m15"), Sleep::Timer(15)), ("30", t!("music.sleep.m30"), Sleep::Timer(30)), ("60", t!("music.sleep.m60"), Sleep::Timer(60))]),
        ));
        let ab_now = match self.ab {
            None => t!("music.ab.off").to_string(),
            Some((a, None)) => t!("music.ab.from", a = mmss(a)),
            Some((a, Some(b))) => t!("music.ab.loop", a = mmss(a), b = mmss(b)),
        };
        let small = |s: &str, enabled: bool, msg: Msg| -> View {
            Button::new().is_enabled(enabled).on_click(cx.message(msg)).content(text(s, 12.5))
        };
        let label = |s: &str| semi(s, 13.0).margin(Thickness::new(0.0, 6.0, 0.0, 4.0));
        StackPanel::new()
            .width(320.0)
            .children((
                semi(t!("music.signal.title"), 15.0).margin(Thickness::new(0.0, 0.0, 0.0, 10.0)),
                StackPanel::new().spacing(8.0).keyed_children([
                    step(t!("music.signal.source"), t!("music.signal.source_value", spec = detailed_spec(t))),
                    step(t!("music.signal.decode"), decode),
                    step(t!("music.signal.output"), match self.outputs.iter().find(|(id, _)| self.output.as_ref() == Some(id)) {
                        Some((_, name)) => t!("music.signal.output_device", name = name),
                        None => t!("music.signal.output_value").into(),
                    }),
                ]),
                Border::new().height(1.0).background(ThemeBrush::CardStroke).margin(Thickness::new(0.0, 14.0, 0.0, 8.0)),
                label(t!("music.signal.rate")),
                StackPanel::new().orientation(Orientation::Horizontal).spacing(6.0).keyed_children(rates),
                label(t!("music.sleep.title")),
                sleep,
                label(t!("music.ab.title")),
                dim(ab_now, 12.0).margin(Thickness::new(0.0, 0.0, 0.0, 4.0)),
                StackPanel::new().orientation(Orientation::Horizontal).spacing(6.0).children((
                    small(t!("music.ab.set_a"), true, Msg::SetA),
                    small(t!("music.ab.set_b"), self.ab.is_some(), Msg::SetB),
                    small(t!("music.ab.cancel"), self.ab.is_some(), Msg::ClearAb),
                )),
                StackPanel::new().orientation(Orientation::Horizontal).spacing(6.0).margin(Thickness::new(0.0, 12.0, 0.0, 0.0)).children((
                    small(t!("music.skip.back"), true, Msg::Skip(-5.0)),
                    small(t!("music.skip.forward"), true, Msg::Skip(5.0)),
                )),
            ))
            .into()
    }

    // ---------------- panel ----------------

    fn lyrics_input(&self, mode: LyricsMode) -> Option<(Shared, Option<(Rc<Vec<Lyrics>>, usize)>, bool, LyricsMode, Reading, bool)> {
        let (p, t) = (self.player.as_ref()?, self.current()?);
        let l = self.lyrics.as_ref().filter(|(id, _)| *id == t.id);
        let loading = l.is_none_or(|(_, v)| v.is_none());
        let v = l.and_then(|(_, v)| v.clone()).filter(|v| !v.is_empty()).map(|v| (v, self.lyric_pick));
        Some((p.clone(), v, loading, mode, self.reading, self.show_tr))
    }

    fn picked_lyrics(&self) -> Option<&Lyrics> {
        let t = self.current()?;
        let (id, v) = self.lyrics.as_ref()?;
        (*id == t.id).then_some(())?;
        v.as_ref()?.get(self.lyric_pick)
    }

    /// 歌詞來源, 日文讀音 and 翻譯, for what the current lyrics offer. `dark` for full-screen lyrics.
    fn lyric_tools(&self, dark: bool, cx: &Cx) -> Vec<KeyedView> {
        let mut out = vec![];
        let Some(l) = self.picked_lyrics() else { return out };
        let fg = |on: bool| -> ResourceOverrides {
            if dark {
                let c = if on { accent() } else { Color::argb(200, 255, 255, 255) };
                full_fill(self.full, flat().set("ButtonForeground", c).set("ButtonForegroundPointerOver", WHITE).set("ButtonForegroundPressed", c))
            } else {
                toggle_colors(on)
            }
        };
        let menu_btn = |key: &str, glyph: &str, name: &str, on: bool, menu: Menu| -> KeyedView {
            KeyedView::new(key.to_string(), Button::new().resource_overrides(fg(on)).automation_name(name.to_string()).content(icon(glyph)).tooltip(name.to_string()).menu(menu))
        };
        if let Some((_, Some(v))) = &self.lyrics {
            if v.len() > 1 {
                let items: Vec<MenuItem> = v.iter().enumerate().map(|(i, x)| MenuItem::item(format!("v{i}"), lyric_source(x))).collect();
                out.push(menu_btn("src", "\u{E8F1}", t!("music.lyrics.source"), false, Menu::new(items, cx.callback(Msg::LyricSource))));
            }
        }
        if l.lines.iter().any(|x| !x.kana.is_empty()) {
            let items: Vec<MenuItem> = Reading::ALL.into_iter().map(|r| MenuItem::item(r.key(), reading_title(r))).collect();
            out.push(menu_btn("kana", "\u{E8D2}", t!("music.lyrics.reading"), self.reading != Reading::Off, Menu::new(items, cx.callback(Msg::ReadingSet))));
        }
        if l.has_translation() {
            out.push(KeyedView::new(
                "tr",
                toggle(self.show_tr, Button::new().resource_overrides(fg(self.show_tr)).automation_name(t!("music.lyrics.translation")).on_click(cx.message(Msg::Translation)).content(icon("\u{F2B7}")).tooltip(t!("music.lyrics.translation"))),
            ));
        }
        out
    }

    /// The column beside the page, as the Mac's inspector: no tabs, the player's buttons pick what it shows.
    fn panel_view(&self, p: Pane, cx: &Cx) -> View {
        let dark = p == Pane::Lyrics; // lyrics sit in a dark room, as on the Mac
        let title = match p {
            Pane::Now if !self.source.is_empty() => self.source.clone(),
            Pane::Now => t!("music.panel.now").to_string(),
            Pane::Lyrics => t!("music.panel.lyrics").to_string(),
            Pane::Queue => t!("music.panel.queue").to_string(),
        };
        let button = |glyph: &str, name: &str, msg: Msg| if dark { self.dark_tool(glyph, name, msg, cx) } else { tool(glyph, name, None, msg, cx) };
        let mut tools = if dark { self.lyric_tools(true, cx) } else { vec![] };
        // As the Mac's: 全螢幕 is on the lyrics; 正在播放 and the queue only close.
        if p == Pane::Lyrics {
            tools.push(KeyedView::new("full", button("\u{E740}", t!("music.full.title"), Msg::Full)));
        }
        // As the Mac's: only 正在播放 has a title and a close button; the lyrics show their tools alone,
        // and the queue starts straight with its list. The player's buttons open and close all three.
        let head: View = match p {
            Pane::Now => {
                tools.push(KeyedView::new("close", button("\u{E711}", t!("common.close"), Msg::ClosePane)));
                Grid::new()
                    .columns([GridLength::STAR, GridLength::Auto])
                    .margin(Thickness::new(18.0, 10.0, 8.0, 2.0))
                    .children((semi(title, 13.0).vertical_alignment(VerticalAlignment::Center), StackPanel::new().grid_column(1).orientation(Orientation::Horizontal).keyed_children(tools)))
                    .into()
            }
            Pane::Lyrics => StackPanel::new().orientation(Orientation::Horizontal).horizontal_alignment(HorizontalAlignment::Right).margin(Thickness::new(0.0, 8.0, 8.0, 0.0)).keyed_children(tools).into(),
            Pane::Queue => View::empty(),
        };
        let body: View = match p {
            Pane::Now => self.now_view(cx),
            Pane::Lyrics => match self.lyrics_input(LyricsMode::Panel) {
                Some(input) => View::component::<LyricsView>(input),
                None => empty(t!("music.panel.idle_title"), t!("music.panel.idle_caption")),
            },
            Pane::Queue => self.queue_view(cx),
        };
        let v = Grid::new().rows([GridLength::Auto, GridLength::STAR]).children((head, Border::new().grid_row(1).content(body)));
        if !dark {
            return v.into();
        }
        // As the Mac's: the cover, blurred, dimmed over black. A 16×16 copy stretched up is the blur.
        let blur: View = match self.current().and_then(|t| t.cover_id()).and_then(|c| self.blurs.get(c)) {
            Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).opacity(0.55).into(),
            None => View::empty(),
        };
        Grid::new().background(Color::rgb(28, 30, 30)).children((blur, v)).into()
    }
    fn now_view(&self, cx: &Cx) -> View {
        let Some(t) = self.current() else {
            return empty(t!("music.panel.idle_title"), t!("music.panel.idle_caption"));
        };
        let inner = PANEL_W - 36.0;
        let title_row = Grid::new().columns([GridLength::STAR, GridLength::Auto]).margin(Thickness::new(0.0, 16.0, 0.0, 0.0)).children((
            StackPanel::new().children((
                TextBlock::new().text(t.title.clone()).font_size(20.0).font_weight(FontWeight::BOLD).text_wrapping(TextWrapping::Wrap).max_lines(2),
                Button::new()
                    .resource_overrides(flat())
                    .on_click(cx.message(Msg::Go(Route::Artist(t.artist_id.clone()))))
                    .content(pad(0.0, 2.0, 0.0, 2.0, text(t.artist.clone(), 14.0).opacity(0.75))),
            )),
            Border::new().grid_column(1).vertical_alignment(VerticalAlignment::Top).content(tool(if t.fav { G_HEART_ON } else { G_HEART }, if t.fav { t!("music.menu.fav_remove") } else { t!("music.menu.fav_add") }, Some(t.fav), Msg::Fav, cx)),
        ));
        // The Mac's format chip: "FLAC · 16-bit / 44.1 kHz · 966 kbps" on a faint fill.
        let dark = theme().1;
        let fill = |a: u8| if dark { Color::argb(a, 255, 255, 255) } else { Color::argb(a, 0, 0, 0) };
        let pill = Border::new()
            .horizontal_alignment(HorizontalAlignment::Left)
            .margin(Thickness::new(0.0, 12.0, 0.0, 0.0))
            .corner_radius(CornerRadius::uniform(6.0))
            .background(fill(20))
            .padding(Thickness::xy(10.0, 5.0))
            .content(text(detailed_spec(t), 11.5).font_weight(FontWeight::MEDIUM).opacity(0.7));
        // The Mac's cards: the text colour at 5.5%, radius 12, 14 apart.
        let card = |key: &str, pad: f64, content: View| KeyedView::new(key.to_string(), Border::new().margin(Thickness::new(0.0, 14.0, 0.0, 0.0)).corner_radius(CornerRadius::uniform(12.0)).background(fill(14)).padding(Thickness::uniform(pad)).content(content));
        let mut cards = vec![];
        if let Some(input) = self.lyrics_input(LyricsMode::Card).filter(|i| i.1.is_some()) {
            cards.push(card(
                "lyrics",
                14.0,
                StackPanel::new()
                    .children((
                        Grid::new().columns([GridLength::STAR, GridLength::Auto]).children((semi(t!("music.panel.lyrics"), 13.0).vertical_alignment(VerticalAlignment::Center), Border::new().grid_column(1).content(link(t!("music.show_all"), Msg::ShowPane(Pane::Lyrics), cx)))),
                        View::component::<LyricsView>(input),
                    ))
                    .into(),
            ));
        }
        if let Some(a) = self.artists.iter().find(|a| a.id == t.artist_id) {
            // The Mac's: a 150-high picture with 關於演出者 on it, then the name, counts and 前往演出者.
            let picture: View = match a.cover_id.as_deref().and_then(|c| self.covers.get(c)) {
                Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).into(),
                None => View::empty(),
            };
            let banner = Grid::new().height(150.0).children((
                Border::new().corner_radius(CornerRadius::new(12.0, 12.0, 0.0, 0.0)).background(fill(10)).content(picture),
                bold(t!("music.panel.about_artist"), 13.0).foreground(WHITE).margin(Thickness::new(14.0, 12.0, 0.0, 0.0)),
            ));
            cards.push(card(
                "artist",
                0.0,
                StackPanel::new()
                    .children((
                        banner,
                        StackPanel::new().spacing(2.0).margin(Thickness::new(14.0, 12.0, 14.0, 14.0)).children((
                            bold(a.name.clone(), 15.0),
                            dim(t!("music.n_songs_albums", songs = a.tracks, albums = a.albums), 12.0),
                            Button::new().margin(Thickness::new(0.0, 10.0, 0.0, 0.0)).on_click(cx.message(Msg::Go(Route::Artist(a.id.clone())))).content(text(t!("music.menu.go_artist"), 12.5)),
                        )),
                    ))
                    .into(),
            ));
        }
        ScrollViewer::new().content(
            StackPanel::new()
                .margin(Thickness::new(18.0, 8.0, 18.0, 18.0))
                .children((self.art(t.cover_id(), inner, 12.0), title_row, pill, StackPanel::new().keyed_children(cards))),
        )
    }

    fn queue_view(&self, cx: &Cx) -> View {
        if self.queue.is_empty() {
            return empty(t!("music.queue.empty_title"), t!("music.queue.empty_caption"));
        }
        let row = |i: usize| -> KeyedView {
            let t = &self.queue[i];
            let on = i == self.at;
            let mut title = text(t.title.clone(), 13.0);
            if on {
                title = title.font_weight(FontWeight::SEMI_BOLD); // the Mac keeps it white, only bolder
            }
            let main = Button::new()
                .horizontal_alignment(HorizontalAlignment::Stretch)
                .horizontal_content_alignment(HorizontalAlignment::Stretch)
                .resource_overrides(flat())
                .automation_name(format!("{}，{}", t.title, t.artist))
                .on_click(cx.message(Msg::Jump(i)))
                .content(hover_area(
                    pad(6.0, 4.0, 40.0, 4.0, Grid::new().columns([GridLength::Auto, GridLength::STAR]).column_spacing(10.0).children((
                        self.art(t.cover_id(), 36.0, 5.0),
                        StackPanel::new().grid_column(1).vertical_alignment(VerticalAlignment::Center).children((title, dim(t.artist.clone(), 12.0))),
                    ))),
                    Msg::QueueHover(i, true),
                    Msg::QueueHover(i, false),
                    cx,
                ));
            // As the song table's: ⋯ shows red under the pointer and stays reachable (blank) otherwise.
            let more = Button::new()
                .horizontal_alignment(HorizontalAlignment::Right)
                .vertical_alignment(VerticalAlignment::Center)
                .resource_overrides(toggle_colors(true))
                .automation_name(t!("music.menu.more"))
                .content(hover_area(icon(G_MORE).opacity(if self.queue_hovered == Some(i) { 1.0 } else { 0.0 }), Msg::QueueHover(i, true), Msg::QueueHover(i, false), cx))
                .menu(self.song_menu(t, &Src::Queue, i, cx));
            KeyedView::new(format!("{i}-{}", t.id), Grid::new().children((main, Border::new().horizontal_alignment(HorizontalAlignment::Right).margin(Thickness::new(0.0, 0.0, 2.0, 0.0)).content(more))))
        };
        let head = |key: &str, s: String, clear: bool| -> KeyedView {
            let button: View = if clear { link(t!("music.queue.clear"), Msg::ClearNext, cx) } else { View::empty() };
            KeyedView::new(key.to_string(), Grid::new().columns([GridLength::STAR, GridLength::Auto]).margin(Thickness::new(6.0, 16.0, 0.0, 6.0)).children((semi(s, 13.0).vertical_alignment(VerticalAlignment::Center), Border::new().grid_column(1).content(button))))
        };
        let mut rows = vec![head("now", t!("music.panel.now").into(), false), row(self.at)];
        let auto = KeyedView::new(
            "auto",
            Border::new().margin(Thickness::new(6.0, 14.0, 0.0, 0.0)).content(ToggleSwitch::new().is_on(self.autoplay).on_toggled(cx.callback(Msg::AutoPlay)).slots([SlotView::new(ToggleSwitchSlot::Header, semi(t!("music.queue.autoplay"), 13.0))])),
        );
        let next_end = (self.at + 1 + self.next_n).min(self.queue.len());
        if self.next_n > 0 {
            rows.push(head("next", t!("music.queue.up_next").into(), true));
            rows.extend((self.at + 1..next_end).map(row));
        }
        if next_end < self.queue.len() {
            let title = if self.source.is_empty() { t!("music.queue.later").to_string() } else { t!("music.queue.from", source = self.source) };
            rows.push(head("later", title, false));
            rows.extend((next_end..self.queue.len()).take(LIMIT).map(row));
        }
        rows.push(auto);
        ScrollViewer::new().content(StackPanel::new().margin(Thickness::new(10.0, 0.0, 10.0, 16.0)).keyed_children(rows))
    }

    // ---------------- full-screen lyrics ----------------

    fn full_view(&self, cx: &Cx) -> View {
        let Some(t) = self.current() else {
            return Border::new().background(Color::rgb(36, 36, 36)).content(Border::new().horizontal_alignment(HorizontalAlignment::Right).vertical_alignment(VerticalAlignment::Top).margin(Thickness::uniform(20.0)).content(self.dark_tool("\u{E711}", t!("music.full.close"), Msg::Full, cx)));
        };
        let white = |s: String, size: f64| text(s, size).foreground(WHITE);
        let lyrics: View = match self.lyrics_input(LyricsMode::Full) {
            Some(input) => View::component::<LyricsView>(input),
            None => View::empty(),
        };
        let mut tools = self.lyric_tools(true, cx);
        tools.push(KeyedView::new("close", self.dark_tool("\u{E70D}", t!("music.full.close"), Msg::Full, cx)));
        // The room takes the cover's colour under 35% black, as the Mac's; a dark grey until it is known.
        let dim = |c: u8| (c as f64 * 0.65).round() as u8;
        let bg = match t.cover_id().and_then(|c| self.tints.get(c)) {
            Some(&(r, g, b)) => Color::rgb(dim(r), dim(g), dim(b)),
            None => Color::rgb(20, 20, 20),
        };
        // As the Mac's: the cover fills the left half at full height and fades into the room. The
        // reactor has no opacity mask, so strips of the room's colour thicken over its right part:
        // clear to 35%, 40% at 65%, 82% at 85%, solid at the edge.
        let fade = |x: f64| -> f64 {
            let pts = [(0.35, 0.0), (0.65, 0.4), (0.85, 0.82), (1.0, 1.0)];
            pts.windows(2).find(|w| x <= w[1].0).map_or(1.0, |w| w[0].1 + (x - w[0].0) / (w[1].0 - w[0].0) * (w[1].1 - w[0].1))
        };
        const STRIPS: usize = 96; // fine enough that no band shows
        let mut cols = vec![GridLength::Star(35.0)];
        cols.extend(std::iter::repeat_n(GridLength::Star(65.0 / STRIPS as f64), STRIPS));
        let strips: Vec<KeyedView> = (0..STRIPS)
            .map(|i| {
                let a = fade(0.35 + (i as f64 + 0.5) / STRIPS as f64 * 0.65);
                KeyedView::new(i.to_string(), Border::new().grid_column(i as i32 + 1).background(Color::argb((a * 255.0).round() as u8, bg.r, bg.g, bg.b)))
            })
            .collect();
        let cover: View = match t.cover_id().and_then(|c| self.covers.get(c)) {
            Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).into(),
            None => View::empty(),
        };
        let left = Grid::new().children((cover, Grid::new().columns(cols).keyed_children(strips)));
        // Lyrics from 44% across and 30% down (as the Mac's), 56 from the right and 70 above the strip.
        let top = Grid::new().columns([GridLength::Star(44.0), GridLength::Star(6.0), GridLength::Star(50.0)]).children((
            Border::new().grid_column_span(2).content(left),
            Border::new().grid_column(1).grid_column_span(2).max_width(760.0).horizontal_alignment(HorizontalAlignment::Left).margin(Thickness::new(0.0, (self.height * 0.3).max(64.0), 56.0, 70.0)).content(lyrics),
            StackPanel::new().grid_column(2).orientation(Orientation::Horizontal).spacing(8.0).horizontal_alignment(HorizontalAlignment::Right).vertical_alignment(VerticalAlignment::Top).margin(Thickness::new(0.0, 14.0, 18.0, 0.0)).keyed_children(tools),
        ));
        let strip = Grid::new().columns([GridLength::STAR, GridLength::Auto, GridLength::STAR]).margin(Thickness::new(24.0, 40.0, 24.0, 14.0)).children((
            StackPanel::new().vertical_alignment(VerticalAlignment::Center).children((white(t.title.clone(), 13.0).font_weight(FontWeight::SEMI_BOLD), white(t.artist.clone(), 12.0).opacity(0.6))),
            StackPanel::new().grid_column(1).orientation(Orientation::Horizontal).spacing(22.0).vertical_alignment(VerticalAlignment::Center).children((
                // Bare, as the Mac's: only the tools at the top sit on a fill.
                self.bare_tool("\u{E892}", t!("music.previous"), Msg::Prev, cx),
                self.bare_tool(if self.playing { G_PAUSE } else { G_PLAY }, if self.playing { t!("music.pause") } else { t!("music.play") }, Msg::Toggle, cx),
                self.bare_tool("\u{E893}", t!("music.next"), Msg::Next, cx),
            )),
            white(detailed_spec(t), 11.0).opacity(0.6).grid_column(2).horizontal_alignment(HorizontalAlignment::Right).vertical_alignment(VerticalAlignment::Center),
        ));
        // The strip sits over the foot of the page; the progress line runs along the very bottom edge.
        // Under it the Mac's soft shade: black thickening to 40% toward the edge, in strips (no gradients).
        const SHADE: usize = 24;
        let shade: Vec<KeyedView> = (0..SHADE)
            .map(|i| {
                let a = ((i as f64 + 0.5) / SHADE as f64).powf(1.5) * 102.0;
                KeyedView::new(i.to_string(), Border::new().grid_row(i as i32).background(Color::argb(a.round() as u8, 0, 0, 0)))
            })
            .collect();
        let foot = Grid::new().vertical_alignment(VerticalAlignment::Bottom).rows([GridLength::Auto, GridLength::Auto]).children((
            Grid::new().grid_row_span(2).rows(vec![GridLength::STAR; SHADE]).keyed_children(shade),
            strip,
            Border::new().grid_row(1).height(2.0).content(self.clock(Some(WHITE), cx)),
        ));
        Border::new().background(bg).content(Grid::new().children((top, foot)))
    }

    /// Full-screen's transport: white icons with no fill behind them, as the Mac's.
    fn bare_tool(&self, glyph: &str, name: &str, msg: Msg, cx: &Cx) -> View {
        let c = Color::argb(220, 255, 255, 255);
        Button::new()
            .resource_overrides(flat().set("ButtonForeground", c).set("ButtonForegroundPointerOver", WHITE).set("ButtonForegroundPressed", c))
            .automation_name(name.to_string())
            .on_click(cx.message(msg))
            .content(icon(glyph))
            .tooltip(name.to_string())
    }

    /// A round icon button for the dark full-screen view.
    fn dark_tool(&self, glyph: &str, name: &str, msg: Msg, cx: &Cx) -> View {
        let c = Color::argb(220, 255, 255, 255);
        Button::new()
            .resource_overrides(full_fill(self.full, flat().set("ButtonForeground", c).set("ButtonForegroundPointerOver", WHITE).set("ButtonForegroundPressed", c)))
            .automation_name(name.to_string())
            .on_click(cx.message(msg))
            .content(icon(glyph))
            .tooltip(name.to_string())
    }

    // ---------------- dialogs ----------------
}

/// Full-screen's buttons, as the Mac's: white at 14% behind the icon. The lyrics column's stay bare.
fn full_fill(full: bool, o: ResourceOverrides) -> ResourceOverrides {
    if !full {
        return o;
    }
    o.set("ButtonBackground", Color::argb(36, 255, 255, 255)).set("ButtonBackgroundPointerOver", Color::argb(56, 255, 255, 255)).set("ButtonBackgroundPressed", Color::argb(28, 255, 255, 255))
}

impl Music {

    fn dialog_view(&self, cx: &Cx) -> View {
        let (title, primary, body): (&str, &str, View) = match &self.dialog {
            Dialog::None => return View::empty(),
            Dialog::NewPlaylist(_) | Dialog::Rename(_) => {
                let new = matches!(self.dialog, Dialog::NewPlaylist(_));
                (
                    if new { t!("music.playlist.new") } else { t!("music.playlist.rename") },
                    if new { t!("common.create") } else { t!("music.playlist.save") },
                    TextBox::new().placeholder_text(t!("music.playlist.name")).text(self.dialog_text.clone()).on_text_changed(cx.callback(Msg::DialogText)).into(),
                )
            }
            Dialog::Delete(_) => (t!("music.playlist.delete_confirm"), t!("music.playlist.delete_action"), TextBlock::new().text(t!("music.playlist.delete_note")).text_wrapping(TextWrapping::Wrap).into()),
        };
        let needs_name = !matches!(self.dialog, Dialog::Delete(_));
        ContentDialog::new()
            .is_open(true)
            .title(title)
            .primary_button_text(primary)
            .close_button_text(t!("common.cancel"))
            .is_primary_button_enabled(!needs_name || !self.dialog_text.trim().is_empty())
            .on_closed(cx.callback(Msg::DialogClosed))
            .content(body)
    }
}