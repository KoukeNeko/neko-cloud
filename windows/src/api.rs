//! Blocking client for the nekod REST API. Called only from background tasks.

#[path = "neko_core.rs"]
pub mod core;
pub use core::*;

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::{Duration, UNIX_EPOCH};

pub type R<T> = Result<T, String>;

fn agent() -> &'static ureq::Agent {
    static A: OnceLock<ureq::Agent> = OnceLock::new();
    A.get_or_init(|| {
        ureq::AgentBuilder::new()
            .timeout_connect(Duration::from_secs(5))
            .timeout_read(Duration::from_secs(120))
            .build()
    })
}

fn err(e: ureq::Error) -> String {
    match e {
        ureq::Error::Status(code, resp) => resp
            .into_json::<ApiErrorBody>()
            .map(|e| e.error)
            .unwrap_or_else(|_| format!("伺服器回應 {code}")),
        ureq::Error::Transport(t) => format!("連不上伺服器：{t}"),
    }
}

pub fn login(server: &str, username: &str, password: &str) -> R<Session> {
    let server = normalize_server(server);
    let r: LoginReply = agent()
        .post(&format!("{server}{}{}", rules::API_PREFIX, paths::LOGIN))
        .send_json(serde_json::json!({ "username": username, "password": password }))
        .map_err(err)?
        .into_json()
        .map_err(|e| e.to_string())?;
    Ok(Session { server, token: r.token, username: r.user.username })
}

impl Session {
    fn req(&self, method: &str, path: &str, query: &[(&str, &str)]) -> ureq::Request {
        let mut r = agent()
            .request(method, &format!("{}{}{path}", self.server, rules::API_PREFIX))
            .set("Authorization", &format!("Bearer {}", self.token));
        for (k, v) in query {
            r = r.query(k, v);
        }
        r
    }

    pub fn get<T: DeserializeOwned>(&self, path: &str, query: &[(&str, &str)]) -> R<T> {
        self.req("GET", path, query).call().map_err(err)?.into_json().map_err(|e| e.to_string())
    }

    pub fn bytes(&self, path: &str) -> R<Vec<u8>> {
        let mut b = Vec::new();
        self.req("GET", path, &[]).call().map_err(err)?.into_reader().read_to_end(&mut b).map_err(|e| e.to_string())?;
        Ok(b)
    }

    /// Sends JSON (or nothing) and ignores the reply body.
    pub fn send(&self, method: &str, path: &str, query: &[(&str, &str)], body: Option<serde_json::Value>) -> R<()> {
        let r = self.req(method, path, query);
        match body {
            Some(b) => r.send_json(b),
            None => r.call(),
        }
        .map(|_| ())
        .map_err(err)
    }

    pub fn logout(&self) {
        let _ = self.send("POST", paths::LOGOUT, &[], None);
    }

    /// Streams a server file to `dest`, writing to a temp name first.
    pub fn download(&self, lib: &str, path: &str, dest: &Path) -> R<()> {
        let resp = self.req("GET", paths::FILE_DOWNLOAD, &[("lib", lib), ("path", path)]).call().map_err(err)?;
        let tmp = dest.with_extension("nekopart");
        let mut f = std::fs::File::create(&tmp).map_err(|e| e.to_string())?;
        std::io::copy(&mut resp.into_reader(), &mut f).map_err(|e| e.to_string())?;
        drop(f);
        std::fs::rename(&tmp, dest).map_err(|e| e.to_string())
    }

    /// Streams a server file from byte `start` on (HTTP Range), for on-demand hydration.
    pub fn download_from(&self, lib: &str, path: &str, start: u64) -> R<Box<dyn Read + Send + Sync>> {
        let mut r = self.req("GET", paths::FILE_DOWNLOAD, &[("lib", lib), ("path", path)]);
        if start > 0 {
            r = r.set("Range", &format!("bytes={start}-"));
        }
        Ok(r.call().map_err(err)?.into_reader())
    }

    /// Uploads a local file. Ok(false) means the server already has a file at that path.
    pub fn upload(&self, lib: &str, remote: &str, local: &Path) -> R<bool> {
        self.upload_as(lib, remote, local, false)
    }

