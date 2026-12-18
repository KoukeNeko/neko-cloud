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
            .unwrap_or_else(|_| t!("api.error.status", code = code)),
        ureq::Error::Transport(t) => t!("api.error.unreachable", error = t),
    }
}

pub fn computer_name() -> String {
    std::env::var("COMPUTERNAME").ok().filter(|s| !s.trim().is_empty()).unwrap_or_else(|| "Windows 電腦".into())
}

/// Cleartext only inside the home network; a public host over http:// would expose the token and photos.
fn check_cleartext(base: &str) -> R<()> {
    let Some(rest) = base.strip_prefix("http://") else { return Ok(()) };
    let auth = rest.split('/').next().unwrap_or("");
    let host = match auth.strip_prefix('[') {
        Some(v6) => v6.split(']').next().unwrap_or(v6),
        None => auth.split(':').next().unwrap_or(auth),
    };
    if is_local_host(host) { Ok(()) } else { Err(t!("api.error.cleartext").into()) }
}

/// The WAN address a proven server offers, if it is new and safe to switch to.
fn adopt_wan(current: &str, offered: &str) -> Option<String> {
    if offered.trim().is_empty() {
        return None; // LAN-only server, or WAN not set
    }
    let offered = normalize_server(offered);
    (offered != current && check_cleartext(&offered).is_ok()).then_some(offered)
}

pub fn login(server: &str, username: &str, password: &str) -> R<Session> {
    let server = normalize_server(server);
    check_cleartext(&server)?;
    let r: LoginReply = agent()
        .post(&format!("{server}{}{}", rules::API_PREFIX, paths::LOGIN))
        .send_json(serde_json::json!({
            "username": username,
            "password": password,
            "deviceName": computer_name(),
            "platform": "windows",
        }))
        .map_err(err)?
        .into_json()
        .map_err(|e| e.to_string())?;
    Ok(Session {
        server,
        token: r.token,
        username: r.user.username,
        server_id: r.server_id,
        lan_server: r.lan_server,
    })
}

fn quick_agent() -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_millis(450))
        .timeout_read(Duration::from_millis(600))
        .build()
}

/// Checks whether `base/api/health` is reachable and matches `expected_server_id` (if non-empty).
pub fn probe_health(base: &str, expected_server_id: &str) -> bool {
    let url = format!("{}{}{}", base.trim_end_matches('/'), rules::API_PREFIX, paths::HEALTH);
    let Ok(resp) = quick_agent().get(&url).call() else { return false };
    let Ok(h) = resp.into_json::<HealthStatus>() else { return false };
    h.status == "ok" && (expected_server_id.is_empty() || h.server_id.is_empty() || h.server_id == expected_server_id)
}

/// Picks LAN when reachable on the home network, otherwise falls back to WAN.
pub fn pick_best_server(wan: &str, lan: &str, expected_server_id: &str) -> String {
    if !lan.is_empty() && probe_health(lan, expected_server_id) {
        return lan.to_string();
    }
    if !wan.is_empty() {
        return wan.to_string();
    }
    lan.to_string()
}

pub enum PairOutcome {
    Approved(Session),
    Pending { base: String, id: String, verify_code: String, poll_token: String, wan: String, lan: String },
}

/// Claims a `nekocloud://pair?...` URI copied from Web Admin.
pub fn claim_pair_uri(raw: &str) -> R<PairOutcome> {
    let link = parse_pair_uri(raw).ok_or_else(|| t!("api.pair.invalid_link").to_string())?;
    let base = pick_best_server(&link.wan, &link.lan, "");
    check_cleartext(&base)?;
    let reply: PairClaimReply = agent()
        .post(&format!("{base}{}{}", rules::API_PREFIX, paths::PAIR_CLAIM))
        .send_json(serde_json::json!({
            "code": link.code,
            "deviceName": computer_name(),
            "platform": "windows",
        }))
        .map_err(err)?
        .into_json()
        .map_err(|e| e.to_string())?;
    pair_reply_to_outcome(base, &link.wan, &link.lan, reply)
}

/// Polls once for approval of a pending pairing request.
pub fn poll_pair(base: &str, id: &str, poll_token: &str, wan: &str, lan: &str) -> R<PairOutcome> {
    let reply: PairClaimReply = agent()
        .post(&format!("{base}{}{}", rules::API_PREFIX, paths::PAIR_POLL))
        .send_json(serde_json::json!({ "id": id, "pollToken": poll_token }))
        .map_err(err)?
        .into_json()
        .map_err(|e| e.to_string())?;
    pair_reply_to_outcome(base.to_string(), wan, lan, reply)
}

