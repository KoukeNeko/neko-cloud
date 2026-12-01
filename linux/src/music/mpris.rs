//! MPRIS: GNOME's media controls (the top bar, the lock screen, media keys) drive the player.

use super::player::{State, player};
use crate::api;
use crate::ui;
use gtk::prelude::*;
use gtk::{gio, glib};
use std::collections::HashMap;
use std::path::PathBuf;

const PATH: &str = "/org/mpris/MediaPlayer2";
const PLAYER: &str = "org.mpris.MediaPlayer2.Player";
const INTERFACES: &str = r#"<node>
  <interface name="org.mpris.MediaPlayer2">
    <method name="Raise"/>
    <method name="Quit"/>
    <property name="CanQuit" type="b" access="read"/>
    <property name="CanRaise" type="b" access="read"/>
    <property name="HasTrackList" type="b" access="read"/>
    <property name="Identity" type="s" access="read"/>
    <property name="DesktopEntry" type="s" access="read"/>
    <property name="SupportedUriSchemes" type="as" access="read"/>
    <property name="SupportedMimeTypes" type="as" access="read"/>
  </interface>
  <interface name="org.mpris.MediaPlayer2.Player">
    <method name="Next"/>
    <method name="Previous"/>
    <method name="Pause"/>
    <method name="PlayPause"/>
    <method name="Stop"/>
    <method name="Play"/>
    <method name="Seek"><arg direction="in" name="Offset" type="x"/></method>
    <method name="SetPosition">
      <arg direction="in" name="TrackId" type="o"/>
      <arg direction="in" name="Position" type="x"/>
    </method>
    <method name="OpenUri"><arg direction="in" name="Uri" type="s"/></method>
    <signal name="Seeked"><arg name="Position" type="x"/></signal>
    <property name="PlaybackStatus" type="s" access="read"/>
    <property name="Rate" type="d" access="readwrite"/>
    <property name="Metadata" type="a{sv}" access="read"/>
    <property name="Volume" type="d" access="readwrite"/>
    <property name="Position" type="x" access="read"/>
    <property name="MinimumRate" type="d" access="read"/>
    <property name="MaximumRate" type="d" access="read"/>
    <property name="CanGoNext" type="b" access="read"/>
    <property name="CanGoPrevious" type="b" access="read"/>
    <property name="CanPlay" type="b" access="read"/>
    <property name="CanPause" type="b" access="read"/>
    <property name="CanSeek" type="b" access="read"/>
    <property name="CanControl" type="b" access="read"/>
  </interface>
</node>"#;

/// The speeds the player offers (播放速度).
const RATES: (f64, f64) = (0.75, 1.5);

/// Puts the player on the session bus once per run; a second copy of the app leaves it to the first.
pub fn start() {
    thread_local! { static STARTED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) }; }
    if STARTED.with(|s| s.replace(true)) {
        return;
    }
    gio::bus_own_name(
        gio::BusType::Session,
        "org.mpris.MediaPlayer2.NekoCloud",
        gio::BusNameOwnerFlags::NONE,
        |conn, _| {
            if let Err(e) = register(&conn) {
                eprintln!("MPRIS: {e}");
            }
        },
        |_, _| {},
        |_, _| {},
    );
}

fn register(conn: &gio::DBusConnection) -> Result<(), glib::Error> {
    let node = gio::DBusNodeInfo::for_xml(INTERFACES)?;
    for iface in node.interfaces() {
        conn.register_object(PATH, iface)
            .method_call(|conn, _, _, _, method, params, call| {
                call_method(&conn, method, &params);
                call.return_value(None);
            })
            .property(|_, _, _, _, name| property(name))
            .set_property(|_, _, _, _, name, value| set_property(name, &value))
            .build()?;
    }
    // Tell the shell whenever the song, the queue or play/pause changes.
    let conn = conn.clone();
    player().changed.add(move || {
        announce(&conn);
        true
    });
    Ok(())
}

fn call_method(conn: &gio::DBusConnection, method: &str, params: &glib::Variant) {
    let p = player();
    let playing = p.st.borrow().playing;
    match method {
        "Raise" => {
            if let Some(w) = gio::Application::default()
                .and_downcast::<gtk::Application>()
                .and_then(|a| a.active_window())
            {
                w.present();
            }
        }
        "Quit" => {
            if let Some(a) = gio::Application::default() {
                a.quit();
            }
        }
        "Next" => p.next(),
        "Previous" => p.previous(),
        "PlayPause" => p.toggle(),
        "Play" if !playing => p.toggle(),
        "Pause" if playing => p.toggle(),
        "Stop" => p.stop(),
        "Seek" => {
            if let Some(offset) = params.child_value(0).get::<i64>() {
                let at = p.st.borrow().elapsed;
                p.seek(at + offset as f64 / 1e6);
                seeked(conn);
            }
        }
        "SetPosition" => {
            // Only for the song still playing; the shell may send a stale id.
            let track = params.child_value(0).str().map(String::from);
            let same = track.as_deref() == Some(track_id(&p.st.borrow()).as_str());
            if let (true, Some(to)) = (same, params.child_value(1).get::<i64>()) {
                p.seek(to as f64 / 1e6);
                seeked(conn);
            }
        }
        _ => {}
    }
}

