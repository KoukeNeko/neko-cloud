//! Neko Music playback: Windows' MediaPlayer (Media Foundation decoders, the system media keys and
//! flyout), fed through a loopback relay that adds the sign-in, since MediaPlayer can't set headers.

use crate::api::{self, Session};
use std::io::{BufRead, BufReader, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicI8, Ordering};
use std::sync::{Arc, Mutex};
use windows::Devices::Enumeration::DeviceInformation;
use windows::Foundation::{TimeSpan, TypedEventHandler, Uri};
use windows::Media::Devices::MediaDevice;
use windows::Media::Core::MediaSource;
use windows::Media::Playback::{MediaCommandEnablingRule, MediaPlaybackState, MediaPlayer};
use windows::Media::MediaPlaybackType;
use windows::core::HSTRING;

pub struct Player {
    mp: MediaPlayer,
    base: String,
    ended: Arc<AtomicBool>,
    /// 1 = next, -1 = previous, from the media keys / system flyout.
    command: Arc<AtomicI8>,
    failed: Arc<Mutex<Option<String>>>,
}

impl Player {
    pub fn new(s: Session) -> Result<Player, String> {
        let base = relay(s)?;
        let mp = MediaPlayer::new().map_err(|e| e.to_string())?;
        let ended = Arc::new(AtomicBool::new(false));
        let command = Arc::new(AtomicI8::new(0));
        let failed = Arc::new(Mutex::new(None));
        let (e, f) = (ended.clone(), failed.clone());
        let hook = || -> windows::core::Result<()> {
            mp.MediaEnded(&TypedEventHandler::new(move |_, _| {
                e.store(true, Ordering::SeqCst);
                Ok(())
            }))?;
            mp.MediaFailed(&TypedEventHandler::new(move |_, args: windows::core::Ref<windows::Media::Playback::MediaPlayerFailedEventArgs>| {
                let msg = args.as_ref().and_then(|a| a.ErrorMessage().ok()).map(|m| m.to_string()).unwrap_or_default();
                *f.lock().unwrap() = Some(msg);
                Ok(())
            }))?;
            let cm = mp.CommandManager()?;
            cm.NextBehavior()?.SetEnablingRule(MediaCommandEnablingRule::Always)?;
            cm.PreviousBehavior()?.SetEnablingRule(MediaCommandEnablingRule::Always)?;
            let (n, p) = (command.clone(), command.clone());
            cm.NextReceived(&TypedEventHandler::new(move |_, args: windows::core::Ref<windows::Media::Playback::MediaPlaybackCommandManagerNextReceivedEventArgs>| {
                if let Some(a) = args.as_ref() {
                    a.SetHandled(true)?;
                }
                n.store(1, Ordering::SeqCst);
                Ok(())
            }))?;
            cm.PreviousReceived(&TypedEventHandler::new(move |_, args: windows::core::Ref<windows::Media::Playback::MediaPlaybackCommandManagerPreviousReceivedEventArgs>| {
                if let Some(a) = args.as_ref() {
                    a.SetHandled(true)?;
                }
                p.store(-1, Ordering::SeqCst);
                Ok(())
            }))?;
            Ok(())
        };
        hook().map_err(|e| e.to_string())?;
        Ok(Player { mp, base, ended, command, failed })
    }

    /// Starts `id` from the top and shows it in the system media flyout.
    pub fn load(&self, id: &str, title: &str, artist: &str, album: &str) {
        self.ended.store(false, Ordering::SeqCst);
        *self.failed.lock().unwrap() = None;
        let go = || -> windows::core::Result<()> {
            let uri = Uri::CreateUri(&HSTRING::from(format!("{}{id}", self.base)))?;
            self.mp.SetSource(&MediaSource::CreateFromUri(&uri)?)?;
            let du = self.mp.SystemMediaTransportControls()?.DisplayUpdater()?;
            du.SetType(MediaPlaybackType::Music)?;
            let mp = du.MusicProperties()?;
            mp.SetTitle(&HSTRING::from(title))?;
            mp.SetArtist(&HSTRING::from(artist))?;
            mp.SetAlbumTitle(&HSTRING::from(album))?;
            du.Update()?;
            self.mp.Play()
        };
        if let Err(e) = go() {
            *self.failed.lock().unwrap() = Some(e.message().to_string());
        }
    }

    pub fn play(&self) {
        let _ = self.mp.Play();
    }

    pub fn pause(&self) {
        let _ = self.mp.Pause();
    }

    pub fn is_playing(&self) -> bool {
        self.mp
            .PlaybackSession()
            .and_then(|s| s.PlaybackState())
            .is_ok_and(|st| st == MediaPlaybackState::Playing || st == MediaPlaybackState::Opening || st == MediaPlaybackState::Buffering)
    }

    /// Seconds into the track.
    pub fn position(&self) -> f64 {
        self.mp.PlaybackSession().and_then(|s| s.Position()).map(secs).unwrap_or(0.0)
    }

    pub fn duration(&self) -> f64 {
        self.mp.PlaybackSession().and_then(|s| s.NaturalDuration()).map(secs).unwrap_or(0.0)
    }

