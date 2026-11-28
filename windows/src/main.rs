#![windows_subsystem = "windows"]
//! Neko Cloud for Windows: the NAS app (Files, Backup). Photos is its own app, neko-photos.

#[allow(dead_code)] // shared with Neko Photos; the photo calls are unused here
mod api;
mod backup;
mod files;
mod login;
mod updates;
#[allow(dead_code)] // shared with Neko Photos; the panel constants are unused here
mod ui;

use api::Session;
use windows_reactor::*;

fn main() {
    App::run_component::<Root>(()).unwrap();
}

struct Root {
    session: Option<Session>,
    page: String,
}

#[derive(Clone)]
enum Msg {
    LoggedIn(Session),
    Nav(Option<String>),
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
        Root { session, page: "files".into() }
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        match msg {
            Msg::LoggedIn(s) => {
                self.session = Some(s);
                api::start_drive();
            }
            Msg::Nav(Some(tag)) if tag == "photos" => {
                // Photos lives in its own window/app; open it next to this exe.
                if let Ok(exe) = std::env::current_exe() {
                    let _ = std::process::Command::new(exe.with_file_name("neko-photos.exe")).spawn();
                }
            }
            Msg::Nav(Some(tag)) => self.page = tag,
            Msg::Nav(None) => {}
            Msg::Logout => {
                if let Some(s) = self.session.take() {
                    cx.spawn_background(move |_| {
                        s.logout();
                        Msg::Nav(None)
                    });
                }
                api::update_settings(|st| st.session = None);
            }
        }
    }

    fn view(&self, _: &(), cx: &mut ViewContext<Self>) -> View {
        cx.window_title("Neko Cloud");
        let mut visuals = WindowVisuals::new().backdrop(WindowBackdrop::Mica).client_size(1180.0, 780.0);
        if let Some(icon) = ui::window_icon("neko-cloud.ico") {
            visuals = visuals.icon(icon);
        }
        cx.window_visuals(visuals);
        match &self.session {
            None => View::component::<login::LoginPage>(("Neko Cloud", "連線到你的 NAS，管理檔案、備份這台電腦。", cx.callback(Msg::LoggedIn))),
            Some(s) => self.main_view(s, cx),
        }
    }
}

impl Root {
    fn main_view(&self, s: &Session, cx: &mut ViewContext<Self>) -> View {
        let item = |tag: &str, label: &str, icon: Symbol| -> KeyedView {
            KeyedView::new(
                tag.to_string(),
                NavigationViewItem::new().tag(tag).is_selected(self.page == tag).selects_on_invoked(tag != "photos").slots([
                    SlotView::new(NavigationViewItemSlot::Content, label.to_string()),
                    SlotView::new(NavigationViewItemSlot::Icon, SymbolIcon::new().symbol(icon)),
                ]),
            )
        };
        let page: View = match self.page.as_str() {
            "backup" => View::component::<backup::BackupPage>(s.clone()),
            _ => View::component::<files::FilesPage>(s.clone()),
        };
        let footer = StackPanel::new().spacing(6.0).margin(Thickness::new(ui::INSET, 8.0, ui::INSET, ui::INSET)).children((
            TextBlock::new().text(format!("{} · {}", s.username, s.server.trim_start_matches("http://"))).text_trimming(TextTrimming::CharacterEllipsis),
            View::component::<updates::UpdateButton>(s.clone()),
            Button::new().style(ButtonStyle::Subtle).on_click(cx.message(Msg::Logout)).content("登出"),
        ));
        NavigationView::new()
            .pane_display_mode(NavigationViewPaneDisplayMode::Left)
            .is_settings_visible(false)
            .is_back_button_visible(NavigationViewBackButtonVisible::Collapsed)
            .pane_title("Neko Cloud")
            .open_pane_length(220.0)
            .on_selected_tag_changed(cx.callback(Msg::Nav))
            .slots([
                SlotView::collection(
                    NavigationViewSlot::MenuItems,
                    [item("files", "檔案", Symbol::Folder), item("backup", "備份", Symbol::Upload), item("photos", "開啟相片", Symbol::Pictures)],
                ),
                SlotView::new(NavigationViewSlot::PaneFooter, footer),
                SlotView::new(NavigationViewSlot::Content, page),
            ])
    }
}