fn pair_reply_to_outcome(base: String, fallback_wan: &str, fallback_lan: &str, reply: PairClaimReply) -> R<PairOutcome> {
    let wan = if !reply.wan_server.is_empty() { reply.wan_server } else { fallback_wan.to_string() };
    let lan = if !reply.lan_server.is_empty() { reply.lan_server } else { fallback_lan.to_string() };
    match reply.status.as_str() {
        "approved" => {
            let token = reply.token.ok_or_else(|| t!("api.pair.no_token").to_string())?;
            let user = reply.user.ok_or_else(|| t!("api.pair.no_user").to_string())?;
            // Save WAN as the canonical address; Session::base() switches to LAN while at home.
            Ok(PairOutcome::Approved(Session {
                server: if !wan.is_empty() { wan } else if !lan.is_empty() { lan.clone() } else { base },
                token,
                username: user.username,
                server_id: reply.server_id,
                lan_server: lan,
            }))
        }
        "pending" => Ok(PairOutcome::Pending {
            base,
            id: reply.id,
            verify_code: reply.verify_code,
            poll_token: reply.poll_token.unwrap_or_default(),
            wan,
            lan,
        }),
        "rejected" => Err(t!("api.pair.rejected").into()),
        "expired" => Err(t!("api.pair.expired").into()),
        other => Err(t!("api.pair.unknown_status", status = other)),
    }
}

impl Session {
    /// The route to use right now: LAN when it answers as the same server, else the saved (WAN) address.
    /// Never persisted, so leaving home falls back to WAN on the next re-probe.
    fn base(&self) -> String {
        use std::sync::Mutex;
        use std::time::Instant;
        // shortcut: re-probes LAN at most once a minute instead of watching network changes; fine for desktop.
        // (token, active route, current WAN, probed at)
        static ROUTE: Mutex<Option<(String, String, String, Instant)>> = Mutex::new(None);
        let mut wan = self.server.clone();
        if let Some((tok, active, cur, at)) = ROUTE.lock().unwrap().as_ref() {
            if *tok == self.token {
                wan = cur.clone();
                if at.elapsed() < Duration::from_secs(60) {
                    return active.clone();
                }
            }
        }
        // http:// servers are LAN-only pairings (cleartext rule), so they can also learn a WAN address.
        let lan = if !self.lan_server.is_empty() { self.lan_server.clone() } else { self.server.clone() };
        if self.lan_server.is_empty() && !self.server.starts_with("http://") {
            return wan;
        }
        let active = match self.lan_proof(&lan) {
            Some(offered) => {
                if let Some(next) = adopt_wan(&wan, &offered) {
                    self.persist_wan(&next);
                    wan = next;
                }
                lan
            }
            None => wan.clone(),
        };
        *ROUTE.lock().unwrap() = Some((self.token.clone(), active.clone(), wan, Instant::now()));
        active
    }

    /// The server's current WAN address if the LAN host proves it holds this session (HMAC over a
    /// fresh nonce), so the token never goes over cleartext to a look-alike host on someone else's Wi-Fi.
    fn lan_proof(&self, lan: &str) -> Option<String> {
        let th = cng_hash(None, self.token.as_bytes());
        let nonce = new_uuid().replace('-', "");
        let url = format!("{}{}{}", lan.trim_end_matches('/'), rules::API_PREFIX, paths::HEALTH);
        let resp = quick_agent().get(&url).query("key", &th[..16]).query("nonce", &nonce).call().ok()?;
        let h = resp.into_json::<HealthStatus>().ok()?;
        (h.status == "ok" && h.proof == cng_hash(Some(th.as_bytes()), nonce.as_bytes())).then_some(h.wan)
    }

    /// Saves a renamed / newly added WAN address so the next launch outside home uses it.
    fn persist_wan(&self, wan: &str) {
        update_settings(|s| {
            if let Some(sess) = s.session.as_mut().filter(|x| x.token == self.token) {
                if sess.lan_server.is_empty() {
                    sess.lan_server = sess.server.clone(); // was a LAN-only pairing
                }
                sess.server = wan.to_string();
            }
        });
    }

