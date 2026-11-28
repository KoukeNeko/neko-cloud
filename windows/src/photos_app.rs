#![windows_subsystem = "windows"]
//! Neko Photos for Windows: its own app over the same nekod server and sign-in as Neko Cloud.

#[allow(dead_code)] // shared with the Neko Cloud app; not every call is used here
mod api;
mod gallery;
mod geo;
mod ui;
mod login;
mod updates;

use api::Session;
use windows_reactor::*;

fn main() {
    App::run_component::<Root>(()).unwrap();
}

struct Root {
    session: Option<Session>,
}

#[derive(Clone)]
enum Msg {
    LoggedIn(Session),
    Logout,
    Done,
}

impl Component for Root {
    type Input = ();
    type Message = Msg;

    fn create(_: &(), _: &ComponentContext<Self>) -> Self {
        Root { session: api::load_settings().session }
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        match msg {
            Msg::LoggedIn(s) => self.session = Some(s),
            Msg::Logout => {
                if let Some(s) = self.session.take() {
                    cx.spawn_background(move |_| {
                        s.logout();
                        Msg::Done
                    });
                }
                api::update_settings(|st| st.session = None);
            }
            Msg::Done => {}
        }
    }

    fn view(&self, _: &(), cx: &mut ViewContext<Self>) -> View {
        cx.window_title("Neko 相片");
        let mut visuals = WindowVisuals::new().backdrop(WindowBackdrop::Mica).client_size(1440.0, 900.0);
        if let Some(icon) = ui::window_icon("neko-photos.ico") {
            visuals = visuals.icon(icon);
        }
        cx.window_visuals(visuals);
        match &self.session {
            None => View::component::<login::LoginPage>(("Neko 相片", "連線到你的 NAS，瀏覽全部的相片與影片。", cx.callback(Msg::LoggedIn))),
            Some(s) => View::component::<gallery::Gallery>((s.clone(), cx.callback(|_: ()| Msg::Logout))),
        }
    }
}
