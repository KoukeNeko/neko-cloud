//! Sign-in form shared by Neko Cloud and Neko Photos. Saves the session, then hands it to the parent.

use crate::api::{self, R, Session};
use windows_reactor::*;

pub struct LoginPage {
    server: String,
    username: String,
    password: String,
    busy: bool,
    error: Option<String>,
    done: Callback<Session>,
}

#[derive(Clone)]
pub enum Msg {
    Server(String),
    Username(String),
    Password(String),
    Submit,
    Done(R<Session>),
}

/// (heading, blurb, called with the new session)
pub type Props = (&'static str, &'static str, Callback<Session>);

impl Component for LoginPage {
    type Input = Props;
    type Message = Msg;

    fn create(p: &Props, _: &ComponentContext<Self>) -> Self {
        LoginPage { server: api::load_settings().last_server, username: String::new(), password: String::new(), busy: false, error: None, done: p.2.clone() }
    }

    fn input_changed(&mut self, p: &Props, _: &ComponentContext<Self>) {
        self.done = p.2.clone();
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
                cx.spawn_background(move |_| Msg::Done(api::login(&server, &user, &pass)));
            }
            Msg::Done(r) => {
                self.busy = false;
                match r {
                    Ok(s) => {
                        self.password.clear();
                        api::update_settings(|st| {
                            st.last_server = s.server.clone();
                            st.session = Some(s.clone());
                        });
                        let _ = self.done.call(s);
                    }
                    Err(e) => self.error = Some(e),
                }
            }
        }
    }

    fn view(&self, props: &Props, cx: &mut ViewContext<Self>) -> View {
        let form = StackPanel::new()
            .spacing(14.0)
            .width(360.0)
            .horizontal_alignment(HorizontalAlignment::Center)
            .vertical_alignment(VerticalAlignment::Center)
            .children((
                TextBlock::new().text(props.0).font_size(28.0).font_weight(FontWeight::SEMI_BOLD),
                TextBlock::new().text(props.1).text_wrapping(TextWrapping::Wrap).opacity(0.68),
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
}

/// A form label above its control.
pub fn labeled(label: &str, control: impl Into<View>) -> View {
    StackPanel::new().spacing(6.0).children((TextBlock::new().text(label.to_string()), control.into())).into()
}