    fn req(&self, method: &str, path: &str, query: &[(&str, &str)]) -> ureq::Request {
        let mut r = agent()
            .request(method, &format!("{}{}{path}", self.base(), rules::API_PREFIX))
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

    /// A raw GET reply, passing `range` on, for relaying a stream (Neko Music's local player proxy).
    pub fn get_raw(&self, path: &str, range: Option<&str>) -> R<ureq::Response> {
        let mut r = self.req("GET", path, &[]);
        if let Some(v) = range {
            r = r.set("Range", v);
        }
        r.call().map_err(err)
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

    /// PUTs a local file to an upload call. Proxies such as Cloudflare refuse a body over 100 MB, so
    /// a larger file goes up in chunks the server stages, and the last one goes to the call with
    /// &part=. The outer error is the local file's; the inner one is ureq's, so callers can match a 409.
    #[allow(clippy::result_large_err)]
    fn put_file(&self, path: &str, query: &[(&str, &str)], local: &Path) -> R<Result<ureq::Response, ureq::Error>> {
        let meta = std::fs::metadata(local).map_err(|e| e.to_string())?;
        let mtime = meta.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map(|d| d.as_millis()).unwrap_or(0);
        let f = std::fs::File::open(local).map_err(|e| e.to_string())?;
        let put = |path: &str, query: &[(&str, &str)], len: u64| {
            self.req("PUT", path, query)
                .set("Content-Length", &len.to_string())
                .set("X-Mtime", &mtime.to_string())
                .send((&f).take(len))
        };
        let (size, chunk) = (meta.len(), rules::UPLOAD_CHUNK_BYTES);
        if size <= chunk {
            return Ok(put(path, query, size));
        }
        let part = new_uuid();
        let mut at = 0;
        while at + chunk < size {
            if let Err(e) = put(&paths::upload_part(&part), &[("offset", &at.to_string())], chunk) {
                return Ok(Err(e));
            }
            at += chunk;
        }
        Ok(put(path, &[query, &[("part", part.as_str())]].concat(), size - at))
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
        let r = self.put_file(paths::FILE_UPLOAD, &[("lib", lib), ("path", remote), ("overwrite", if overwrite { "1" } else { "0" })], local)?;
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

    /// Which revisions the NAS already has from this device.
    pub fn backup_check(&self, device: &str, items: &[BackupCheckItem]) -> R<Vec<bool>> {
        let body = serde_json::json!({ "items": items });
        let r: BackupCheckReply = self.req("POST", &paths::backup_check(device), &[]).send_json(body).map_err(err)?.into_json().map_err(|e| e.to_string())?;
        if r.content_checked && r.done.len() == items.len() {
            Ok(r.done)
        } else {
            // Older servers ignore the digest. Upload so the server compares the actual bytes.
            Ok(vec![false; items.len()])
        }
    }

    /// Uploads one file; the NAS picks its path by the device's rule. Returns where it went and
    /// whether the NAS already had it.
    pub fn backup_upload(&self, device: &str, source: &str, name: &str, local: &Path) -> R<(String, bool)> {
        let r: BackupUploadReply = self
            .put_file(&paths::backup_upload(device), &[("source", source), ("name", name)], local)?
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

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

/// SHA-256 (no secret) or HMAC-SHA256 (with secret) via CNG's one-shot BCryptHash.
fn cng_hash(secret: Option<&[u8]>, input: &[u8]) -> String {
    use windows::Win32::Security::Cryptography::{BCRYPT_HMAC_SHA256_ALG_HANDLE, BCRYPT_SHA256_ALG_HANDLE, BCryptHash};
    let mut out = [0u8; 32];
    let alg = if secret.is_some() { BCRYPT_HMAC_SHA256_ALG_HANDLE } else { BCRYPT_SHA256_ALG_HANDLE };
    let _ = unsafe { BCryptHash(alg, secret, input, &mut out) };
    hex(&out)
}

/// Hash a file without loading it into memory. Count the same bytes we hash.
pub fn backup_fingerprint(path: &Path) -> R<(u64, String)> {
    use windows::Win32::Security::Cryptography::{
        BCRYPT_HASH_HANDLE, BCRYPT_SHA256_ALG_HANDLE, BCryptCreateHash, BCryptDestroyHash,
        BCryptFinishHash, BCryptHashData,
    };
    let mut file = std::fs::File::open(path).map_err(|e| e.to_string())?;
    let mut hash = BCRYPT_HASH_HANDLE::default();
    unsafe { BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &mut hash, None, None, 0) }
        .ok()
        .map_err(|e| e.to_string())?;
    let result = (|| {
        let mut buffer = [0u8; 64 * 1024];
        let mut size = 0u64;
        loop {
            let n = file.read(&mut buffer).map_err(|e| e.to_string())?;
            if n == 0 {
                break;
            }
            unsafe { BCryptHashData(hash, &buffer[..n], 0) }.ok().map_err(|e| e.to_string())?;
            size += n as u64;
        }
        let mut out = [0u8; 32];
        unsafe { BCryptFinishHash(hash, &mut out, 0) }.ok().map_err(|e| e.to_string())?;
        Ok((size, hex(&out)))
    })();
    let _ = unsafe { BCryptDestroyHash(hash) };
    result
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

const DPAPI_PREFIX: &str = "dpapi:";

fn dpapi_protect(plain: &str) -> Option<String> {
    use windows::Win32::Foundation::{HLOCAL, LocalFree};
    use windows::Win32::Security::Cryptography::{CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN, CryptProtectData};
    if plain.is_empty() {
        return Some(String::new());
    }
    let mut input = plain.as_bytes().to_vec();
    let in_blob = CRYPT_INTEGER_BLOB { cbData: input.len() as u32, pbData: input.as_mut_ptr() };
    let mut out_blob = CRYPT_INTEGER_BLOB::default();
    let ok = unsafe { CryptProtectData(&in_blob, None, None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out_blob) };
    if ok.is_err() || out_blob.pbData.is_null() {
        return None;
    }
    let bytes = unsafe { std::slice::from_raw_parts(out_blob.pbData, out_blob.cbData as usize) };
    let mut hex = String::with_capacity(DPAPI_PREFIX.len() + bytes.len() * 2);
    hex.push_str(DPAPI_PREFIX);
    for b in bytes {
        hex.push_str(&format!("{b:02x}"));
    }
    unsafe { let _ = LocalFree(Some(HLOCAL(out_blob.pbData as *mut _))); }
    Some(hex)
}

fn dpapi_unprotect(stored: &str) -> Option<String> {
    use windows::Win32::Foundation::{HLOCAL, LocalFree};
    use windows::Win32::Security::Cryptography::{CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN, CryptUnprotectData};
    let Some(hex) = stored.strip_prefix(DPAPI_PREFIX) else {
        return Some(stored.to_string()); // legacy plaintext token: accepted once, encrypted on next save
    };
    if hex.len() % 2 != 0 {
        return None;
    }
    let mut raw = Vec::with_capacity(hex.len() / 2);
    for i in (0..hex.len()).step_by(2) {
        raw.push(u8::from_str_radix(&hex[i..i + 2], 16).ok()?);
    }
    let in_blob = CRYPT_INTEGER_BLOB { cbData: raw.len() as u32, pbData: raw.as_mut_ptr() };
    let mut out_blob = CRYPT_INTEGER_BLOB::default();
    let ok = unsafe { CryptUnprotectData(&in_blob, None, None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out_blob) };
    if ok.is_err() || out_blob.pbData.is_null() {
        return None;
    }
    let bytes = unsafe { std::slice::from_raw_parts(out_blob.pbData, out_blob.cbData as usize) };
    let plain = String::from_utf8(bytes.to_vec()).ok();
    unsafe { let _ = LocalFree(Some(HLOCAL(out_blob.pbData as *mut _))); }
    plain
}

pub fn load_settings() -> Settings {
    let mut s: Settings = std::fs::read(settings_path()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
    if let Some(sess) = s.session.as_mut() {
        match dpapi_unprotect(&sess.token) {
            Some(tok) if !tok.is_empty() => sess.token = tok,
            _ => s.session = None,
        }
    }
    s
}

/// Persists settings to %APPDATA%\NekoCloud\settings.json with the session token protected by Windows DPAPI.
pub fn save_settings(s: &Settings) {
    let p = settings_path();
    let _ = std::fs::create_dir_all(p.parent().unwrap());
    let mut to_save = s.clone();
    if let Some(sess) = to_save.session.as_mut() {
        if !sess.token.is_empty() && !sess.token.starts_with(DPAPI_PREFIX) {
            if let Some(enc) = dpapi_protect(&sess.token) {
                sess.token = enc;
            }
        }
    }
    if let Ok(b) = serde_json::to_vec_pretty(&to_save) {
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
    let (Some(y), Some(m), Some(d)) = (p(0, 4), p(5, 7), p(8, 10)) else { return t!("api.date.unknown").into() };
    // Sakamoto's day-of-week, 0 = Sunday.
    const T: [i64; 12] = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4];
    let yy = if m < 3 { y - 1 } else { y };
    let w = (yy + yy / 4 - yy / 100 + yy / 400 + T[(m - 1) as usize] + d).rem_euclid(7);
    let weekday = [
        t!("api.weekday.sun"),
        t!("api.weekday.mon"),
        t!("api.weekday.tue"),
        t!("api.weekday.wed"),
        t!("api.weekday.thu"),
        t!("api.weekday.fri"),
        t!("api.weekday.sat"),
    ][w as usize];
    t!("api.date.day", year = y, month = m, day = d, weekday = weekday)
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
        assert_eq!(normalize_server("my-neko.duckdns.org"), "https://my-neko.duckdns.org");
        assert_eq!(normalize_server("https://x"), "https://x");
    }

    #[test]
    fn cleartext_only_on_lan() {
        assert!(check_cleartext("http://192.168.1.24:8080").is_ok());
        assert!(check_cleartext("http://nas.local").is_ok());
        assert!(check_cleartext("https://my-neko.duckdns.org").is_ok());
        assert!(check_cleartext("http://my-neko.duckdns.org").is_err());
        assert!(check_cleartext("http://8.8.8.8:8080").is_err());
    }

    #[test]
    fn adopts_only_new_safe_wan() {
        let cur = "https://old.tail1.ts.net";
        assert_eq!(adopt_wan(cur, "https://neko.tail1.ts.net/").as_deref(), Some("https://neko.tail1.ts.net"));
        assert_eq!(adopt_wan(cur, cur), None);
        assert_eq!(adopt_wan(cur, ""), None);
        assert_eq!(adopt_wan(cur, "http://evil.example.com"), None);
        assert_eq!(adopt_wan("http://192.168.1.24:8080", "https://neko.tail1.ts.net").as_deref(), Some("https://neko.tail1.ts.net"));
    }

    #[test]
    fn cng_hash_vectors() {
        assert_eq!(cng_hash(None, b"abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        assert_eq!(
            cng_hash(Some(b"key"), b"The quick brown fox jumps over the lazy dog"),
            "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8"
        );
    }

    #[test]
    fn backup_fingerprint_detects_same_size_revisions() {
        let path = std::env::temp_dir().join(format!("neko-fingerprint-{}", new_uuid()));
        let mut bytes = vec![b'a'; 70_000];
        std::fs::write(&path, &bytes).unwrap();
        let first = backup_fingerprint(&path).unwrap();
        assert_eq!(first, (bytes.len() as u64, cng_hash(None, &bytes)));
        bytes[69_999] = b'b';
        std::fs::write(&path, &bytes).unwrap();
        let second = backup_fingerprint(&path);
        std::fs::remove_file(path).unwrap();
        assert_eq!(second.unwrap(), (first.0, cng_hash(None, &bytes)));
        assert_ne!(first.1, cng_hash(None, &bytes));
    }

    #[test]
    fn dpapi_token_roundtrip() {
        let secret = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        let enc = dpapi_protect(secret).expect("dpapi_protect");
        assert!(enc.starts_with(DPAPI_PREFIX));
        assert!(!enc.contains(secret));
        let dec = dpapi_unprotect(&enc).expect("dpapi_unprotect");
        assert_eq!(dec, secret);
    }

    #[test]
    fn shared_fixtures_conformance() {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Fixtures {
            normalize_server: Vec<StrCase>,
            parse_pair_uri: Vec<PairUriCase>,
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
        struct PairUriCase { input: String, valid: bool, wan: String, lan: String, code: String }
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
        for c in &fx.parse_pair_uri {
            let got = parse_pair_uri(&c.input);
            assert_eq!(got.is_some(), c.valid, "parse_pair_uri({:?})", c.input);
            if let Some(p) = got {
                assert_eq!(p.wan, c.wan);
                assert_eq!(p.lan, c.lan);
                assert_eq!(p.code, c.code);
            }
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