fn property(name: &str) -> glib::Variant {
    let p = player();
    let st = p.st.borrow();
    let has_song = st.current().is_some();
    match name {
        "CanQuit" | "CanRaise" | "CanControl" => true.to_variant(),
        "HasTrackList" => false.to_variant(),
        "Identity" => "Neko Cloud".to_variant(),
        "DesktopEntry" => "cloud.neko.NekoCloud".to_variant(),
        "SupportedUriSchemes" | "SupportedMimeTypes" => Vec::<String>::new().to_variant(),
        "PlaybackStatus" => status(&st).to_variant(),
        "Rate" => st.rate.to_variant(),
        "MinimumRate" => RATES.0.to_variant(),
        "MaximumRate" => RATES.1.to_variant(),
        "Metadata" => metadata(&st),
        "Volume" => st.volume.to_variant(),
        "Position" => ((st.elapsed * 1e6) as i64).to_variant(),
        "CanGoNext" | "CanGoPrevious" => (!st.queue.is_empty()).to_variant(),
        "CanPlay" | "CanPause" | "CanSeek" => has_song.to_variant(),
        _ => false.to_variant(),
    }
}

fn set_property(name: &str, value: &glib::Variant) -> bool {
    let Some(v) = value.get::<f64>() else {
        return false;
    };
    match name {
        "Volume" => player().set_volume(v.clamp(0.0, 1.0)),
        "Rate" if v > 0.0 => player().set_rate(v.clamp(RATES.0, RATES.1)),
        _ => return false,
    }
    true
}

fn status(st: &State) -> &'static str {
    match (st.current().is_some(), st.playing) {
        (false, _) => "Stopped",
        (true, true) => "Playing",
        (true, false) => "Paused",
    }
}

/// An object path for the song: MPRIS wants one, and ids may hold characters a path can't.
fn track_id(st: &State) -> String {
    match st.current() {
        Some(t) => {
            let safe: String =
                t.id.chars()
                    .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
                    .collect();
            format!("/cloud/neko/NekoCloud/track/t{safe}")
        }
        None => "/org/mpris/MediaPlayer2/TrackList/NoTrack".into(),
    }
}

fn metadata(st: &State) -> glib::Variant {
    let mut m: HashMap<&str, glib::Variant> = HashMap::new();
    if let Ok(path) = glib::variant::ObjectPath::try_from(track_id(st)) {
        m.insert("mpris:trackid", path.to_variant());
    }
    if let Some(t) = st.current() {
        m.insert("mpris:length", (t.duration_ms * 1000).to_variant());
        m.insert("xesam:title", t.title.to_variant());
        m.insert("xesam:artist", vec![t.artist.clone()].to_variant());
        m.insert("xesam:album", t.album.to_variant());
        if !t.album_artist.is_empty() {
            m.insert(
                "xesam:albumArtist",
                vec![t.album_artist.clone()].to_variant(),
            );
        }
        if let Some(file) = t.cover_id().and_then(cover_file).filter(|f| f.exists()) {
            m.insert("mpris:artUrl", gio::File::for_path(file).uri().to_variant());
        }
    }
    m.to_variant()
}

/// The shell can't send the session's token, so covers are copied to a file it can read.
fn cover_file(id: &str) -> Option<PathBuf> {
    id.chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        .then(|| {
            glib::user_cache_dir()
                .join("neko-cloud")
                .join("covers")
                .join(id)
        })
}

thread_local! {
    /// Covers already asked for, so a failing one isn't fetched on every change.
    static TRIED: std::cell::RefCell<std::collections::HashSet<String>> = Default::default();
}

fn announce(conn: &gio::DBusConnection) {
    let p = player();
    let (changed, fetch) = {
        let st = p.st.borrow();
        let mut changed: HashMap<&str, glib::Variant> = HashMap::new();
        for name in [
            "PlaybackStatus",
            "Metadata",
            "Volume",
            "Rate",
            "CanGoNext",
            "CanGoPrevious",
            "CanPlay",
            "CanPause",
            "CanSeek",
        ] {
            changed.insert(name, property(name));
        }
        let fetch = st
            .current()
            .and_then(|t| t.cover_id())
            .and_then(|id| Some(id.to_string()).zip(cover_file(id)))
            .filter(|(id, f)| !f.exists() && TRIED.with(|t| t.borrow_mut().insert(id.clone())));
        (changed, fetch)
    };
    emit(
        conn,
        "org.freedesktop.DBus.Properties",
        "PropertiesChanged",
        &(PLAYER, changed, Vec::<String>::new()).to_variant(),
    );
    if let (Some((id, file)), Some(s)) = (fetch, p.session()) {
        let conn = conn.clone();
        ui::spawn(
            move || {
                let bytes = s.bytes(&api::paths::music_cover(&id), &[])?;
                std::fs::create_dir_all(file.parent().unwrap()).map_err(|e| e.to_string())?;
                std::fs::write(&file, bytes).map_err(|e| e.to_string())
            },
            move |r| match r {
                Ok(()) => announce(&conn),
                Err(e) => eprintln!("MPRIS cover: {e}"),
            },
        );
    }
}

fn seeked(conn: &gio::DBusConnection) {
    let at = (player().st.borrow().elapsed * 1e6) as i64;
    emit(conn, PLAYER, "Seeked", &(at,).to_variant());
}

fn emit(conn: &gio::DBusConnection, iface: &str, signal: &str, args: &glib::Variant) {
    if let Err(e) = conn.emit_signal(None, PATH, iface, signal, Some(args)) {
        eprintln!("MPRIS: {e}");
    }
}
