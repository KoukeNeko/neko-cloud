//! Pieces the pages share: text styles, headings, cards, the song table and its ⋯ menu, and the
//! words for things the shared model names in Chinese.

use super::*;

pub type Cx = ViewContext<Music>;

pub const WHITE: Color = Color::rgb(255, 255, 255);
/// 早晨 … 週末, as the server keys them.
pub const SLOTS: [&str; 5] = ["morning", "afternoon", "evening", "night", "weekend"];
/// Card tints, the Mac's pink, blue, orange, green, purple and teal.
pub const TINTS: [Color; 6] = [
    Color::rgb(0xc2, 0x3a, 0x6c),
    Color::rgb(0x2f, 0x6f, 0xc4),
    Color::rgb(0xc4, 0x63, 0x1c),
    Color::rgb(0x3b, 0x8a, 0x3e),
    Color::rgb(0x7a, 0x4c, 0xc2),
    Color::rgb(0x1f, 0x86, 0x86),
];

// ---------------- words ----------------

pub fn slot_title(key: &str) -> &'static str {
    match key {
        "morning" => t!("music.slot.morning"),
        "afternoon" => t!("music.slot.afternoon"),
        "evening" => t!("music.slot.evening"),
        "night" => t!("music.slot.night"),
        _ => t!("music.slot.weekend"),
    }
}

pub fn list_title(l: List) -> &'static str {
    match l {
        List::All => t!("music.songs.title"),
        List::Top => t!("music.top.title"),
        List::Recent => t!("music.recent.title"),
        List::HiRes => t!("music.hires.title"),
    }
}

pub fn format_title(f: Format) -> &'static str {
    match f {
        Format::All => t!("music.format.all"),
        Format::HiRes => t!("music.format.hires"),
        Format::Lossless => t!("music.format.lossless"),
        Format::Flac => "FLAC",
        Format::Alac => "ALAC",
        Format::Pcm => "WAV / AIFF",
        Format::Dsd => "DSD",
    }
}

pub fn format_from(label: &str) -> Format {
    Format::ALL.into_iter().find(|f| format_title(*f) == label).unwrap_or(Format::All)
}

pub fn reading_title(r: Reading) -> &'static str {
    match r {
        Reading::Off => t!("music.reading.off"),
        Reading::Hiragana => t!("music.reading.hiragana"),
        Reading::Katakana => t!("music.reading.katakana"),
    }
}

pub fn lyric_source(l: &Lyrics) -> String {
    match l.source.as_str() {
        "local" => t!("music.lyrics.source_local").to_string(),
        "kugou" => t!("music.lyrics.source_kugou").to_string(),
        "qq" => t!("music.lyrics.source_qq").to_string(),
        "netease" => t!("music.lyrics.source_netease").to_string(),
        _ => l.source_name().map(String::from).unwrap_or_else(|| l.source.clone()),
    }
}

/// A mix's kind, name and subtitle (the model words them in Chinese for the Linux app).
pub fn mix_text(m: &Mix) -> (String, String, String) {
    if m.tint == "green" {
        return (t!("music.mix.unplayed").to_string(), t!("music.mix.rediscover").to_string(), t!("music.mix.unplayed_count", n = m.tracks.len()));
    }
    let mut counts: HashMap<&str, usize> = HashMap::new();
    for t in m.tracks.iter().filter(|t| !t.artist.is_empty()) {
        *counts.entry(&t.artist).or_default() += 1;
    }
    let mut list: Vec<(&str, usize)> = counts.iter().map(|(a, n)| (*a, *n)).collect();
    list.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    let top = list.iter().take(3).map(|(a, _)| *a).collect::<Vec<_>>().join(t!("music.list_sep"));
    let sub = if counts.len() > 3 { t!("music.mix.and_more", names = top) } else { top };
    (t!("music.mix.daily").to_string(), m.name.clone(), sub)
}

/// "2 小時 48 分鐘" or "24 分鐘"
pub fn length(ms: i64) -> String {
    let m = ms / 60000;
    if m >= 60 { t!("music.length.hours", h = m / 60, m = m % 60) } else { t!("music.length.minutes", m = m.max(1)) }
}

pub fn mmss(secs: f64) -> String {
    let s = secs.max(0.0) as i64;
    format!("{}:{:02}", s / 60, s % 60)
}

fn ymd(iso: &str) -> Option<(i64, i64, i64)> {
    let mut p = iso.get(..10)?.splitn(3, '-').map(|x| x.parse::<i64>().ok());
    Some((p.next()??, p.next()??, p.next()??))
}

/// 2021年1月6日
pub fn release(iso: &str) -> Option<String> {
    let (y, m, d) = ymd(iso)?;
    Some(t!("music.date.full", y = y, m = m, d = d))
}

