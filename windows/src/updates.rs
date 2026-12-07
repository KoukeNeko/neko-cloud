use crate::api::{self, ServerUpdateStatus, Session, User};
use std::time::Duration;
use windows_reactor::*;

pub struct UpdateButton {
    session: Session,
    admin: bool,
    open: bool,
    // Update scope awaiting confirmation: "" for everything, "api" or "background".
    confirming: Option<&'static str>,
    busy: bool,
    generation: u64,
    info: Option<ServerUpdateStatus>,
    error: Option<String>,
}

#[derive(Clone)]
pub enum Message {
    Access(bool),
    Open,
    Check,
    Confirm(&'static str),
    Apply,
    Result(u64, api::R<ServerUpdateStatus>),
    Close,
}

impl Component for UpdateButton {
    type Input = Session;
    type Message = Message;

    fn create(session: &Session, cx: &ComponentContext<Self>) -> Self {
        let handle = session.clone();
        cx.spawn_background(move |_| {
            Message::Access(
                handle
                    .get::<User>(api::paths::ME, &[])
                    .is_ok_and(|user| user.is_admin),
            )
        });
        Self {
            session: session.clone(),
            admin: false,
            open: false,
            confirming: None,
            busy: false,
            generation: 0,
            info: None,
            error: None,
        }
    }

    fn update(&mut self, msg: Message, cx: &ComponentContext<Self>) {
        match msg {
            Message::Access(admin) => self.admin = admin,
            Message::Open => {
                self.open = true;
                self.refresh(cx, false, false);
            }
            Message::Check => self.refresh(cx, true, false),
            Message::Confirm(scope) => self.confirming = Some(scope),
            Message::Apply => {
                let Some(scope) = self.confirming.take() else {
                    return;
                };
                let Some(mut info) = self.info.clone() else {
                    return;
                };
                let target = if scope == "background" {
                    info.current.clone()
                } else {
                    info.latest.clone()
                };
                let allowed = if scope == "background" {
                    self.behind()
                } else {
                    info.available
                };
                if self.busy || target.is_empty() || !info.ready || !allowed {
                    return;
                }
                self.busy = true;
                self.generation += 1;
                let generation = self.generation;
                let session = self.session.clone();
                cx.spawn_background(move |_| {
                    let reply = session.send(
                        "POST",
                        api::paths::SERVER_UPDATE_APPLY,
                        &[],
                        Some(serde_json::json!({ "target": target, "scope": scope })),
                    );
                    info.state = "queued".into();
                    info.target = target;
                    info.available = false;
                    Message::Result(generation, reply.map(|()| info))
                });
            }
            Message::Result(generation, result) if self.open && generation == self.generation => {
                self.busy = false;
                match result {
                    Ok(info) => {
                        self.info = Some(info);
                        self.error = None;
                    }
                    Err(error) => self.error = Some(error),
                }
                if self.active() {
                    self.refresh(cx, false, true);
                }
            }
            Message::Result(..) => {}
            Message::Close => {
                self.open = false;
                self.confirming = None;
                self.busy = false;
                self.generation += 1;
            }
        }
    }

