//! Sign-in form shared by Neko Cloud and Neko Photos.
//! Supports standard password sign-in and one-step pairing links (`nekocloud://pair?...`) with optional 6-digit web approval.

use crate::api::{self, PairOutcome, R, Session};
use std::time::Duration;
use windows_reactor::*;

pub struct LoginPage {
    pair_mode: bool,
    pair_uri: String,
    pending_code: Option<String>,
    server: String,
    username: String,
    password: String,
    busy: bool,
    error: Option<String>,
    done: Callback<Session>,
}

#[derive(Clone)]
pub enum Msg {
    ToggleMode,
    PairUri(String),
    Server(String),
    Username(String),
    Password(String),
    Submit,
    PairSubmit,
    PairPending(String, String, String, String, String), // base, id, verify_code, poll_token, wan|lan
    CancelPending,
    Done(R<Session>),
}

/// (heading, blurb, called with the new session)
pub type Props = (&'static str, &'static str, Callback<Session>);

impl Component for LoginPage {
    type Input = Props;
    type Message = Msg;

    fn create(p: &Props, _: &ComponentContext<Self>) -> Self {
        LoginPage {
            pair_mode: false,
            pair_uri: String::new(),
            pending_code: None,
            server: api::load_settings().last_server,
            username: String::new(),
            password: String::new(),
            busy: false,
            error: None,
            done: p.2.clone(),
        }
    }