/// 加入日期: 11月28日 this year, 2024/11/28 before.
pub fn added(iso: &str) -> String {
    let Some((y, m, d)) = ymd(iso) else { return String::new() };
    if y == local_now().wYear as i64 { t!("music.date.short", m = m, d = d) } else { t!("music.date.year", y = y, m = m, d = d) }
}

/// 標準音質 / 無損 / 高解析度無損, as the transport says it.
pub fn quality(t: &Track) -> &'static str {
    if is_hires(&t.codec, t.bit_depth, t.sample_rate) {
        t!("music.quality.hires")
    } else if is_lossless(&t.codec) {
        t!("music.quality.lossless")
    } else {
        t!("music.quality.standard")
    }
}

/// "24/96" for hi-res lossless files; nothing for CD quality or lossy ones.
pub fn hires_chip(t: &Track) -> Option<String> {
    is_lossless(&t.codec).then(|| t.hires_badge()).flatten()
}

// ---------------- clock ----------------

pub fn local_now() -> windows::Win32::Foundation::SYSTEMTIME {
    unsafe { windows::Win32::System::SystemInformation::GetLocalTime() }
}

/// Days since 1970-01-01 for a date (Howard Hinnant's days_from_civil).
pub fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let doy = (153 * ((m + 9) % 12) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}

/// Today's local day number, so 為你製作 turns over at local midnight.
pub fn today() -> i64 {
    let n = local_now();
    days_from_civil(n.wYear as i64, n.wMonth as i64, n.wDay as i64)
}

/// 早安 05–10:59, 午安 11–17:59, 晚安 otherwise.
pub fn greeting() -> &'static str {
    match local_now().wHour {
        5..=10 => t!("music.home.morning"),
        11..=17 => t!("music.home.afternoon"),
        _ => t!("music.home.evening"),
    }
}

/// The IANA zone ("Asia/Taipei") the server buckets play times in.
pub fn time_zone() -> String {
    windows::Globalization::Calendar::new().and_then(|c| c.GetTimeZone()).map(|z| z.to_string()).unwrap_or_else(|_| "UTC".into())
}

// ---------------- theme ----------------

/// (accent, dark): the accent as text reads on this theme, and whether the theme is dark.
/// shortcut: read once at start; a theme switch while open keeps the old tint until restart.
pub fn theme() -> (Color, bool) {
    use std::sync::OnceLock;
    use windows::UI::ViewManagement::{UIColorType, UISettings};
    static T: OnceLock<((u8, u8, u8), bool)> = OnceLock::new();
    let ((r, g, b), dark) = *T.get_or_init(|| {
        let read = || -> windows::core::Result<((u8, u8, u8), bool)> {
            let s = UISettings::new()?;
            let dark = match forced_theme() {
                Some(WindowTheme::Light) => false,
                Some(_) => true,
                None => s.GetColorValue(UIColorType::Foreground)?.R > 128,
            };
            let c = s.GetColorValue(if dark { UIColorType::AccentLight2 } else { UIColorType::AccentDark1 })?;
            Ok(((c.R, c.G, c.B), dark))
        };
        read().unwrap_or(((0x4c, 0xc2, 0xff), true))
    });
    (Color::rgb(r, g, b), dark)
}

/// Music's red, as the Mac app and Music.app use, in place of the system accent.
pub fn accent() -> Color {
    Color::rgb(250, 45, 72)
}

/// An accent button in music's red (overrides only reach a button's own template).
pub fn red_button() -> ResourceOverrides {
    let (c, hover, press) = (accent(), Color::rgb(255, 75, 99), Color::rgb(214, 36, 60));
    ResourceOverrides::new()
        .set("AccentButtonBackground", c)
        .set("AccentButtonBackgroundPointerOver", hover)
        .set("AccentButtonBackgroundPressed", press)
        .set("AccentButtonBorderBrush", c)
        .set("AccentButtonBorderBrushPointerOver", hover)
        .set("AccentButtonBorderBrushPressed", press)
        .set("AccentButtonForeground", WHITE)
        .set("AccentButtonForegroundPointerOver", WHITE)
        .set("AccentButtonForegroundPressed", WHITE)
}

/// NEKO_THEME=light or dark draws the app in that theme whatever Windows uses (for checking both).
pub fn forced_theme() -> Option<WindowTheme> {
    match std::env::var("NEKO_THEME").ok()?.as_str() {
        "light" => Some(WindowTheme::Light),
        "dark" => Some(WindowTheme::Dark),
        _ => None,
    }
}

/// A faint fill for odd table rows and the like.
pub fn faint() -> Color {
    if theme().1 { Color::argb(10, 255, 255, 255) } else { Color::argb(10, 0, 0, 0) }
}

