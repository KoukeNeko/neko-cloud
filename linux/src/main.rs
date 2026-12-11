//! Neko Cloud for Linux: files, backup, music and photos from the NAS, in one libadwaita window.

mod api;
mod backup;
mod files;
mod login;
mod music;
mod photos;
mod shell;
mod ui;

use adw::prelude::*;
use gtk::{gdk, gio, glib};

const APP_ID: &str = "cloud.neko.NekoCloud";

fn main() -> glib::ExitCode {
    gst::init().expect("GStreamer");
    let app = adw::Application::builder()
        .application_id(APP_ID)
        .flags(gio::ApplicationFlags::empty())
        .build();
    gio::resources_register_include!("neko.gresource").expect("bundled resources");
    app.connect_startup(|_| {
        let display = gdk::Display::default().expect("display");
        gtk::IconTheme::for_display(&display).add_resource_path("/cloud/neko/NekoCloud/icons");
        let css = gtk::CssProvider::new();
        css.load_from_string(ui::CSS);
        gtk::style_context_add_provider_for_display(
            &display,
            &css,
            gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
        );
        // A user theme outranks the app's CSS; these few rules shape the app's own controls.
        let own = gtk::CssProvider::new();
        own.load_from_string(ui::OWN_CSS);
        gtk::style_context_add_provider_for_display(
            &display,
            &own,
            gtk::STYLE_PROVIDER_PRIORITY_USER + 1,
        );
    });
    app.connect_activate(|app| {
        if let Some(w) = app.active_window() {
            return w.present();
        }
        // Wide enough for the music page with its lyrics column beside it, but inside the screen.
        let (width, height) = gdk::Display::default()
            .and_then(|d| d.monitors().item(0))
            .and_downcast::<gdk::Monitor>()
            .map_or((1480, 920), |m| {
                let g = m.geometry();
                (
                    (g.width() * 9 / 10).min(1480),
                    (g.height() * 9 / 10).min(920),
                )
            });
        let win = adw::ApplicationWindow::builder()
            .application(app)
            .title("Neko Cloud")
            .default_width(width)
            .default_height(height)
            .width_request(360)
            .height_request(320)
            .build();
        let toasts = adw::ToastOverlay::new();
        win.set_content(Some(&toasts));
        show(&win, &toasts, api::load_session());
        win.present();
    });
    app.run()
}

/// Puts the login page or the signed-in app into the window.
pub fn show(
    win: &adw::ApplicationWindow,
    toasts: &adw::ToastOverlay,
    session: Option<api::Session>,
) {
    match session {
        Some(s) => {
            win.set_size_request(360, 320);
            toasts.set_child(Some(&shell::build(win, toasts, s)));
        }
        None => toasts.set_child(Some(&login::build(win, toasts))),
    }
}