    /// Uploads a local file, replacing whatever the server has at that path.
    pub fn upload_replace(&self, lib: &str, remote: &str, local: &Path) -> R<()> {
        self.upload_as(lib, remote, local, true).map(|_| ())
    }

    fn upload_as(&self, lib: &str, remote: &str, local: &Path, overwrite: bool) -> R<bool> {
        let meta = std::fs::metadata(local).map_err(|e| e.to_string())?;
        let mtime = meta.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map(|d| d.as_millis()).unwrap_or(0);
        let f = std::fs::File::open(local).map_err(|e| e.to_string())?;
        let r = self
            .req("PUT", paths::FILE_UPLOAD, &[("lib", lib), ("path", remote), ("overwrite", if overwrite { "1" } else { "0" })])
            .set("Content-Length", &meta.len().to_string())
            .set("X-Mtime", &mtime.to_string())
            .send(f);
        match r {
            Ok(_) => Ok(true),
            Err(ureq::Error::Status(409, _)) => Ok(false),
            Err(e) => Err(err(e)),
        }
    }

    /// Registers this PC as a backup device or updates its settings.
    pub fn put_device(&self, d: &BackupDevice, library: &str) -> R<()> {
        self.send(
            "PUT",
            &paths::backup_device_put(&d.id),
            &[],
            Some(serde_json::json!({ "name": d.name, "platform": "windows", "library": library, "folder": d.folder, "byMonth": d.by_month, "rename": d.rename })),
        )
    }

    /// Which (source, size) files the NAS already has from this device.
    pub fn backup_check(&self, device: &str, items: &[(String, u64)]) -> R<Vec<bool>> {
        let body = serde_json::json!({ "items": items.iter().map(|(s, n)| serde_json::json!({ "source": s, "size": n })).collect::<Vec<_>>() });
        let r: BackupCheckReply = self.req("POST", &paths::backup_check(device), &[]).send_json(body).map_err(err)?.into_json().map_err(|e| e.to_string())?;
        Ok(r.done)
    }

    /// Uploads one file; the NAS picks its path by the device's rule. Returns where it went and
    /// whether the NAS already had it.
    pub fn backup_upload(&self, device: &str, source: &str, name: &str, local: &Path) -> R<(String, bool)> {
        let meta = std::fs::metadata(local).map_err(|e| e.to_string())?;
        let mtime = meta.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map(|d| d.as_millis()).unwrap_or(0);
        let f = std::fs::File::open(local).map_err(|e| e.to_string())?;
        let r: BackupUploadReply = self
            .req("PUT", &paths::backup_upload(device), &[("source", source), ("name", name)])
            .set("Content-Length", &meta.len().to_string())
            .set("X-Mtime", &mtime.to_string())
            .send(f)
            .map_err(err)?
            .into_json()
            .map_err(|e| e.to_string())?;
        Ok((r.path, r.skipped))
    }
}

/// One 256px OpenStreetMap tile, cached on disk (the OSM tile policy asks clients to cache).
// shortcut: cached tiles never expire; add a max-age when basemap changes matter.
pub fn map_tile(z: u32, x: u32, y: u32) -> R<Vec<u8>> {
    let base = std::env::var_os("LOCALAPPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    let path = base.join("NekoCloud").join("tiles").join("osm").join(format!("{z}/{x}/{y}.png"));
    if let Ok(b) = std::fs::read(&path) {
        return Ok(b);
    }
    let mut b = Vec::new();
    agent()
        .get(&format!("https://tile.openstreetmap.org/{z}/{x}/{y}.png"))
        .set("User-Agent", "NekoPhotos/0.1 (self-hosted photo library)")
        .call()
        .map_err(err)?
        .into_reader()
        .read_to_end(&mut b)
        .map_err(|e| e.to_string())?;
    let _ = std::fs::create_dir_all(path.parent().unwrap());
    let _ = std::fs::write(&path, &b);
    Ok(b)
}

// ---- File Explorer drive (neko-drive.exe) ----

/// The Neko Cloud folder in File Explorer's navigation pane.
pub fn drive_root() -> PathBuf {
    std::env::var_os("USERPROFILE").map(PathBuf::from).unwrap_or_else(std::env::temp_dir).join("Neko Cloud")
}

/// Starts the background drive process next to this exe; it exits by itself if already running.
pub fn start_drive() {
    if let Ok(exe) = std::env::current_exe() {
        let _ = std::process::Command::new(exe.with_file_name("neko-drive.exe")).spawn();
    }
}

// ---- local settings (%APPDATA%\NekoCloud\settings.json) ----

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)] // settings files from older versions lack the newer fields
pub struct Settings {
    pub session: Option<Session>,
    pub last_server: String,
    pub backup_folder: String,
    pub backup_library: String,
    /// Before backup devices: the folder inside the library. Now only read once to keep old setups in place.
    pub backup_target: String,
    pub backup_device: Option<BackupDevice>,
}

