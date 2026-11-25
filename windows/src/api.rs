//! Blocking client for the nekod REST API. Called only from background tasks.

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::{Duration, UNIX_EPOCH};

pub type R<T> = Result<T, String>;

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Session {
    pub server: String,
    pub token: String,
    pub username: String,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct Library {
    pub id: String,
    pub name: String,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct Entry {
    pub name: String,
    pub path: String,
    pub dir: bool,
    pub size: u64,
    pub mtime: String,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct Listing {
    pub entries: Vec<Entry>,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Asset {
    pub id: String,
    pub path: String,
    pub kind: String,
    pub taken_at: Option<String>,
    pub duration_ms: Option<u64>,
    pub thumb_ready: bool,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct Timeline {
    pub assets: Vec<Asset>,
    pub next: String,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Album {
    pub id: String,
    pub name: String,
    pub count: u64,
    pub cover_id: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct AlbumDetail {
    pub assets: Vec<Asset>,
}

#[derive(Deserialize)]
struct ApiError {
    error: String,
}

#[derive(Deserialize)]
struct LoginReply {
    token: String,
    user: LoginUser,
}

#[derive(Deserialize)]
struct LoginUser {
    username: String,
}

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
            .into_json::<ApiError>()
            .map(|e| e.error)
            .unwrap_or_else(|_| format!("伺服器回應 {code}")),
        ureq::Error::Transport(t) => format!("連不上伺服器：{t}"),
    }
}

/// "nas.local:8080" -> "http://nas.local:8080"
pub fn normalize_server(s: &str) -> String {
    let s = s.trim().trim_end_matches('/');
    if s.starts_with("http://") || s.starts_with("https://") {
        s.to_string()
    } else {
        format!("http://{s}")
    }
}

pub fn login(server: &str, username: &str, password: &str) -> R<Session> {
    let server = normalize_server(server);
    let r: LoginReply = agent()
        .post(&format!("{server}/api/login"))
        .send_json(serde_json::json!({ "username": username, "password": password }))
        .map_err(err)?
        .into_json()
        .map_err(|e| e.to_string())?;
    Ok(Session { server, token: r.token, username: r.user.username })
}

impl Session {
    fn req(&self, method: &str, path: &str, query: &[(&str, &str)]) -> ureq::Request {
        let mut r = agent()
            .request(method, &format!("{}/api{path}", self.server))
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
        let _ = self.send("POST", "/logout", &[], None);
    }

    /// Streams a server file to `dest`, writing to a temp name first.
    pub fn download(&self, lib: &str, path: &str, dest: &Path) -> R<()> {
        let resp = self.req("GET", "/files/download", &[("lib", lib), ("path", path)]).call().map_err(err)?;
        let tmp = dest.with_extension("nekopart");
        let mut f = std::fs::File::create(&tmp).map_err(|e| e.to_string())?;
        std::io::copy(&mut resp.into_reader(), &mut f).map_err(|e| e.to_string())?;
        drop(f);
        std::fs::rename(&tmp, dest).map_err(|e| e.to_string())
    }

    /// Uploads a local file. Ok(false) means the server already has a file at that path.
    pub fn upload(&self, lib: &str, remote: &str, local: &Path) -> R<bool> {
        let meta = std::fs::metadata(local).map_err(|e| e.to_string())?;
        let mtime = meta.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map(|d| d.as_millis()).unwrap_or(0);
        let f = std::fs::File::open(local).map_err(|e| e.to_string())?;
        let r = self
            .req("PUT", "/files/upload", &[("lib", lib), ("path", remote)])
            .set("Content-Length", &meta.len().to_string())
            .set("X-Mtime", &mtime.to_string())
            .send(f);
        match r {
            Ok(_) => Ok(true),
            Err(ureq::Error::Status(409, _)) => Ok(false),
            Err(e) => Err(err(e)),
        }
    }

    /// Size of a server file, or None if it does not exist.
    pub fn remote_size(&self, lib: &str, path: &str) -> R<Option<u64>> {
        match self.req("GET", "/files/stat", &[("lib", lib), ("path", path)]).call() {
            Ok(r) => Ok(r.into_json::<Entry>().ok().map(|e| e.size)),
            Err(ureq::Error::Status(404, _)) => Ok(None),
            Err(e) => Err(err(e)),
        }
    }
}

// ---- local settings (%APPDATA%\NekoCloud\settings.json) ----

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Settings {
    pub session: Option<Session>,
    pub last_server: String,
    pub backup_folder: String,
    pub backup_library: String,
    pub backup_target: String,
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

// ---- formatting ----

pub fn fmt_bytes(n: u64) -> String {
    const U: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = n as f64;
    let mut i = 0;
    while v >= 1024.0 && i < U.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    if i == 0 { format!("{n} B") } else { format!("{v:.1} {}", U[i]) }
}

/// "2026-11-25T14:02:11+08:00" -> "2026/11/25 14:02" (keeps the server's offset).
pub fn fmt_time(s: &str) -> String {
    if s.len() < 16 {
        return s.to_string();
    }
    format!("{} {}", s[..10].replace('-', "/"), &s[11..16])
}

/// "2026-11-25T..." -> "2026 年 11 月"
pub fn month_of(s: &str) -> String {
    match (s.get(..4), s.get(5..7)) {
        (Some(y), Some(m)) => format!("{y} 年 {} 月", m.trim_start_matches('0')),
        _ => "日期不明".into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn formats() {
        assert_eq!(fmt_bytes(512), "512 B");
        assert_eq!(fmt_bytes(1536), "1.5 KB");
        assert_eq!(fmt_time("2026-11-25T14:02:11+08:00"), "2026/11/25 14:02");
        assert_eq!(month_of("2026-03-01T00:00:00Z"), "2026 年 3 月");
        assert_eq!(normalize_server(" nas.local:8080/ "), "http://nas.local:8080");
        assert_eq!(normalize_server("https://x"), "https://x");
    }
}
