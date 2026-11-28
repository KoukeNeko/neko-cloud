use crate::api::{self, ServerUpdateStatus, Session, User};
use std::time::Duration;
use windows_reactor::*;

pub struct UpdateButton {
    session: Session,
    admin: bool,
    open: bool,
    confirming: bool,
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
    Confirm,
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
            confirming: false,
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
            Message::Confirm => self.confirming = true,
            Message::Apply => {
                self.confirming = false;
                let Some(mut info) = self.info.clone() else {
                    return;
                };
                if self.busy || info.latest.is_empty() || !info.ready || !info.available {
                    return;
                }
                self.busy = true;
                self.generation += 1;
                let generation = self.generation;
                let session = self.session.clone();
                cx.spawn_background(move |_| {
                    let target = info.latest.clone();
                    let reply = session.send(
                        "POST",
                        api::paths::SERVER_UPDATE_APPLY,
                        &[],
                        Some(serde_json::json!({ "target": target })),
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
                self.confirming = false;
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
        let action: View = if self.confirming {
            Button::new()
                .style(ButtonStyle::Accent)
                .on_click(cx.message(Message::Apply))
                .content("確認更新")
                .into()
        } else if info.is_some_and(|value| value.ready && value.available)
            && self.error.is_none()
            && !self.active()
        {
            Button::new()
                .style(ButtonStyle::Accent)
                .is_enabled(!self.busy)
                .on_click(cx.message(Message::Confirm))
                .content("更新伺服器")
                .into()
        } else {
            View::empty()
        };
        StackPanel::new()
            .children((
                Button::new()
                    .style(ButtonStyle::Subtle)
                    .on_click(cx.message(Message::Open))
                    .content("伺服器更新"),
                ContentDialog::new()
                    .is_open(self.open)
                    .title("伺服器更新")
                    .close_button_text("關閉")
                    .on_closed(cx.callback(|_: ContentDialogResult| Message::Close))
                    .content(
                        StackPanel::new().spacing(8.0).children((
                            TextBlock::new().text(format!("目前版本 {current}")),
                            TextBlock::new().text(format!("最新穩定版 {latest}")),
                            TextBlock::new()
                                .text(self.message())
                                .text_wrapping(TextWrapping::Wrap),
                            Button::new()
                                .is_enabled(!self.busy && !self.confirming)
                                .on_click(cx.message(Message::Check))
                                .content("檢查更新"),
                            action,
                        )),
                    ),
            ))
            .into()
    }
}

impl UpdateButton {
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
        if self.confirming {
            return "更新期間，Neko Cloud 與 ML 服務可能暫時無法連線。".into();
        }
        if let Some(error) = &self.error {
            return if self.active() {
                "正在等待伺服器重新啟動…".into()
            } else {
                error.clone()
            };
        }
        let Some(info) = &self.info else {
            return "正在讀取…".into();
        };
        match info.state.as_str() {
            "queued" => format!("已排程更新至 v{}", info.target),
            "running" => format!("正在更新至 v{}", info.target),
            "done" => format!("已完成 v{} 更新", info.target),
            "failed" => format!("更新至 v{} 失敗，請查看 updater 日誌。", info.target),
            _ if !info.ready => "Compose 更新服務尚未啟用。".into(),
            _ if info.available => format!("有可用更新 v{}", info.latest),
            _ if !info.latest.is_empty() => "沒有可直接套用的穩定版更新。".into(),
            _ => String::new(),
        }
    }
}