    fn input_changed(&mut self, p: &Props, _: &ComponentContext<Self>) {
        self.done = p.2.clone();
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        match msg {
            Msg::ToggleMode => {
                self.pair_mode = !self.pair_mode;
                self.pending_code = None;
                self.error = None;
            }
            Msg::PairUri(v) => self.pair_uri = v,
            Msg::Server(v) => {
                if v.trim().starts_with("nekocloud://pair?") {
                    self.pair_mode = true;
                    self.pair_uri = v;
                } else {
                    self.server = v;
                }
            }
            Msg::Username(v) => self.username = v,
            Msg::Password(v) => self.password = v,
            Msg::CancelPending => {
                self.busy = false;
                self.pending_code = None;
            }
            Msg::Submit => {
                if self.busy {
                    return;
                }
                if self.server.trim().is_empty() || self.username.trim().is_empty() || self.password.is_empty() {
                    self.error = Some(t!("login.form.missing_fields").into());
                    return;
                }
                self.busy = true;
                self.error = None;
                let (server, user, pass) = (self.server.clone(), self.username.trim().to_string(), self.password.clone());
                cx.spawn_background(move |_| Msg::Done(api::login(&server, &user, &pass)));
            }
            Msg::PairSubmit => {
                if self.busy {
                    return;
                }
                if self.pair_uri.trim().is_empty() {
                    self.error = Some(t!("login.pair.missing_link").into());
                    return;
                }
                self.busy = true;
                self.error = None;
                let uri = self.pair_uri.clone();
                cx.spawn_background(move |_| match api::claim_pair_uri(&uri) {
                    Ok(PairOutcome::Approved(s)) => Msg::Done(Ok(s)),
                    Ok(PairOutcome::Pending { base, id, verify_code, poll_token, wan, lan }) => {
                        Msg::PairPending(base, id, verify_code, poll_token, format!("{wan}\n{lan}"))
                    }
                    Err(e) => Msg::Done(Err(e)),
                });
            }
            Msg::PairPending(base, id, verify_code, poll_token, endpoints) => {
                self.pending_code = Some(verify_code);
                let (wan, lan) = endpoints.split_once('\n').map(|(a, b)| (a.to_string(), b.to_string())).unwrap_or_default();
                cx.spawn_background(move |_| {
                    // Poll up to 3 minutes for web approval.
                    for _ in 0..90 {
                        std::thread::sleep(Duration::from_secs(2));
                        match api::poll_pair(&base, &id, &poll_token, &wan, &lan) {
                            Ok(PairOutcome::Approved(s)) => return Msg::Done(Ok(s)),
                            Ok(PairOutcome::Pending { .. }) => continue,
                            Err(e) => return Msg::Done(Err(e)),
                        }
                    }
                    Msg::Done(Err(t!("login.pair.timeout").into()))
                });
            }
            Msg::Done(r) => {
                self.busy = false;
                self.pending_code = None;
                match r {
                    Ok(s) => {
                        self.password.clear();
                        self.pair_uri.clear();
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
        let mut items: Vec<View> = vec![
            TextBlock::new().text(props.0).font_size(28.0).font_weight(FontWeight::SEMI_BOLD).into(),
            TextBlock::new().text(props.1).text_wrapping(TextWrapping::Wrap).opacity(0.68).into(),
        ];

        if let Some(code) = &self.pending_code {
            items.push(TextBlock::new().text(t!("login.pair.waiting_title")).font_size(18.0).font_weight(FontWeight::SEMI_BOLD).into());
            items.push(
                TextBlock::new()
                    .text(t!("login.pair.verify", code = code))
                    .text_wrapping(TextWrapping::Wrap)
                    .into(),
            );
            items.push(
                Button::new()
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .on_click(cx.message(Msg::CancelPending))
                    .content(t!("common.cancel"))
                    .into(),
            );
        } else if self.pair_mode {
            items.push(labeled(
                t!("login.pair.link_label"),
                TextBox::new()
                    .text(self.pair_uri.clone())
                    .placeholder_text("nekocloud://pair?...")
                    .on_text_changed(cx.callback(Msg::PairUri)),
            ));
            items.push(
                InfoBar::new()
                    .is_open(self.error.is_some())
                    .severity(InfoBarSeverity::Error)
                    .title(t!("login.pair.error_title"))
                    .message(self.error.clone().unwrap_or_default())
                    .is_closable(false)
                    .into(),
            );
            items.push(
                Button::new()
                    .style(ButtonStyle::Accent)
                    .is_enabled(!self.busy)
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .on_click(cx.message(Msg::PairSubmit))
                    .content(if self.busy { t!("login.pair.busy") } else { t!("login.pair.submit") })
                    .into(),
            );
            items.push(
                Button::new()
                    .is_enabled(!self.busy)
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .on_click(cx.message(Msg::ToggleMode))
                    .content(t!("login.pair.use_password"))
                    .into(),
            );
        } else {
            items.push(labeled(
                t!("login.form.server_label"),
                TextBox::new()
                    .text(self.server.clone())
                    .placeholder_text(t!("login.form.server_placeholder"))
                    .on_text_changed(cx.callback(Msg::Server)),
            ));
            items.push(labeled(t!("login.form.username"), TextBox::new().text(self.username.clone()).on_text_changed(cx.callback(Msg::Username))));
            items.push(labeled(t!("login.form.password"), PasswordBox::new().password(self.password.clone()).on_password_changed(cx.callback(Msg::Password))));
            items.push(
                InfoBar::new()
                    .is_open(self.error.is_some())
                    .severity(InfoBarSeverity::Error)
                    .title(t!("login.form.error_title"))
                    .message(self.error.clone().unwrap_or_default())
                    .is_closable(false)
                    .into(),
            );
            items.push(
                Button::new()
                    .style(ButtonStyle::Accent)
                    .is_enabled(!self.busy)
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .on_click(cx.message(Msg::Submit))
                    .content(if self.busy { t!("login.form.busy") } else { t!("login.form.submit") })
                    .into(),
            );
            items.push(
                Button::new()
                    .is_enabled(!self.busy)
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .on_click(cx.message(Msg::ToggleMode))
                    .content(t!("login.form.use_pair"))
                    .into(),
            );
        }

        // Keys include the mode so switching forms rebuilds controls instead of reusing a TextBox as a Button.
        let mode = if self.pending_code.is_some() { "wait" } else if self.pair_mode { "pair" } else { "pass" };
        let form = StackPanel::new()
            .spacing(14.0)
            .width(360.0)
            .horizontal_alignment(HorizontalAlignment::Center)
            .vertical_alignment(VerticalAlignment::Center)
            .keyed_children(items.into_iter().enumerate().map(|(i, v)| KeyedView::new(format!("{mode}-{i}"), v)).collect::<Vec<_>>());
        Grid::new().children((form,)).into()
    }
}

/// A form label above its control.
pub fn labeled(label: &str, control: impl Into<View>) -> View {
    StackPanel::new().spacing(6.0).children((TextBlock::new().text(label.to_string()), control.into())).into()
}