    fn view(&self, _: &Session, cx: &mut ViewContext<Self>) -> View {
        if !self.admin {
            return View::empty();
        }
        let info = self.info.as_ref();
        let current = info.map_or("—", |value| value.current.as_str());
        let latest = info
            .filter(|value| !value.latest.is_empty())
            .map_or("—", |value| value.latest.as_str());
        let split = self.split();
        let background = info.map_or("", |value| value.background.as_str());
        let can_apply =
            info.is_some_and(|value| value.ready) && self.error.is_none() && !self.active();
        let available = can_apply && info.is_some_and(|value| value.available);
        let choice = |scope: &'static str, label: &str, accent: bool, shown: bool| -> View {
            if !shown {
                return View::empty();
            }
            Button::new()
                .style(if accent {
                    ButtonStyle::Accent
                } else {
                    ButtonStyle::Default
                })
                .is_enabled(!self.busy)
                .on_click(cx.message(Message::Confirm(scope)))
                .content(label)
                .into()
        };
        let action: View = if let Some(scope) = self.confirming {
            Button::new()
                .style(ButtonStyle::Accent)
                .on_click(cx.message(Message::Apply))
                .content(Self::label(scope, split))
                .into()
        } else {
            StackPanel::new()
                .spacing(8.0)
                .children((
                    choice("", Self::label("", split), true, available),
                    choice("api", Self::label("api", split), false, available && split),
                    choice(
                        "background",
                        Self::label("background", split),
                        false,
                        can_apply && self.behind(),
                    ),
                ))
                .into()
        };
        StackPanel::new()
            .children((
                Button::new()
                    .style(ButtonStyle::Subtle)
                    .on_click(cx.message(Message::Open))
                    .content(t!("updates.dialog.title")),
                ContentDialog::new()
                    .is_open(self.open)
                    .title(t!("updates.dialog.title"))
                    .close_button_text(t!("common.close"))
                    .on_closed(cx.callback(|_: ContentDialogResult| Message::Close))
                    .content(
                        StackPanel::new().spacing(8.0).children((
                            TextBlock::new().text(t!("updates.version.current", version = current)),
                            TextBlock::new().text(t!("updates.version.latest", version = latest)),
                            if split {
                                TextBlock::new()
                                    .text(t!("updates.version.background", version = background))
                                    .into()
                            } else {
                                View::empty()
                            },
                            TextBlock::new()
                                .text(self.message())
                                .text_wrapping(TextWrapping::Wrap),
                            Button::new()
                                .is_enabled(!self.busy && self.confirming.is_none())
                                .on_click(cx.message(Message::Check))
                                .content(t!("updates.dialog.check")),
                            action,
                        )),
                    ),
            ))
            .into()
    }
}

impl UpdateButton {
    // A separate worker process lets the API update alone and the background work follow later.
    fn split(&self) -> bool {
        self.info
            .as_ref()
            .is_some_and(|value| !value.background.is_empty())
    }

    fn behind(&self) -> bool {
        self.info
            .as_ref()
            .is_some_and(|value| !value.background.is_empty() && value.background != value.current)
    }

    fn label(scope: &str, split: bool) -> &'static str {
        match scope {
            "api" => t!("updates.action.api"),
            "background" => t!("updates.action.background"),
            _ if split => t!("updates.action.all"),
            _ => t!("updates.action.server"),
        }
    }

    fn active(&self) -> bool {
        self.info
            .as_ref()
            .is_some_and(|value| matches!(value.state.as_str(), "queued" | "running"))
    }

    fn refresh(&mut self, cx: &ComponentContext<Self>, check: bool, delay: bool) {
        self.busy = true;
        self.generation += 1;
        let generation = self.generation;
        let session = self.session.clone();
        cx.spawn_background(move |_| {
            if delay {
                std::thread::sleep(Duration::from_secs(3));
            }
            let args: &[(&str, &str)] = if check { &[("check", "1")] } else { &[] };
            Message::Result(
                generation,
                session.get(api::paths::SERVER_UPDATE_STATUS, args),
            )
        });
    }

    fn message(&self) -> String {
        match self.confirming {
            Some("api") => return t!("updates.confirm.api").into(),
            Some("background") => return t!("updates.confirm.background").into(),
            Some(_) if self.split() => {
                return t!("updates.confirm.all").into();
            }
            Some(_) => return t!("updates.confirm.server").into(),
            None => {}
        }
        if let Some(error) = &self.error {
            return if self.active() {
                t!("updates.status.restarting").into()
            } else {
                error.clone()
            };
        }
        let Some(info) = &self.info else {
            return t!("updates.status.reading").into();
        };
        match info.state.as_str() {
            "queued" => t!("updates.status.queued", version = info.target),
            "running" => t!("updates.status.running", version = info.target),
            "done" => t!("updates.status.done", version = info.target),
            "failed" => t!("updates.status.failed", version = info.target),
            _ if !info.ready => t!("updates.status.not_ready").into(),
            _ if info.available => t!("updates.status.available", version = info.latest),
            _ if self.behind() => t!("updates.status.behind", version = info.background),
            _ if !info.latest.is_empty() => t!("updates.status.up_to_date").into(),
            _ => String::new(),
        }
    }
}
