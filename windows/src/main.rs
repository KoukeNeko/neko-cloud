#![windows_subsystem = "windows"]
//! Neko Cloud for Windows, laid out as the Mac app: a rail on the far left switches 相片, 音樂 and
//! 檔案, each part with its own sidebar and pages, under one title bar.

#[macro_use]
mod i18n;
#[allow(dead_code)] // shared with neko-drive; some file calls are only used there
mod api;
mod backup;
mod files;
mod gallery;
mod geo;
mod login;
#[allow(dead_code)] // shared with the Linux app; Windows doesn't use every helper yet
#[path = "../../linux/src/music/model.rs"]
mod model;
mod music;
mod player;
mod ui;
mod updates;

use api::Session;
use music::parts::{flat, pad, theme};
use windows_reactor::*;

/// The app rail's width.
const RAIL: f64 = 96.0;

/// A button with no plate even on hover: the rail's tiles are round, and WinUI's plate is a square.
fn bare() -> ResourceOverrides {
    flat().set("ButtonBackgroundPointerOver", Color::transparent()).set("ButtonBackgroundPressed", Color::transparent())
}

fn main() {
    App::run_component::<Root>(()).unwrap();
}

#[derive(Clone, Copy, PartialEq)]
enum Pick {
    Photos,
    Music,
    Files,
    Account,
}

struct Root {
    session: Option<Session>,
    app: Pick,
    page: String,
    size: WindowSize,
    /// Music's full-screen lyrics, which take the whole window, rail too (as the Mac's).
    music_full: bool,
}

#[derive(Clone)]
enum Msg {
    LoggedIn(Session),
    App(Pick),
    Nav(Option<String>),
    Size(WindowSize),
    MusicFull(bool),
    Logout,
}

impl Component for Root {
    type Input = ();
    type Message = Msg;

    fn create(_: &(), _: &ComponentContext<Self>) -> Self {
        let session = api::load_settings().session;
        if session.is_some() {
            api::start_drive(); // keeps the Neko Cloud folder in File Explorer connected
        }
        Root { session, app: Pick::Photos, page: "files".into(), size: WindowSize { width: 1440.0, height: 900.0 }, music_full: false }
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        match msg {
            Msg::LoggedIn(s) => {
                self.session = Some(s);
                api::start_drive();
            }
            Msg::App(a) => self.app = a,
            Msg::Nav(Some(tag)) => self.page = tag,
            Msg::Nav(None) => {}
            Msg::Size(z) => self.size = z,
            Msg::MusicFull(on) => self.music_full = on,
            Msg::Logout => {
                if let Some(s) = self.session.take() {
                    cx.spawn_background(move |_| {
                        s.logout();
                        Msg::Nav(None)
                    });
                }
                api::update_settings(|st| st.session = None);
                self.app = Pick::Photos;
            }
        }
    }

    fn view(&self, _: &(), cx: &mut ViewContext<Self>) -> View {
        cx.window_title("Neko Cloud");
        let mut visuals = WindowVisuals::new().backdrop(WindowBackdrop::Mica).client_size(1440.0, 900.0).theme(music::parts::forced_theme().unwrap_or_default());
        if let Some(icon) = ui::window_icon("neko-cloud.ico") {
            visuals = visuals.icon(icon);
        }
        cx.window_visuals(visuals);
        cx.on_window_size(cx.callback(Msg::Size));
        match &self.session {
            None => View::component::<login::LoginPage>(("Neko Cloud", t!("login.blurb.cloud"), cx.callback(Msg::LoggedIn))),
            Some(s) => self.main_view(s, cx),
        }
    }
}