/// This PC's backup settings. nekod applies them to every upload, the same rule the Android app uses:
/// <library>/<folder or 電腦備份/<name>>/[yyyy/MM/]<relative path, or IMG_yyyyMMdd_HHmmss.ext with rename>
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct BackupDevice {
    pub id: String,
    pub name: String,
    pub folder: String, // "" = default
    pub by_month: bool,
    pub rename: bool,
}

impl BackupDevice {
    pub fn default_folder(&self) -> String {
        default_backup_folder("windows", &self.name)
    }
    pub fn target(&self) -> String {
        if self.folder.is_empty() { self.default_folder() } else { self.folder.clone() }
    }
}

/// A random version-4 UUID for the device ID, from the OS RNG (no extra crate).
pub fn new_uuid() -> String {
    let mut b = [0u8; 16];
    unsafe {
        let _ = windows::Win32::Security::Cryptography::BCryptGenRandom(None, &mut b, windows::Win32::Security::Cryptography::BCRYPT_USE_SYSTEM_PREFERRED_RNG);
    }
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let h: String = b.iter().map(|x| format!("{x:02x}")).collect();
    format!("{}-{}-{}-{}-{}", &h[0..8], &h[8..12], &h[12..16], &h[16..20], &h[20..32])
}

fn settings_path() -> PathBuf {
    let base = std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    base.join("NekoCloud").join("settings.json")
}