/// A chromeless button that takes the colour overrides. WinUI's SubtleButtonStyle reads its
/// resources once (and crashes when ControlCornerRadius is overridden), so flat buttons are
/// default buttons made transparent instead.
pub fn flat() -> ResourceOverrides {
    let clear = Color::transparent();
    let (hover, press) = if theme().1 { (Color::argb(15, 255, 255, 255), Color::argb(10, 255, 255, 255)) } else { (Color::argb(10, 0, 0, 0), Color::argb(6, 0, 0, 0)) };
    ResourceOverrides::new()
        .set("ButtonBackground", clear)
        .set("ButtonBackgroundPointerOver", hover)
        .set("ButtonBackgroundPressed", press)
        .set("ButtonBackgroundDisabled", clear)
        .set("ButtonBorderBrush", clear)
        .set("ButtonBorderBrushPointerOver", clear)
        .set("ButtonBorderBrushPressed", clear)
        .set("ButtonBorderBrushDisabled", clear)
}

/// Icon colour for a toggle: the accent when on, the secondary text colour when off.
pub fn toggle_colors(on: bool) -> ResourceOverrides {
    let c = if on {
        accent()
    } else if theme().1 {
        Color::argb(170, 255, 255, 255)
    } else {
        Color::argb(170, 0, 0, 0)
    };
    flat()
        .set("ButtonForeground", c)
        .set("ButtonForegroundPointerOver", c)
        .set("ButtonForegroundPressed", c)
}

/// Button content with padding (l, t, r, b) in place of the button's own 11/5/11/6, which
/// resource overrides can't change (the style reads ButtonPadding once).
pub fn pad(l: f64, t: f64, r: f64, b: f64, v: impl Into<View>) -> View {
    Border::new().margin(Thickness::new(l - 11.0, t - 5.0, r - 11.0, b - 6.0)).content(v)
}

// ---------------- text ----------------

pub fn icon(glyph: &str) -> FontIcon {
    FontIcon::new().glyph(glyph.to_string())
}

pub fn text(s: impl Into<String>, size: f64) -> TextBlock {
    TextBlock::new().text(s.into()).font_size(size).text_trimming(TextTrimming::CharacterEllipsis)
}

pub fn semi(s: impl Into<String>, size: f64) -> TextBlock {
    text(s, size).font_weight(FontWeight::SEMI_BOLD)
}

pub fn bold(s: impl Into<String>, size: f64) -> TextBlock {
    text(s, size).font_weight(FontWeight::BOLD)
}

pub fn dim(s: impl Into<String>, size: f64) -> TextBlock {
    text(s, size).opacity(0.6)
}

/// The page title, with a count beside it ("128 張").
pub fn page_title(title: &str, count: Option<String>) -> View {
    let count: View = match count {
        Some(c) => dim(c, 13.0).vertical_alignment(VerticalAlignment::Bottom).margin(Thickness::new(0.0, 0.0, 0.0, 7.0)).into(),
        None => View::empty(),
    };
    StackPanel::new().orientation(Orientation::Horizontal).spacing(10.0).margin(Thickness::new(0.0, 6.0, 0.0, 18.0)).children((bold(title, 30.0), count)).into()
}

/// A section heading, with 顯示全部 on the right when there's more.
pub fn section(title: &str, more: Option<Msg>, cx: &Cx) -> View {
    let link: View = match more {
        Some(m) => link(t!("music.show_all"), m, cx),
        None => View::empty(),
    };
    Grid::new()
        .columns([GridLength::STAR, GridLength::Auto])
        .margin(Thickness::new(0.0, 34.0, 0.0, 12.0))
        .children((bold(title, 19.0), Border::new().grid_column(1).vertical_alignment(VerticalAlignment::Bottom).content(link)))
        .into()
}

pub fn link(s: &str, msg: Msg, cx: &Cx) -> View {
    Button::new()
        .resource_overrides(flat())
        .on_click(cx.message(msg))
        .content(dim(s, 12.5))
}

/// A sort or filter chip, as the Mac's: the chosen one filled with the text colour, its label in the
/// page's colour.
pub fn chip(s: &str, on: bool, msg: Msg, cx: &Cx) -> View {
    let b = Button::new().on_click(cx.message(msg));
    if !on {
        return b.content(text(s, 12.0)).into();
    }
    let (fill, label) = if theme().1 { (Color::rgb(235, 235, 235), Color::rgb(32, 33, 33)) } else { (Color::rgb(30, 30, 30), WHITE) };
    let mut o = ResourceOverrides::new();
    for state in ["", "PointerOver", "Pressed"] {
        o = o.set(&format!("ButtonBackground{state}"), fill).set(&format!("ButtonBorderBrush{state}"), fill).set(&format!("ButtonForeground{state}"), label);
    }
    toggle(true, b.resource_overrides(o).content(text(s, 12.0).font_weight(FontWeight::SEMI_BOLD)))
}