impl Root {
    fn main_view(&self, s: &Session, cx: &mut ViewContext<Self>) -> View {
        // One title bar for the window, so switching parts never swaps it.
        let title = TitleBar::new().title("Neko Cloud");
        // All parts stay mounted so each keeps its place, and music plays on behind the others.
        let rail_w = if self.music_full && self.app == Pick::Music { 0.0 } else { RAIL };
        let size = WindowSize { width: (self.size.width - rail_w).max(0.0), height: (self.size.height - 32.0).max(0.0) };
        let other: View = match self.app {
            Pick::Files => self.files_view(s, cx),
            Pick::Account => self.account_view(s, cx),
            _ => View::empty(),
        };
        let parts = Grid::new().grid_column(1).children((
            other,
            View::component::<gallery::Gallery>((s.clone(), size, self.app == Pick::Photos)),
            View::component::<music::Music>((s.clone(), size, self.app == Pick::Music, cx.callback(Msg::MusicFull))),
        ));
        let rail = if rail_w > 0.0 { self.rail(s, cx) } else { View::empty() };
        let body = Grid::new().grid_row(1).columns([GridLength::Pixel(rail_w), GridLength::STAR]).children((rail, parts));
        Grid::new().rows([GridLength::Auto, GridLength::STAR]).children((title, body)).into()
    }