pub fn load_settings() -> Settings {
    std::fs::read(settings_path()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

// shortcut: the session token is stored as plain JSON in the user's roaming profile; move it to DPAPI/Credential Manager before shipping to shared PCs.
pub fn save_settings(s: &Settings) {
    let p = settings_path();
    let _ = std::fs::create_dir_all(p.parent().unwrap());
    if let Ok(b) = serde_json::to_vec_pretty(s) {
        let _ = std::fs::write(p, b);
    }
}

pub fn update_settings(f: impl FnOnce(&mut Settings)) {
    let mut s = load_settings();
    f(&mut s);
    save_settings(&s);
}

// ---- formatting (fmt_bytes & fmt_duration come from neko_core) ----

/// "2026-11-25T14:02:11+08:00" -> "2026/11/25 14:02" (keeps the server's offset).
pub fn fmt_time(s: &str) -> String {
    if s.len() < 16 {
        return s.to_string();
    }
    format!("{} {}", s[..10].replace('-', "/"), &s[11..16])
}

/// "2026-11-26T..." -> "2026年11月26日 星期四"
pub fn day_label(s: &str) -> String {
    let p = |a: usize, b: usize| s.get(a..b).and_then(|v| v.parse::<i64>().ok());
    let (Some(y), Some(m), Some(d)) = (p(0, 4), p(5, 7), p(8, 10)) else { return "日期不明".into() };
    // Sakamoto's day-of-week, 0 = Sunday.
    const T: [i64; 12] = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4];
    let yy = if m < 3 { y - 1 } else { y };
    let w = (yy + yy / 4 - yy / 100 + yy / 400 + T[(m - 1) as usize] + d).rem_euclid(7);
    format!("{y}年{m}月{d}日 星期{}",["日", "一", "二", "三", "四", "五", "六"][w as usize])
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Deserialize;

    #[test]
    fn formats() {
        assert_eq!(day_label("2026-11-26T04:30:00+08:00"), "2026年11月26日 星期四");
        assert_eq!(day_label("2024-02-29T00:00:00Z"), "2024年2月29日 星期四");
        assert_eq!(day_label("bad"), "日期不明");
        assert_eq!(fmt_bytes(512), "512 B");
        assert_eq!(fmt_bytes(1536), "1.5 KB");
        assert_eq!(fmt_time("2026-11-25T14:02:11+08:00"), "2026/11/25 14:02");
        assert_eq!(normalize_server(" nas.local:8080/ "), "http://nas.local:8080");
        assert_eq!(normalize_server("https://x"), "https://x");
    }

    #[test]
    fn shared_fixtures_conformance() {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Fixtures {
            normalize_server: Vec<StrCase>,
            validate_device_name: Vec<ValidCase>,
            default_backup_folder: Vec<FolderCase>,
            fmt_bytes: Vec<BytesCase>,
            fmt_duration: Vec<DurCase>,
            asset_helpers: Vec<AssetCase>,
            json_samples: JsonSamples,
        }
        #[derive(Deserialize)]
        struct StrCase { input: String, want: String }
        #[derive(Deserialize)]
        struct ValidCase { input: String, valid: bool }
        #[derive(Deserialize)]
        struct FolderCase { platform: String, name: String, want: String }
        #[derive(Deserialize)]
        struct BytesCase { input: u64, want: String }
        #[derive(Deserialize)]
        struct DurCase { input: Option<u64>, want: String }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct AssetCase {
            path: String,
            kind: String,
            width: Option<u32>,
            height: Option<u32>,
            want_name: String,
            want_folder: String,
            want_is_video: bool,
            want_aspect: f64,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct JsonSamples {
            asset_full: serde_json::Value,
            asset_minimal: serde_json::Value,
            timeline: serde_json::Value,
            collections: serde_json::Value,
            album: serde_json::Value,
            library: serde_json::Value,
            backup_device: serde_json::Value,
        }

        let fx: Fixtures = serde_json::from_str(include_str!("../../shared/fixtures.json")).expect("parse fixtures.json");

        for c in &fx.normalize_server {
            assert_eq!(normalize_server(&c.input), c.want, "normalize_server({:?})", c.input);
        }
        for c in &fx.validate_device_name {
            assert_eq!(validate_device_name(&c.input).is_none(), c.valid, "validate_device_name({:?})", c.input);
        }
        for c in &fx.default_backup_folder {
            assert_eq!(default_backup_folder(&c.platform, &c.name), c.want);
        }
        for c in &fx.fmt_bytes {
            assert_eq!(fmt_bytes(c.input), c.want);
        }
        for c in &fx.fmt_duration {
            assert_eq!(fmt_duration(c.input), c.want);
        }
        for c in &fx.asset_helpers {
            let a = Asset { path: c.path.clone(), kind: c.kind.clone(), width: c.width, height: c.height, ..Default::default() };
            assert_eq!(a.name(), c.want_name);
            assert_eq!(a.folder(), c.want_folder);
            assert_eq!(a.is_video(), c.want_is_video);
            assert!((a.aspect() - c.want_aspect).abs() < 1e-9);
        }

        let af: Asset = serde_json::from_value(fx.json_samples.asset_full).unwrap();
        assert!(af.motion && af.thumb_ready && af.place.as_deref() == Some("京都"));
        let am: Asset = serde_json::from_value(fx.json_samples.asset_minimal).unwrap();
        assert!(!am.motion && am.place.is_none());
        let tl: Timeline = serde_json::from_value(fx.json_samples.timeline).unwrap();
        assert_eq!(tl.assets.len(), 1);
        assert!(!tl.next.is_empty());
        let cols: Collections = serde_json::from_value(fx.json_samples.collections).unwrap();
        assert_eq!(cols.favorites.count, 12);
        assert_eq!(cols.places.spots.len(), 2);
        let alb: Album = serde_json::from_value(fx.json_samples.album).unwrap();
        assert_eq!(alb.members, vec!["bob"]);
        let lib: Library = serde_json::from_value(fx.json_samples.library).unwrap();
        assert_eq!(lib.total, 4_000_000_000_000);
        let dev: BackupDeviceInfo = serde_json::from_value(fx.json_samples.backup_device).unwrap();
        assert_eq!(dev.default_folder, "手機備份/Pixel 9");
        assert_eq!(dev.items, 128);
    }
}
