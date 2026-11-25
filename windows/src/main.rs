#![windows_subsystem = "windows"]
//! Neko Cloud for Windows: one app, three modules (Photos, Files, Backup) over one session.

mod api;
mod backup;
mod files;
mod photos;

use api::{R, Session};
use windows_reactor::*;

fn main() {
    App::run_component::<Root>(()).unwrap();
}

struct Root {
    session: Option<Session>,
    server: String,
    username: String,
    password: String,
    busy: bool,
    error: Option<String>,
    page: String,
}

#[derive(Clone)]
enum Msg {
    Server(String),
    Username(String),
    Password(String),
    Submit,
    LoggedIn(R<Session>),
    Nav(Option<String>),
    Logout,
}

impl Component for Root {
    type Input = ();
    type Message = Msg;

    fn create(_: &(), _: &ComponentContext<Self>) -> Self {
        let s = api::load_settings();
        Root {
            server: s.session.as_ref().map(|x| x.server.clone()).unwrap_or(s.last_server),
            session: s.session,
            username: String::new(),
            password: String::new(),
            busy: false,
            error: None,
            page: "photos".into(),
        }
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        match msg {
            Msg::Server(v) => self.server = v,
            Msg::Username(v) => self.username = v,
            Msg::Password(v) => self.password = v,
            Msg::Submit => {
                if self.busy {
                    return;
                }
                if self.server.trim().is_empty() || self.username.trim().is_empty() || self.password.is_empty() {
                    self.error = Some("請填寫伺服器位址、帳號與密碼。".into());
                    return;
                }
                self.busy = true;
                self.error = None;
                let (server, user, pass) = (self.server.clone(), self.username.trim().to_string(), self.password.clone());
                cx.spawn_background(move |_| Msg::LoggedIn(api::login(&server, &user, &pass)));
            }
            Msg::LoggedIn(r) => {
                self.busy = false;
                match r {
                    Ok(s) => {
                        self.password.clear();
                        api::update_settings(|st| {
                            st.last_server = s.server.clone();
                            st.session = Some(s.clone());
                        });
                        self.session = Some(s);
                    }
                    Err(e) => self.error = Some(e),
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
        cx.window_visuals(WindowVisuals::new().backdrop(WindowBackdrop::Mica).client_size(1180.0, 780.0));
        match &self.session {
            None => self.login_view(cx),
            Some(s) => self.main_view(s, cx),
        }
    }
}

impl Root {
    fn login_view(&self, cx: &mut ViewContext<Self>) -> View {
        let form = StackPanel::new()
            .spacing(14.0)
            .width(360.0)
            .horizontal_alignment(HorizontalAlignment::Center)
            .vertical_alignment(VerticalAlignment::Center)
            .children((
                TextBlock::new().text("Neko Cloud").font_size(28.0).font_weight(FontWeight::SEMI_BOLD),
                TextBlock::new()
                    .text("連線到你的 NAS，瀏覽相片、管理檔案、備份這台電腦。")
                    .text_wrapping(TextWrapping::Wrap)
                    .opacity(0.68),
                labeled("伺服器位址", TextBox::new().text(self.server.clone()).placeholder_text("nas.local:8080").on_text_changed(cx.callback(Msg::Server))),
                labeled("帳號", TextBox::new().text(self.username.clone()).on_text_changed(cx.callback(Msg::Username))),
                labeled("密碼", PasswordBox::new().password(self.password.clone()).on_password_changed(cx.callback(Msg::Password))),
                InfoBar::new()
                    .is_open(self.error.is_some())
                    .severity(InfoBarSeverity::Error)
                    .title("無法登入")
                    .message(self.error.clone().unwrap_or_default())
                    .is_closable(false),
                Button::new()
                    .style(ButtonStyle::Accent)
                    .is_enabled(!self.busy)
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .on_click(cx.message(Msg::Submit))
                    .content(if self.busy { "登入中…" } else { "登入" }),
            ));
        Grid::new().children((form,)).into()
    }

    fn main_view(&self, s: &Session, cx: &mut ViewContext<Self>) -> View {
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
            "files" => View::component::<files::FilesPage>(s.clone()),
            "backup" => View::component::<backup::BackupPage>(s.clone()),
            _ => View::component::<photos::PhotosPage>(s.clone()),
        };
        let footer = StackPanel::new().spacing(6.0).margin(Thickness::new(16.0, 8.0, 16.0, 16.0)).children((
            TextBlock::new().text(format!("{} · {}", s.username, s.server.trim_start_matches("http://"))).text_trimming(TextTrimming::CharacterEllipsis),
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
                    [item("photos", "相片", Symbol::Pictures), item("files", "檔案", Symbol::Folder), item("backup", "備份", Symbol::Upload)],
                ),
                SlotView::new(NavigationViewSlot::PaneFooter, footer),
                SlotView::new(NavigationViewSlot::Content, page),
            ])
    }
}

/// A form label above its control.
pub fn labeled(label: &str, control: impl Into<View>) -> View {
    StackPanel::new().spacing(6.0).children((TextBlock::new().text(label.to_string()), control.into())).into()
}