    /// The parts, drawn as Discord's server list (and the Mac's rail): round icons that square off in
    /// the part's colour when chosen, with a pill at the edge; the account at the foot.
    fn rail(&self, s: &Session, cx: &mut ViewContext<Self>) -> View {
        let dark = theme().1;
        let item = |key: &str, app: Pick, glyph: &str, name: &str, tint: Color| -> KeyedView {
            let on = self.app == app;
            let tile = Border::new()
                .width(48.0)
                .height(48.0)
                .corner_radius(CornerRadius::uniform(if on { 16.0 } else { 24.0 }))
                .background(if on { tint } else if dark { Color::argb(20, 255, 255, 255) } else { Color::argb(20, 0, 0, 0) })
                .content(FontIcon::new().glyph(glyph).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center));
            // The icon takes the button's foreground: white on the coloured tile, grey otherwise, full on hover.
            let fg = if on { Color::rgb(255, 255, 255) } else if dark { Color::argb(200, 255, 255, 255) } else { Color::argb(200, 0, 0, 0) };
            let hot = if on || dark { Color::rgb(255, 255, 255) } else { Color::rgb(0, 0, 0) };
            let button = Button::new()
                .horizontal_alignment(HorizontalAlignment::Center)
                .resource_overrides(bare().set("ButtonForeground", fg).set("ButtonForegroundPointerOver", hot).set("ButtonForegroundPressed", fg))
                .automation_name(name.to_string())
                .on_click(cx.message(Msg::App(app)))
                .content(pad(0.0, 0.0, 0.0, 0.0, tile))
                .tooltip(name.to_string());
            let pill: View = if on {
                Border::new()
                    .width(4.0)
                    .height(40.0)
                    .corner_radius(CornerRadius::new(0.0, 4.0, 4.0, 0.0))
                    .background(ThemeBrush::PrimaryText)
                    .horizontal_alignment(HorizontalAlignment::Left)
                    .vertical_alignment(VerticalAlignment::Center)
                    .into()
            } else {
                View::empty()
            };
            KeyedView::new(key.to_string(), Grid::new().height(56.0).children((button, pill)))
        };
        let blue = Color::rgb(10, 132, 255);
        let initial = s.username.chars().next().map(|c| c.to_uppercase().to_string()).unwrap_or_default();
        let account = Button::new()
            .horizontal_alignment(HorizontalAlignment::Center)
            .resource_overrides(bare().set("ButtonForeground", Color::rgb(255, 255, 255)).set("ButtonForegroundPointerOver", Color::rgb(255, 255, 255)))
            .automation_name(t!("common.app.account"))
            .on_click(cx.message(Msg::App(Pick::Account)))
            .content(pad(
                0.0,
                0.0,
                0.0,
                0.0,
                Border::new()
                    .width(36.0)
                    .height(36.0)
                    .corner_radius(CornerRadius::uniform(18.0))
                    .background(if self.app == Pick::Account { blue } else { Color::rgb(110, 110, 116) })
                    .content(TextBlock::new().text(initial).font_size(13.0).font_weight(FontWeight::BOLD).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center)),
            ))
            .tooltip(t!("common.app.account"));
        Border::new()
            // Darker than the sidebars beside it, so the parts read apart from the pages (as the Mac's).
            .background(if dark { Color::rgb(22, 22, 24) } else { Color::argb(18, 0, 0, 0) })
            .border_thickness(Thickness::new(0.0, 0.0, 1.0, 0.0))
            .border_brush(if dark { Color::rgb(59, 60, 61) } else { Color::argb(20, 0, 0, 0) })
            .content(
                Grid::new().rows([GridLength::STAR, GridLength::Auto]).children((
                    StackPanel::new().margin(Thickness::new(0.0, 6.0, 0.0, 0.0)).keyed_children([
                        item("photos", Pick::Photos, "\u{E91B}", t!("common.app.photos"), blue),
                        item("music", Pick::Music, "\u{EC4F}", t!("common.app.music"), music::parts::accent()),
                        item("files", Pick::Files, "\u{E8B7}", t!("common.app.files"), blue),
                    ]),
                    Border::new().grid_row(1).margin(Thickness::new(0.0, 0.0, 0.0, 14.0)).content(account),
                )),
            )
            .into()
    }

    /// Files and Backup.
    fn files_view(&self, s: &Session, cx: &mut ViewContext<Self>) -> View {
        let item = |tag: &str, label: &str, icon: Symbol| -> KeyedView {
            KeyedView::new(
                tag.to_string(),
                NavigationViewItem::new().tag(tag).is_selected(self.page == tag).slots([
                    SlotView::new(NavigationViewItemSlot::Content, label.to_string()),
                    SlotView::new(NavigationViewItemSlot::Icon, SymbolIcon::new().symbol(icon)),
                ]),
            )
        };
        let page: View = match self.page.as_str() {
            "backup" => View::component::<backup::BackupPage>(s.clone()),
            _ => View::component::<files::FilesPage>(s.clone()),
        };
        NavigationView::new()
            .pane_display_mode(NavigationViewPaneDisplayMode::Left)
            .is_settings_visible(false)
            .is_back_button_visible(NavigationViewBackButtonVisible::Collapsed)
            .is_pane_toggle_button_visible(false)
            .open_pane_length(220.0)
            .on_selected_tag_changed(cx.callback(Msg::Nav))
            .slots([
                SlotView::collection(NavigationViewSlot::MenuItems, [item("files", t!("files.page.title"), Symbol::Folder), item("backup", t!("backup.page.title"), Symbol::Upload)]),
                SlotView::new(NavigationViewSlot::Content, page),
            ])
            .into()
    }

    /// 我的帳號: who is signed in where, server updates, and 登出.
    fn account_view(&self, s: &Session, cx: &mut ViewContext<Self>) -> View {
        Border::new()
            .background(ThemeBrush::CardBackground)
            .border_thickness(Thickness::new(1.0, 1.0, 0.0, 0.0))
            .border_brush(ThemeBrush::CardStroke)
            .corner_radius(CornerRadius::new(8.0, 0.0, 0.0, 0.0))
            .content(
                StackPanel::new().spacing(12.0).margin(ui::band(ui::TOP, ui::BOTTOM)).children((
                    TextBlock::new().text(t!("common.app.account")).font_size(28.0).font_weight(FontWeight::BOLD),
                    TextBlock::new().text(t!("common.account", user = s.username, server = s.server.trim_start_matches("https://").trim_start_matches("http://"))).opacity(0.7),
                    Border::new().horizontal_alignment(HorizontalAlignment::Left).content(View::component::<updates::UpdateButton>(s.clone())),
                    Button::new().horizontal_alignment(HorizontalAlignment::Left).on_click(cx.message(Msg::Logout)).content(t!("common.sign_out")),
                )),
            )
            .into()
    }
}