    pub fn seek(&self, t: f64) {
        if let Ok(s) = self.mp.PlaybackSession() {
            let _ = s.SetPosition(TimeSpan { Duration: (t.max(0.0) * 1e7) as i64 });
        }
    }

    /// 0.0 to 1.0.
    pub fn set_volume(&self, v: f64) {
        let _ = self.mp.SetVolume(v.clamp(0.0, 1.0));
    }

    /// 播放速度; a new source starts at 1x, so this is set again after each load.
    pub fn set_rate(&self, r: f64) {
        if let Ok(s) = self.mp.PlaybackSession() {
            let _ = s.SetPlaybackRate(r);
        }
    }

    pub fn take_ended(&self) -> bool {
        self.ended.swap(false, Ordering::SeqCst)
    }

    pub fn take_command(&self) -> i8 {
        self.command.swap(0, Ordering::SeqCst)
    }

    pub fn take_error(&self) -> Option<String> {
        self.failed.lock().unwrap().take()
    }

    /// 輸出裝置: plays through `d`, or the system default (following its changes) with None.
    pub fn set_output(&self, d: Option<&DeviceInformation>) -> Result<(), String> {
        self.mp.SetAudioDevice(d).map_err(|e| e.to_string())
    }
}

/// The sound outputs Windows offers, as (id, name). Blocks, so call it in the background.
pub fn outputs() -> Result<Vec<(String, String)>, String> {
    let all = DeviceInformation::FindAllAsyncAqsFilter(&MediaDevice::GetAudioRenderSelector().map_err(|e| e.to_string())?).and_then(|a| a.join()).map_err(|e| e.to_string())?;
    let mut v = vec![];
    for d in all {
        v.push((d.Id().map_err(|e| e.to_string())?.to_string(), d.Name().map_err(|e| e.to_string())?.to_string()));
    }
    Ok(v)
}

/// The output with this id, to hand to set_output. Blocks, so call it in the background.
pub fn output(id: &str) -> Result<DeviceInformation, String> {
    DeviceInformation::CreateFromIdAsync(&HSTRING::from(id)).and_then(|a| a.join()).map_err(|e| e.to_string())
}

fn secs(t: TimeSpan) -> f64 {
    t.Duration as f64 / 1e7
}

/// Serves `http://127.0.0.1:<port>/<secret>/<track id>` by relaying the NAS stream (Range included,
/// so seeking works). The secret keeps other programs on this PC from borrowing the sign-in.
fn relay(s: Session) -> Result<String, String> {
    let l = TcpListener::bind("127.0.0.1:0").map_err(|e| e.to_string())?;
    let port = l.local_addr().map_err(|e| e.to_string())?.port();
    let secret = api::new_uuid().replace('-', "");
    let base = format!("http://127.0.0.1:{port}/{secret}/");
    std::thread::spawn(move || {
        for c in l.incoming().flatten() {
            let (s, secret) = (s.clone(), secret.clone());
            std::thread::spawn(move || {
                let _ = serve(c, &s, &secret);
            });
        }
    });
    Ok(base)
}

fn serve(mut c: TcpStream, s: &Session, secret: &str) -> std::io::Result<()> {
    let mut r = BufReader::new(c.try_clone()?);
    let mut line = String::new();
    r.read_line(&mut line)?;
    let mut range = None;
    loop {
        let mut h = String::new();
        if r.read_line(&mut h)? == 0 || h.trim().is_empty() {
            break;
        }
        if let Some((k, v)) = h.split_once(':')
            && k.trim().eq_ignore_ascii_case("range")
        {
            range = Some(v.trim().to_string());
        }
    }
    let Some(id) = track_id(&line, secret) else {
        return c.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
    };
    match s.get_raw(&api::paths::music_stream(id), range.as_deref()) {
        Ok(resp) => {
            let mut head = format!("HTTP/1.1 {} {}\r\nConnection: close\r\n", resp.status(), resp.status_text());
            for k in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"] {
                if let Some(v) = resp.header(k) {
                    head += &format!("{k}: {v}\r\n");
                }
            }
            head += "\r\n";
            c.write_all(head.as_bytes())?;
            if !line.starts_with("HEAD ") {
                std::io::copy(&mut resp.into_reader(), &mut c)?;
            }
            Ok(())
        }
        Err(_) => c.write_all(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"),
    }
}

/// The track id in "GET /<secret>/<id> HTTP/1.1", if the secret matches and the id is plain.
fn track_id<'a>(request_line: &'a str, secret: &str) -> Option<&'a str> {
    let path = request_line.split_whitespace().nth(1)?;
    let id = path.strip_prefix('/')?.strip_prefix(secret)?.strip_prefix('/')?;
    (!id.is_empty() && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')).then_some(id)
}

#[cfg(test)]
mod tests {
    #[test]
    fn track_id_needs_the_secret_and_a_plain_id() {
        use super::track_id;
        assert_eq!(track_id("GET /abc/t-1 HTTP/1.1\r\n", "abc"), Some("t-1"));
        assert_eq!(track_id("GET /xyz/t-1 HTTP/1.1\r\n", "abc"), None);
        assert_eq!(track_id("GET /abc/../x HTTP/1.1\r\n", "abc"), None);
        assert_eq!(track_id("GET /abc/ HTTP/1.1\r\n", "abc"), None);
    }
}