/// A page title with its count, and `right` (format menu, sort chips) at the far side of the row.
pub fn title_bar(title: &str, count: Option<String>, right: View) -> View {
    Grid::new()
        .columns([GridLength::STAR, GridLength::Auto])
        .children((page_title(title, count), Border::new().grid_column(1).vertical_alignment(VerticalAlignment::Center).margin(Thickness::new(0.0, 0.0, 0.0, 12.0)).content(right)))
        .into()
}

/// A bare icon button: `on` tints it as a toggle, None leaves the usual colour.
pub fn tool(glyph: &str, name: &str, on: Option<bool>, msg: Msg, cx: &Cx) -> View {
    let b = Button::new().automation_name(name.to_string()).on_click(cx.message(msg)).resource_overrides(on.map_or_else(flat, toggle_colors));
    let b = b.content(icon(glyph)).tooltip(name.to_string());
    match on {
        Some(on) => toggle(on, b),
        None => b,
    }
}

/// A toggle's button, remounted when it flips: WinUI reads a button's colours when its visual state
/// changes, not when its resources do, so an updated tint would wait for the pointer.
pub fn toggle(on: bool, b: impl Into<View>) -> View {
    if on { Border::new().content(b).into() } else { b.into() }
}

/// An icon button that opens `menu` on click.
pub fn menu_tool(glyph: &str, name: &str, menu: Menu) -> View {
    Button::new()
        .resource_overrides(flat())
        .automation_name(name.to_string())
        .content(icon(glyph))
        .tooltip(name.to_string())
        .menu(menu)
}

/// Reports the pointer coming and going over `v`. It sits inside a button's content: a button
/// marks pointer events handled, so a Border around the button never hears of them.
pub fn hover_area(v: impl Into<View>, enter: Msg, leave: Msg, cx: &Cx) -> View {
    Border::new()
        .background(Color::transparent()) // hit-testable all over, not only on its text
        .on_pointer_entered(cx.callback(move |_: PointerEventInfo| enter.clone()))
        .on_pointer_exited(cx.callback(move |_: PointerEventInfo| leave.clone()))
        .content(v)
        .into()
}

/// The mark on a menu's chosen items (the reactor's menus have no check items).
pub const CHECK: &str = "✓ ";

/// A library in the 音樂來源 menu: its name and how many songs it holds.
pub fn source_label(l: &MusicLibrary) -> String {
    t!("music.source.lib", name = l.name, n = l.tracks)
}

/// A labelled button with an icon: 播放, 隨機播放 and the like.
pub fn action(glyph: &str, s: &str, accent: bool, enabled: bool, msg: Msg, cx: &Cx) -> View {
    Button::new()
        .style(if accent { ButtonStyle::Accent } else { ButtonStyle::Default })
        // The plain one has the Mac's red label too.
        .resource_overrides(red_button().set("ButtonForeground", self::accent()).set("ButtonForegroundPointerOver", self::accent()).set("ButtonForegroundPressed", self::accent()))
        .is_enabled(enabled)
        .on_click(cx.message(msg))
        .content(StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((icon(glyph), text(s, 14.0))))
}

/// "Nothing here" in the middle of a page.
pub fn empty(title: &str, caption: &str) -> View {
    StackPanel::new()
        .spacing(6.0)
        .horizontal_alignment(HorizontalAlignment::Center)
        .margin(Thickness::new(0.0, 96.0, 0.0, 0.0))
        .children((
            icon("\u{E8D6}").horizontal_alignment(HorizontalAlignment::Center).opacity(0.4).margin(Thickness::new(0.0, 0.0, 0.0, 8.0)),
            semi(title, 17.0).horizontal_alignment(HorizontalAlignment::Center),
            dim(caption, 13.0).horizontal_alignment(HorizontalAlignment::Center),
        ))
        .into()
}

pub const G_PLAY: &str = "\u{E768}";
pub const G_PAUSE: &str = "\u{E769}";
pub const G_SHUFFLE: &str = "\u{E8B1}";
pub const G_HEART: &str = "\u{EB51}";
pub const G_HEART_ON: &str = "\u{EB52}";
pub const G_MORE: &str = "\u{E712}";
pub const G_NOTE: &str = "\u{E8D6}";
pub const G_RADIO: &str = "\u{E93E}";

// ---------------- cards and tables ----------------

/// A keyed grid cell.
pub type Tile = (String, View);

pub struct Card {
    pub key: String,
    pub art: View,
    pub title: String,
    pub sub: String,
    pub center: bool,
    pub msg: Msg,
}

