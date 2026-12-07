#![windows_subsystem = "windows"]
//! neko-drive: headless background process that keeps the Neko Cloud folder in File Explorer
//! connected to the NAS. Started by the Neko Cloud app after sign-in and at Windows sign-in.

#[macro_use]
mod i18n;
#[allow(dead_code)] // shared with the apps; only the session and file calls are used here
mod api;
mod drive;

fn main() {
    if std::env::args().any(|a| a == "--unregister") {
        drive::unregister_all();
        return;
    }
    drive::run();
}