impl Music {
    /// A cover, or the note placeholder until it arrives.
    pub fn art(&self, id: Option<&str>, w: f64, radius: f64) -> View {
        let inner: View = match id.and_then(|c| self.covers.get(c)) {
            Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).into(),
            None => icon(G_NOTE).opacity(0.35).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center).into(),
        };
        Border::new().width(w).height(w).corner_radius(CornerRadius::uniform(radius)).background(ThemeBrush::CardBackground).content(inner)
    }

    /// A cover card: the art, the title 9 below it in 13 semibold, the subtitle in 12.
    pub fn card(&self, c: Card, w: f64, cx: &Cx) -> Tile {
        let align = if c.center { HorizontalAlignment::Center } else { HorizontalAlignment::Left };
        let empty_title = c.title.is_empty();
        let b = Button::new()
            .width(w)
            .resource_overrides(flat())
            .horizontal_content_alignment(HorizontalAlignment::Stretch)
            .automation_name(format!("{} {}", c.title, c.sub))
            .on_click(cx.message(c.msg))
            .content(pad(0.0, 0.0, 0.0, 0.0, StackPanel::new().children((
                c.art,
                if c.title.is_empty() { View::empty() } else { semi(c.title, 13.0).horizontal_alignment(align).margin(Thickness::new(0.0, 9.0, 0.0, 0.0)).into() },
                dim(c.sub, 12.0).horizontal_alignment(align).margin(Thickness::new(0.0, if empty_title { 9.0 } else { 2.0 }, 0.0, 4.0)),
            ))));
        (c.key, b)
    }

    pub fn album_card(&self, a: &Album, w: f64, cx: &Cx) -> Tile {
        let sub = if a.artist.is_empty() { t!("music.unknown_artist").to_string() } else { a.artist.clone() };
        self.card(Card { key: a.id.clone(), art: self.art(a.cover_id.as_deref(), w, 10.0), title: a.title.clone(), sub, center: false, msg: Msg::Go(Route::Album(a.id.clone())) }, w, cx)
    }

    pub fn artist_card(&self, a: &Artist, w: f64, cx: &Cx) -> Tile {
        self.card(
            Card { key: a.id.clone(), art: self.art(a.cover_id.as_deref(), w, w / 2.0), title: a.name.clone(), sub: t!("music.n_songs", n = a.tracks), center: true, msg: Msg::Go(Route::Artist(a.id.clone())) },
            w,
            cx,
        )
    }

    /// A mix or station: the cover darkened at the bottom over a tint strip, its kind and name on it.
    pub fn mix_card(&self, key: String, kind: &str, name: &str, sub: String, tint: Color, cover: Option<&str>, msg: Msg, w: f64, cx: &Cx) -> Tile {
        let art = Grid::new().width(w).height(w).children((
            self.art(cover, w, 10.0),
            Border::new()
                .vertical_alignment(VerticalAlignment::Bottom)
                .corner_radius(CornerRadius::new(0.0, 0.0, 10.0, 10.0))
                .background(Color::argb(170, 0, 0, 0))
                .border_thickness(Thickness::new(0.0, 0.0, 0.0, 4.0))
                .border_brush(tint)
                .padding(Thickness::new(12.0, 10.0, 12.0, 10.0))
                .content(StackPanel::new().children((
                    text(kind, 10.5).foreground(WHITE).opacity(0.85),
                    bold(name, 17.0).foreground(WHITE),
                ))),
        ));
        self.card(Card { key, art: art.into(), title: String::new(), sub, center: false, msg }, w, cx)
    }

    /// Cards in rows of `n`, 18 apart and 22 between rows.
    pub fn grid(&self, cards: Vec<Tile>, n: usize) -> View {
        let rows = cards.len().div_ceil(n);
        let kids: Vec<KeyedView> = cards
            .into_iter()
            .enumerate()
            .map(|(i, (k, v))| KeyedView::new(k, Border::new().grid_row((i / n) as i32).grid_column((i % n) as i32).content(v)))
            .collect();
        Grid::new()
            .columns(vec![GridLength::STAR; n])
            .rows(vec![GridLength::Auto; rows.max(1)])
            .column_spacing(18.0)
            .row_spacing(22.0)
            .keyed_children(kids)
    }

    pub fn more(&self, total: usize, cx: &Cx) -> View {
        if total <= self.limit {
            return View::empty();
        }
        Border::new()
            .margin(Thickness::new(0.0, 16.0, 0.0, 0.0))
            .content(Button::new().on_click(cx.message(Msg::More)).content(t!("music.more", n = total - self.limit)))
    }

    /// A song row's ⋯ button: red under the pointer and blank otherwise, as the Mac's. Only its icon
    /// hides, so Tab, screen readers and a tap still reach it (the reactor has no right-click menus).
    fn more_button(&self, t: &Track, src: &Src, i: usize, shown: bool, cx: &Cx) -> View {
        Button::new()
            .vertical_alignment(VerticalAlignment::Center)
            .resource_overrides(toggle_colors(true))
            .automation_name(t!("music.menu.more"))
            .content(hover_area(icon(G_MORE).opacity(if shown { 1.0 } else { 0.0 }), Msg::Hover(i, true), Msg::Hover(i, false), cx))
            .menu(self.song_menu(t, src, i, cx))
            .into()
    }

    /// A song's ⋯ menu. The menu reports the label picked; Msg::RowMenu acts on it.
    pub fn song_menu(&self, t: &Track, src: &Src, i: usize, cx: &Cx) -> Menu {
        let mut items = vec![
            MenuItem::item("fav", if t.fav { t!("music.menu.fav_remove") } else { t!("music.menu.fav_add") }),
            MenuItem::item("next", t!("music.menu.play_next")),
            self.playlist_submenu(),
            MenuItem::separator("s1"),
            MenuItem::item("album", t!("music.menu.go_album")),
            MenuItem::item("artist", t!("music.menu.go_artist")),
        ];
        match src {
            Src::Queue => items.extend([MenuItem::separator("s2"), MenuItem::item("rmq", t!("music.menu.remove_queue"))]),
            Src::Playlist if t.item_id.is_some() => items.extend([MenuItem::separator("s2"), MenuItem::item("rmp", t!("music.menu.remove_playlist"))]),
            _ => {}
        }
        let src = src.clone();
        Menu::new(items, cx.callback(move |label: String| Msg::RowMenu(label, src.clone(), i)))
    }

    /// 加入播放清單 ▸ 新播放清單…, then each playlist.
    pub fn playlist_submenu(&self) -> MenuItem {
        let mut items = vec![MenuItem::item("new", t!("music.menu.new_playlist"))];
        if !self.playlists.is_empty() {
            items.push(MenuItem::separator("s"));
        }
        items.extend(self.playlists.iter().map(|p| MenuItem::item(format!("pl-{}", p.id), p.name.clone())));
        MenuItem::submenu("add", t!("music.menu.add_to_playlist"), items)
    }

    /// The song table, as the Mac's: #, 歌曲 (cover, title, hi-res chip), 演出者, 專輯, 加入日期,
    /// 播放次數, the heart and ⋯, 時間. Columns drop as the page narrows.
    pub fn table(&self, list: &[Track], src: Src, opts: TableOpts, cx: &Cx) -> View {
        let w = self.page_width();
        let wide = w >= 760.0;
        let show_album = opts.album && w >= 600.0;
        let show_added = opts.added && wide;
        // As the Mac's: kept beside the side panel too, once any song has been played.
        let show_plays = opts.plays && w >= 600.0 && list.iter().any(|t| t.plays() > 0);
        // As the Mac's: a sortable list (歌曲) has no # column; the cover leads instead.
        let numbers = !opts.sortable;
        let o = numbers as i32; // the 歌曲 column
        let mut cols = if numbers { vec![GridLength::Pixel(36.0), GridLength::Star(2.0)] } else { vec![GridLength::Star(2.0)] };
        if opts.artist {
            cols.push(GridLength::STAR);
        }
        if show_album {
            cols.push(GridLength::STAR);
        }
        if show_added {
            cols.push(GridLength::Pixel(70.0));
        }
        if show_plays {
            cols.push(GridLength::Pixel(52.0));
        }
        cols.push(GridLength::Pixel(80.0)); // heart and ⋯
        cols.push(GridLength::Pixel(46.0));
        let last = cols.len() as i32 - 1;
        let now = self.current().map(|t| t.id.clone());
        // Header
        let sort = |c: SortCol, s: &str, col: i32| -> KeyedView {
            // Numbers line up on the right, titles and names on the left (as the Mac's).
            let side = if c == SortCol::Time { HorizontalAlignment::Right } else { HorizontalAlignment::Left };
            let mark = match self.song_sort {
                Some((x, asc)) if x == c => if asc { " ↑" } else { " ↓" },
                _ => "",
            };
            let v: View = if opts.sortable {
                Button::new()
                    .grid_column(col)
                    .resource_overrides(flat())
                    .margin(Thickness::new(-4.0, 0.0, 0.0, 0.0))
                    .horizontal_alignment(side)
                    .on_click(cx.message(Msg::SongSort(c)))
                    .content(pad(4.0, 2.0, 4.0, 2.0, dim(format!("{s}{mark}"), 12.0)))
            } else {
                dim(s, 12.0).grid_column(col).horizontal_alignment(side).vertical_alignment(VerticalAlignment::Center).into()
            };
            KeyedView::new(s.to_string(), v)
        };
        let mut head = vec![sort(SortCol::Title, t!("music.col.song"), o)];
        if numbers {
            head.push(KeyedView::new("#", dim("#", 12.0).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center)));
        }
        let mut c = o + 1;
        if opts.artist {
            head.push(sort(SortCol::Artist, t!("music.col.artist"), c));
            c += 1;
        }
        if show_album {
            head.push(sort(SortCol::Album, t!("music.col.album"), c));
            c += 1;
        }
        if show_added {
            head.push(sort(SortCol::Added, t!("music.col.added"), c));
            c += 1;
        }
        if show_plays {
            head.push(KeyedView::new("plays", dim(t!("music.col.plays"), 12.0).grid_column(c).horizontal_alignment(HorizontalAlignment::Right).vertical_alignment(VerticalAlignment::Center)));
        }
        head.push(sort(SortCol::Time, t!("music.col.time"), last));
        // A hairline under the column titles, as the Mac's.
        let header = Border::new()
            .margin(Thickness::new(0.0, 0.0, 0.0, 4.0))
            .border_thickness(Thickness::new(0.0, 0.0, 0.0, 1.0))
            .border_brush(ThemeBrush::CardStroke)
            .content(Grid::new().columns(cols.clone()).column_spacing(12.0).height(30.0).margin(Thickness::xy(8.0, 0.0)).keyed_children(head));

        let mut rows: Vec<KeyedView> = vec![KeyedView::new("head", header)];
        for (i, t) in list.iter().take(self.limit).enumerate() {
            let on = now.as_deref() == Some(t.id.as_str());
            let lead: View = if on {
                // The Mac's red speaker on the playing song; as there, it pauses and resumes. (A button,
                // since only a button's resources colour a glyph.)
                Button::new()
                    .horizontal_alignment(HorizontalAlignment::Center)
                    .resource_overrides(toggle_colors(true))
                    .automation_name(if self.playing { t!("music.pause") } else { t!("music.play") })
                    .on_click(cx.message(Msg::Toggle))
                    .content(pad(4.0, 2.0, 4.0, 2.0, icon(if self.playing { "\u{E995}" } else { "\u{E992}" })))
                    .into()
            } else {
                let n = if opts.track_numbers && t.track > 0 { t.track as usize } else { i + 1 };
                dim(n.to_string(), 13.0).horizontal_alignment(HorizontalAlignment::Center).into()
            };
            let mut title = text(t.title.clone(), 13.0);
            if on {
                title = title.foreground(accent()).font_weight(FontWeight::SEMI_BOLD);
            }
            // The Mac's hi-res badge: right after the title, 10 semibold on a faint fill.
            let chip: View = match hires_chip(t) {
                Some(c) => Border::new()
                    .vertical_alignment(VerticalAlignment::Center)
                    .corner_radius(CornerRadius::uniform(4.0))
                    .background(if theme().1 { Color::argb(30, 255, 255, 255) } else { Color::argb(20, 0, 0, 0) })
                    .padding(Thickness::xy(5.0, 1.0))
                    .content(text(c, 10.0).font_weight(FontWeight::SEMI_BOLD).opacity(0.7)),
                None => View::empty(),
            };
            // The artist goes under the title only when it isn't the album's own.
            let byline: View = if opts.byline && !t.artist.is_empty() && t.artist != opts.album_artist {
                dim(t.artist.clone(), 12.0).into()
            } else {
                View::empty()
            };
            let head = StackPanel::new().orientation(Orientation::Horizontal).spacing(6.0).children((title, chip));
            let words = StackPanel::new().vertical_alignment(VerticalAlignment::Center).children((head, byline));
            let song: View = if opts.covers {
                Grid::new()
                    .grid_column(o)
                    .columns([GridLength::Auto, GridLength::STAR])
                    .column_spacing(10.0)
                    .children((self.art(t.cover_id(), 34.0, 5.0), Border::new().grid_column(1).vertical_alignment(VerticalAlignment::Center).content(words)))
                    .into()
            } else {
                Border::new().grid_column(o).content(words).into()
            };
            let mut cells = vec![KeyedView::new("t", song)];
            if numbers {
                cells.push(KeyedView::new("n", Border::new().vertical_alignment(VerticalAlignment::Center).content(lead)));
            }
            let mut c = o + 1;
            // The playing song's whole row is red, as the Mac's.
            let cell = |s: String, col: i32| {
                let v = text(s, 13.0).grid_column(col).vertical_alignment(VerticalAlignment::Center);
                if on { v.foreground(accent()) } else { v.opacity(0.6) }
            };
            if opts.artist {
                cells.push(KeyedView::new("a", cell(t.artist.clone(), c)));
                c += 1;
            }
            if show_album {
                cells.push(KeyedView::new("al", cell(t.album.clone(), c)));
                c += 1;
            }
            if show_added {
                cells.push(KeyedView::new("ad", cell(added(&t.added_at), c)));
                c += 1;
            }
            if show_plays {
                cells.push(KeyedView::new("p", cell(t.plays().to_string(), c).horizontal_alignment(HorizontalAlignment::Right)));
            }
            cells.push(KeyedView::new("d", cell(mmss(t.duration_ms as f64 / 1000.0), last).horizontal_alignment(HorizontalAlignment::Right)));
            let body = Grid::new().columns(cols.clone()).column_spacing(12.0).keyed_children(cells);
            let main = Button::new()
                .horizontal_alignment(HorizontalAlignment::Stretch)
                .vertical_alignment(VerticalAlignment::Stretch)
                .horizontal_content_alignment(HorizontalAlignment::Stretch)
                .min_height(46.0)
                .resource_overrides(flat())
                .automation_name(format!("{}，{}", t.title, t.artist))
                .on_click(cx.message(Msg::Play(src.clone(), i, false)))
                .content(hover_area(body, Msg::Hover(i, true), Msg::Hover(i, false), cx));
            // The heart and ⋯ sit over the row in their own column, so they get their own clicks.
            let mut acts: Vec<KeyedView> = vec![];
            match opts.add.as_ref() {
                Some(m) => acts.push(KeyedView::new(
                    "add",
                    Button::new()
                        .vertical_alignment(VerticalAlignment::Center)
                        .on_click(cx.message(m(i)))
                        .content(text(t!("music.playlist.add"), 12.0)),
                )),
                // As the Mac's: a loved song keeps its heart, the others show it under the pointer.
                None if !t.fav && self.hovered != Some(i) => {
                    acts.push(KeyedView::new("h", Border::new().width(40.0).content(hover_area(View::empty(), Msg::Hover(i, true), Msg::Hover(i, false), cx)))); // keeps ⋯ in place
                    acts.push(KeyedView::new("m", self.more_button(t, &src, i, false, cx)));
                }
                None => {
                    let heart = Button::new()
                        .vertical_alignment(VerticalAlignment::Center)
                        .resource_overrides(toggle_colors(t.fav))
                        .automation_name(if t.fav { t!("music.menu.fav_remove") } else { t!("music.menu.fav_add") })
                        .on_click(cx.message(Msg::RowFav(src.clone(), i)))
                        .content(hover_area(icon(if t.fav { G_HEART_ON } else { G_HEART }).opacity(if t.fav { 1.0 } else { 0.5 }), Msg::Hover(i, true), Msg::Hover(i, false), cx));
                    acts.push(KeyedView::new("h", heart));
                    acts.push(KeyedView::new("m", self.more_button(t, &src, i, self.hovered == Some(i), cx)));
                }
            }
            let overlay = Grid::new()
                .columns(cols.clone())
                .column_spacing(12.0)
                .margin(Thickness::xy(8.0, 0.0))
                .keyed_children([KeyedView::new("acts", StackPanel::new().grid_column(last - 1).orientation(Orientation::Horizontal).horizontal_alignment(HorizontalAlignment::Right).keyed_children(acts))]);
            let row = Border::new().content(Grid::new().children((
                // The Mac's alternate rows: the text colour at 2.5%.
                Border::new().corner_radius(CornerRadius::uniform(8.0)).background(if i % 2 == 0 { Color::transparent() } else if theme().1 { Color::argb(7, 255, 255, 255) } else { Color::argb(7, 0, 0, 0) }),
                main,
                overlay,
            )));
            rows.push(KeyedView::new(format!("{i}-{}", t.id), row));
        }
        if list.len() > self.limit {
            rows.push(KeyedView::new("more", self.more(list.len(), cx)));
        }
        StackPanel::new().keyed_children(rows).into()
    }
}

/// What a song table shows.
pub struct TableOpts {
    pub covers: bool,
    pub artist: bool,
    pub album: bool,
    pub added: bool,
    pub plays: bool,
    pub sortable: bool,
    pub track_numbers: bool,
    /// The artist under the title (album pages), unless it is `album_artist`.
    pub byline: bool,
    pub album_artist: String,
    /// A 加入 button in place of the heart and ⋯ (推薦歌曲).
    pub add: Option<fn(usize) -> Msg>,
}

impl Default for TableOpts {
    fn default() -> Self {
        TableOpts { covers: true, artist: true, album: true, added: false, plays: false, sortable: false, track_numbers: false, byline: false, album_artist: String::new(), add: None }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counts_days_from_the_epoch() {
        assert_eq!(days_from_civil(1970, 1, 1), 0);
        assert_eq!(days_from_civil(2000, 3, 1), 11017);
        assert_eq!(days_from_civil(2026, 12, 6) - days_from_civil(2026, 11, 30), 6);
    }

    #[test]
    fn reads_dates() {
        assert_eq!(ymd("2024-11-28T10:00:00Z"), Some((2024, 11, 28)));
        assert_eq!(ymd("garbage"), None);
    }
}
