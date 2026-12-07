//! Neko Drive: the NAS as a folder in File Explorer, like Google Drive's streaming mode.
//!
//! Built on the Windows Cloud Files API. `%USERPROFILE%\Neko Cloud` is registered as a sync root
//! (it shows in Explorer's navigation pane), with one folder per library. Folders are listed on
//! demand when opened, and files are placeholders that download when something reads them. Local
//! adds, edits, deletes and renames go back to the server; deletes land in the library's trash.

use crate::api::{self, Entry, Library, Session};
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::io::Read;
use std::os::windows::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock, mpsc};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use windows::Storage::Provider::*;
use windows::Storage::StorageFolder;
use windows::Win32::Foundation::*;
use windows::Win32::Storage::CloudFilters::*;
use windows::Win32::Storage::FileSystem::*;
use windows::Win32::System::Threading::CreateMutexW;
use windows::core::{HRESULT, HSTRING, PCWSTR};

const CHUNK: usize = 1 << 20; // hydration transfer size; a multiple of 4 KiB as CfExecute requires
const SETTLE: Duration = Duration::from_secs(2); // wait for writers to finish before uploading
const RETRY: Duration = Duration::from_secs(15);
const RECALL_ON_DATA_ACCESS: u32 = 0x0040_0000; // FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS: data still in the cloud

use api::drive_root as root_dir;

fn sync_root_id(user: &str) -> String {
    // Explorer's format is provider!user-SID!account; any stable per-user middle part works.
    let win_user = std::env::var("USERNAME").unwrap_or_default();
    format!("NekoCloud!{win_user}!{user}")
}

pub fn log(msg: impl AsRef<str>) {
    use std::io::Write;
    let base = std::env::var_os("LOCALAPPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    let p = base.join("NekoCloud").join("drive.log");
    let _ = std::fs::create_dir_all(p.parent().unwrap());
    let secs = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(p) {
        let _ = writeln!(f, "{secs} {}", msg.as_ref());
    }
}

// ---- registration ----

fn register(s: &Session) -> windows::core::Result<()> {
    let root = root_dir();
    std::fs::create_dir_all(&root).map_err(|e| windows::core::Error::new(E_FAIL, e.to_string()))?;
    let info = StorageProviderSyncRootInfo::new()?;
    info.SetId(&HSTRING::from(sync_root_id(&s.username)))?;
    info.SetPath(&StorageFolder::GetFolderFromPathAsync(&HSTRING::from(root.as_os_str()))?.join()?)?;
    info.SetDisplayNameResource(&HSTRING::from("Neko Cloud"))?;
    let sysroot = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
    // shortcut: borrows the stock folder icon from imageres.dll; ship our own .ico in the exe for branding.
    info.SetIconResource(&HSTRING::from(format!(r"{sysroot}\System32\imageres.dll,-3")))?;
    info.SetHydrationPolicy(StorageProviderHydrationPolicy::Full)?;
    info.SetHydrationPolicyModifier(StorageProviderHydrationPolicyModifier::AutoDehydrationAllowed)?;
    info.SetPopulationPolicy(StorageProviderPopulationPolicy::Full)?;
    info.SetInSyncPolicy(StorageProviderInSyncPolicy::FileCreationTime | StorageProviderInSyncPolicy::DirectoryCreationTime)?;
    info.SetHardlinkPolicy(StorageProviderHardlinkPolicy::None)?;
    info.SetShowSiblingsAsGroup(false)?;
    info.SetVersion(&HSTRING::from(env!("CARGO_PKG_VERSION")))?;
    info.SetProtectionMode(StorageProviderProtectionMode::Personal)?;
    let def = StorageProviderItemPropertyDefinition::new()?;
    def.SetId(NOT_UPLOADED)?;
    def.SetDisplayNameResource(&HSTRING::from(t!("drive.status.not_uploaded")))?;
    info.StorageProviderItemPropertyDefinitions()?.Append(&def)?;
    StorageProviderSyncRootManager::Register(&info)
}

/// Removes every Neko Cloud sync root of this Windows user (the folder and its files stay).
pub fn unregister_all() {
    let Ok(roots) = StorageProviderSyncRootManager::GetCurrentSyncRoots() else { return };
    for r in roots {
        if let Ok(id) = r.Id() {
            if id.to_string().starts_with("NekoCloud!") {
                if let Err(e) = StorageProviderSyncRootManager::Unregister(&id) {
                    log(format!("unregister {id}: {e}"));
                }
            }
        }
    }
}

fn set_autostart(on: bool) {
    use std::os::windows::process::CommandExt;
    let key = r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run";
    let mut c = std::process::Command::new("reg");
    if on {
        let exe = std::env::current_exe().unwrap_or_default();
        c.args(["add", key, "/v", "NekoDrive", "/t", "REG_SZ", "/d", &format!("\"{}\"", exe.display()), "/f"]);
    } else {
        c.args(["delete", key, "/v", "NekoDrive", "/f"]);
    }
    let _ = c.creation_flags(0x0800_0000).output(); // CREATE_NO_WINDOW
}

// ---- engine ----

const VIEW_ONLY: &str = "你只能檢視這個儲存空間"; // log/error text only; Explorer shows drive.status.view_only_not_uploaded
const NOT_UPLOADED: i32 = 1; // custom state id registered with the sync root

/// Shows (on) or clears a red X with the reason in Explorer's Status column. Set on the plain local
/// item, not a placeholder, so deleting it never reaches on_delete (which would refuse it as view-only).
fn set_not_uploaded(p: &Path, dir: bool, on: bool) -> windows::core::Result<()> {
    use windows::Storage::{IStorageItem, StorageFile};
    use windows::core::Interface;
    let path = HSTRING::from(p.as_os_str());
    let item: IStorageItem =
        if dir { StorageFolder::GetFolderFromPathAsync(&path)?.join()?.cast()? } else { StorageFile::GetFileFromPathAsync(&path)?.join()?.cast()? };
    if !on {
        return StorageProviderItemProperties::SetAsync(&item, &windows_collections::IIterable::from(Vec::<Option<StorageProviderItemProperty>>::new()))?.join();
    }
    let prop = StorageProviderItemProperty::new()?;
    prop.SetId(NOT_UPLOADED)?;
    prop.SetValue(&HSTRING::from(t!("drive.status.view_only_not_uploaded")))?;
    let sysroot = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
    prop.SetIconResource(&HSTRING::from(format!(r"{sysroot}\System32\imageres.dll,-1402")))?; // the stock cloud "sync error" X
    StorageProviderItemProperties::SetAsync(&item, &windows_collections::IIterable::from(vec![Some(prop)]))?.join()
}

struct Engine {
    s: Session,
    root: PathBuf,
    libs: Mutex<Vec<Library>>,
    opened: Mutex<HashSet<PathBuf>>, // folders listed from the server; kept fresh by refresh()
    blocked: Mutex<HashSet<PathBuf>>, // local items not uploaded because their library is view-only
}

static ENGINE: OnceLock<Engine> = OnceLock::new();

fn eng() -> &'static Engine {
    ENGINE.get().expect("engine set before connecting")
}

impl Engine {
    /// Path components below the sync root (case-insensitive, as NTFS is); None if outside it.
    fn parts(&self, p: &Path) -> Option<Vec<String>> {
        let root = self.root.to_string_lossy().to_lowercase();
        let full = p.to_string_lossy();
        if !full.to_lowercase().starts_with(&root) {
            return None;
        }
        let rest = &full[root.len()..];
        if !(rest.is_empty() || rest.starts_with('\\')) {
            return None;
        }
        Some(rest.split('\\').filter(|c| !c.is_empty()).map(String::from).collect())
    }

    fn library(&self, name: &str) -> Option<Library> {
        let find = |v: &Vec<Library>| v.iter().find(|l| l.name == name).cloned();
        if let Some(l) = find(&self.libs.lock().unwrap()) {
            return Some(l);
        }
        let fresh: Vec<Library> = self.s.get("/libraries", &[]).ok()?;
        let l = find(&fresh);
        *self.libs.lock().unwrap() = fresh;
        l
    }

    /// Local path -> (library, server path). The library root maps to ".".
    fn remote(&self, p: &Path) -> Option<(Library, String)> {
        let parts = self.parts(p)?;
        let lib = self.library(parts.first()?)?;
        let rel = if parts.len() == 1 { ".".to_string() } else { parts[1..].join("/") };
        Some((lib, rel))
    }

    fn list(&self, dir: &Path) -> api::R<Vec<Entry>> {
        let parts = self.parts(dir).ok_or("不在同步資料夾內")?;
        if parts.is_empty() {
            let libs: Vec<Library> = self.s.get("/libraries", &[])?;
            *self.libs.lock().unwrap() = libs.clone();
            return Ok(libs.into_iter().map(|l| Entry { name: l.name, path: ".".into(), dir: true, ..Default::default() }).collect());
        }
        let (lib, rel) = self.remote(dir).ok_or("找不到這個儲存空間")?;
        let l: api::Listing = self.s.get("/files", &[("lib", &lib.id), ("path", &rel)])?;
        Ok(l.entries.into_iter().filter(|e| !e.name.starts_with(".neko")).collect())
    }

    fn delete(&self, p: &Path) -> api::R<()> {
        let (lib, rel) = self.remote(p).ok_or("不能刪除儲存空間本身")?;
        if rel == "." {
            return Err("不能刪除儲存空間本身".into());
        }
        if lib.role == "view" {
            return Err(VIEW_ONLY.into());
        }
        match self.s.send("DELETE", "/files", &[("lib", &lib.id), ("path", &rel)], None) {
            Err(e) if e.contains("404") || e.contains("not found") || e.contains("找不到") => Ok(()),
            r => r,
        }
    }

    fn rename(&self, from: &Path, to: &Path) -> api::R<()> {
        if self.parts(to).is_none() {
            return self.delete(from); // moved out of Neko Cloud, e.g. into the Recycle Bin
        }
        let (la, a) = self.remote(from).ok_or("不能移動儲存空間本身")?;
        let (lb, b) = self.remote(to).ok_or("只能移到儲存空間裡")?;
        if a == "." || b == "." {
            return Err("不能移動或改名儲存空間本身".into());
        }
        if la.role == "view" || lb.role == "view" {
            return Err(VIEW_ONLY.into());
        }
        if la.id != lb.id {
            // shortcut: cross-library moves are refused; do download+upload+delete if users need it.
            return Err("不能在不同儲存空間之間移動".into());
        }
        self.s.send("POST", "/files/move", &[], Some(serde_json::json!({ "lib": la.id, "from": a, "to": b })))
    }

    /// Pushes one changed local item to the server. false = try again later.
    fn push(&self, p: &Path) -> bool {
        let Ok(meta) = std::fs::symlink_metadata(p) else { return true }; // gone again
        let name = p.file_name().map(|n| n.to_string_lossy().to_lowercase()).unwrap_or_default();
        if name.starts_with("~$") || name.ends_with(".tmp") || name.starts_with(".neko") || name == "desktop.ini" {
            return true;
        }
        let Some((lib, rel)) = self.remote(p) else { return true }; // loose items at the top level have no library
        if rel == "." {
            return true;
        }
        let state = match placeholder_in_sync(p) {
            Ok(Some(true)) => return true,
            Ok(s) => s,
            Err(_) => return false, // locked by its writer
        };
        if lib.role == "view" {
            // No Cloud Files hook refuses a local create/write, so flag the item in Explorer instead.
            log(format!("upload {}: {VIEW_ONLY}", p.display()));
            if let Err(e) = set_not_uploaded(p, meta.is_dir(), true) {
                log(format!("mark not uploaded {}: {e}", p.display()));
            }
            self.blocked.lock().unwrap().insert(p.to_path_buf()); // refresh() retries it if edit access comes
            return true; // done for now: retrying would only get 403
        }
        if self.blocked.lock().unwrap().remove(p) {
            let _ = set_not_uploaded(p, meta.is_dir(), false); // about to upload: drop the red X
        }
        let convert = state.is_none();
        if meta.is_dir() {
            // mkdir fails harmlessly when the folder is already there.
            let _ = self.s.send("POST", "/files/mkdir", &[], Some(serde_json::json!({ "lib": lib.id, "path": rel })));
            self.opened.lock().unwrap().insert(p.to_path_buf()); // created here, so refresh() never saw it listed
            return mark_in_sync(p, convert, &rel);
        }
        if !convert && meta.file_attributes() & RECALL_ON_DATA_ACCESS != 0 {
            return mark_in_sync(p, false, &rel); // only metadata changed; the data is the server's
        }
        let before = (meta.len(), meta.modified().ok());
        if let Err(e) = self.s.upload_replace(&lib.id, &rel, p) {
            log(format!("upload {}: {e}", p.display()));
            return false;
        }
        let after = std::fs::metadata(p).map(|m| (m.len(), m.modified().ok())).ok();
        if after != Some(before) {
            return false; // written again while uploading; send the newer copy next round
        }
        log(format!("uploaded {}", p.display()));
        mark_in_sync(p, convert, &rel)
    }
}

/// None = not a placeholder (a new local item); Some(in_sync) otherwise.
fn placeholder_in_sync(p: &Path) -> std::io::Result<Option<bool>> {
    use std::os::windows::fs::OpenOptionsExt;
    use std::os::windows::io::AsRawHandle;
    let f = std::fs::OpenOptions::new()
        .access_mode(FILE_READ_ATTRIBUTES.0)
        .share_mode((FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE).0)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS.0)
        .open(p)?;
    let mut buf = [0u64; 64]; // CF_PLACEHOLDER_BASIC_INFO plus a little identity
    let mut got = 0u32;
    let r = unsafe {
        CfGetPlaceholderInfo(
            HANDLE(f.as_raw_handle()),
            CF_PLACEHOLDER_INFO_BASIC,
            buf.as_mut_ptr() as *mut c_void,
            std::mem::size_of_val(&buf) as u32,
            Some(&mut got),
        )
    };
    match r {
        Ok(()) => Ok(Some(unsafe { (*(buf.as_ptr() as *const CF_PLACEHOLDER_BASIC_INFO)).InSyncState } == CF_IN_SYNC_STATE_IN_SYNC)),
        Err(e) if e.code() == HRESULT::from_win32(ERROR_MORE_DATA.0) => {
            Ok(Some(unsafe { (*(buf.as_ptr() as *const CF_PLACEHOLDER_BASIC_INFO)).InSyncState } == CF_IN_SYNC_STATE_IN_SYNC))
        }
        Err(_) => Ok(None),
    }
}

fn mark_in_sync(p: &Path, convert: bool, identity: &str) -> bool {
    unsafe {
        let ph = match CfOpenFileWithOplock(&HSTRING::from(p.as_os_str()), CF_OPEN_FILE_FLAG_WRITE_ACCESS) {
            Ok(h) => h,
            Err(_) => return false,
        };
        let h = CfGetWin32HandleFromProtectedHandle(ph);
        let r = if convert {
            CfConvertToPlaceholder(h, Some(identity.as_ptr() as *const c_void), identity.len() as u32, CF_CONVERT_FLAG_MARK_IN_SYNC, None, None)
        } else {
            CfSetInSyncState(h, CF_IN_SYNC_STATE_IN_SYNC, CF_SET_IN_SYNC_FLAG_NONE, None)
        };
        CfCloseHandle(ph);
        if let Err(e) = &r {
            log(format!("mark in sync {}: {e}", p.display()));
        }
        r.is_ok()
    }
}

// ---- Cloud Files callbacks ----

unsafe fn info_path(i: &CF_CALLBACK_INFO, p: PCWSTR) -> PathBuf {
    let vol = unsafe { i.VolumeDosName.to_string() }.unwrap_or_default();
    PathBuf::from(format!("{vol}{}", unsafe { p.to_string() }.unwrap_or_default()))
}

macro_rules! op_size {
    ($p:expr, $field:ident) => {
        (std::mem::offset_of!(CF_OPERATION_PARAMETERS, Anonymous) + unsafe { std::mem::size_of_val(&$p.Anonymous.$field) }) as u32
    };
}

unsafe fn execute(i: &CF_CALLBACK_INFO, ty: CF_OPERATION_TYPE, params: &mut CF_OPERATION_PARAMETERS) -> windows::core::Result<()> {
    let op = CF_OPERATION_INFO {
        StructSize: std::mem::size_of::<CF_OPERATION_INFO>() as u32,
        Type: ty,
        ConnectionKey: i.ConnectionKey,
        TransferKey: i.TransferKey,
        CorrelationVector: i.CorrelationVector,
        SyncStatus: std::ptr::null(),
        RequestKey: i.RequestKey,
    };
    unsafe { CfExecute(&op, params) }
}

unsafe fn transfer(i: &CF_CALLBACK_INFO, status: NTSTATUS, buf: *const u8, offset: i64, len: i64) -> windows::core::Result<()> {
    let mut p: CF_OPERATION_PARAMETERS = unsafe { std::mem::zeroed() };
    p.ParamSize = op_size!(p, TransferData);
    unsafe {
        p.Anonymous.TransferData.CompletionStatus = status;
        p.Anonymous.TransferData.Buffer = buf as *const c_void;
        p.Anonymous.TransferData.Offset = offset;
        p.Anonymous.TransferData.Length = len;
        execute(i, CF_OPERATION_TYPE_TRANSFER_DATA, &mut p)
    }
}

/// Something opened a placeholder: stream its bytes from the server.
unsafe extern "system" fn on_fetch_data(info: *const CF_CALLBACK_INFO, params: *const CF_CALLBACK_PARAMETERS) {
    let i = unsafe { &*info };
    let fd = unsafe { (*params).Anonymous.FetchData };
    let path = unsafe { info_path(i, i.NormalizedPath) };
    let start = fd.RequiredFileOffset;
    let r = std::panic::catch_unwind(|| -> api::R<()> {
        let (lib, rel) = eng().remote(&path).ok_or("找不到這個檔案的儲存空間")?;
        let mut body = eng().s.download_from(&lib.id, &rel, start as u64)?;
        let mut buf = vec![0u8; CHUNK];
        let mut off = start;
        loop {
            let mut n = 0;
            while n < CHUNK {
                match body.read(&mut buf[n..]) {
                    Ok(0) => break,
                    Ok(k) => n += k,
                    Err(e) => return Err(e.to_string()),
                }
            }
            if n == 0 {
                return Ok(());
            }
            unsafe { transfer(i, STATUS_SUCCESS, buf.as_ptr(), off, n as i64) }.map_err(|e| e.to_string())?;
            off += n as i64;
            if n < CHUNK {
                return Ok(());
            }
        }
    });
    let err = match r {
        Ok(Ok(())) => return,
        Ok(Err(e)) => e,
        Err(_) => "panic".into(),
    };
    log(format!("fetch {}: {err}", path.display()));
    let _ = unsafe { transfer(i, STATUS_UNSUCCESSFUL, std::ptr::null(), start, fd.RequiredLength) };
}

/// Explorer (or anything) listed a folder: create placeholders for what the server has.
unsafe extern "system" fn on_fetch_placeholders(info: *const CF_CALLBACK_INFO, _: *const CF_CALLBACK_PARAMETERS) {
    let i = unsafe { &*info };
    let dir = unsafe { info_path(i, i.NormalizedPath) };
    let listed = std::panic::catch_unwind(|| eng().list(&dir)).unwrap_or_else(|_| Err("panic".into()));
    let entries = match listed {
        Ok(e) => e,
        Err(e) => {
            log(format!("list {}: {e}", dir.display()));
            Vec::new()
        }
    };
    let names: Vec<Vec<u16>> = entries.iter().map(|e| e.name.encode_utf16().chain([0]).collect()).collect();
    let mut infos = placeholder_infos(&entries, &names);
    let mut p: CF_OPERATION_PARAMETERS = unsafe { std::mem::zeroed() };
    p.ParamSize = op_size!(p, TransferPlaceholders);
    unsafe {
        let tp = &mut p.Anonymous.TransferPlaceholders;
        tp.CompletionStatus = STATUS_SUCCESS;
        tp.PlaceholderTotalCount = infos.len() as i64;
        tp.PlaceholderArray = infos.as_mut_ptr();
        tp.PlaceholderCount = infos.len() as u32;
        // Fully populated from now on; later server changes arrive through refresh().
        tp.Flags = CF_OPERATION_TRANSFER_PLACEHOLDERS_FLAG_DISABLE_ON_DEMAND_POPULATION;
        // Items that already exist locally fail one by one with "already exists"; that's expected.
        let _ = execute(i, CF_OPERATION_TYPE_TRANSFER_PLACEHOLDERS, &mut p);
    }
    eng().opened.lock().unwrap().insert(dir);
}

fn placeholder_infos<'a>(entries: &'a [Entry], names: &'a [Vec<u16>]) -> Vec<CF_PLACEHOLDER_CREATE_INFO> {
    let now = filetime_now();
    entries
        .iter()
        .zip(names)
        .map(|(e, n)| {
            let t = filetime(&e.mtime).unwrap_or(now);
            CF_PLACEHOLDER_CREATE_INFO {
                RelativeFileName: PCWSTR(n.as_ptr()),
                FsMetadata: metadata(e, t),
                FileIdentity: e.path.as_ptr() as *const c_void,
                FileIdentityLength: e.path.len() as u32,
                Flags: CF_PLACEHOLDER_CREATE_FLAG_MARK_IN_SYNC,
                ..Default::default()
            }
        })
        .collect()
}

fn metadata(e: &Entry, t: i64) -> CF_FS_METADATA {
    CF_FS_METADATA {
        BasicInfo: FILE_BASIC_INFO {
            CreationTime: t,
            LastAccessTime: t,
            LastWriteTime: t,
            ChangeTime: t,
            FileAttributes: if e.dir { FILE_ATTRIBUTE_DIRECTORY.0 } else { FILE_ATTRIBUTE_NORMAL.0 },
        },
        FileSize: if e.dir { 0 } else { e.size as i64 },
    }
}

/// Uploads items held back as view-only once their library has become writable; drops ones the
/// user deleted meanwhile.
fn retry_blocked(e: &Engine) {
    let blocked: Vec<PathBuf> = e.blocked.lock().unwrap().iter().cloned().collect();
    if blocked.is_empty() {
        return;
    }
    if let Ok(libs) = e.s.get::<Vec<Library>>("/libraries", &[]) {
        *e.libs.lock().unwrap() = libs;
    }
    for p in blocked {
        if !p.exists() {
            e.blocked.lock().unwrap().remove(&p);
        } else if e.remote(&p).is_some_and(|(l, _)| l.role != "view") {
            e.push(&p); // clears the red X; a failure is left to the next edit like any upload
        }
    }
}

/// Brings folders the user has opened up to date with the server: new server items appear,
/// changed files go back to cloud-only with the new size and date, and files removed on the
/// server disappear. Only in-sync items are touched, so unsent local edits are never lost.
// shortcut: polls every opened folder each round; switch to a server change feed for big trees.
fn refresh() {
    let e = eng();
    retry_blocked(e);
    let dirs: Vec<PathBuf> = e.opened.lock().unwrap().iter().cloned().collect();
    for dir in dirs {
        if !dir.is_dir() {
            e.opened.lock().unwrap().remove(&dir);
            continue;
        }
        let Ok(remote) = e.list(&dir) else { continue };
        let mut local: HashMap<String, std::fs::Metadata> = HashMap::new();
        if let Ok(rd) = std::fs::read_dir(&dir) {
            for d in rd.flatten() {
                if let Ok(m) = d.metadata() {
                    local.insert(d.file_name().to_string_lossy().into_owned(), m);
                }
            }
        }
        let new: Vec<Entry> = remote.iter().filter(|r| !local.contains_key(&r.name)).cloned().collect();
        if !new.is_empty() {
            let names: Vec<Vec<u16>> = new.iter().map(|r| r.name.encode_utf16().chain([0]).collect()).collect();
            let mut infos = placeholder_infos(&new, &names);
            let r = unsafe { CfCreatePlaceholders(&HSTRING::from(dir.as_os_str()), &mut infos, CF_CREATE_FLAG_NONE, None) };
            if let Err(err) = r {
                log(format!("refresh create in {}: {err}", dir.display()));
            }
        }
        let now = filetime_now();
        for r in remote.iter().filter(|r| !r.dir) {
            let Some(m) = local.get(&r.name) else { continue };
            let t = filetime(&r.mtime).unwrap_or(now);
            let local_t = m.last_write_time() as i64;
            if m.is_dir() || (m.len() == r.size && (local_t - t).abs() < 20_000_000) {
                continue; // same size and within 2 s: unchanged
            }
            let p = dir.join(&r.name);
            if let Ok(Some(true)) = placeholder_in_sync(&p) {
                update_placeholder(&p, r, t);
            }
        }
        for (name, m) in &local {
            if m.is_dir() || remote.iter().any(|r| &r.name == name) {
                continue;
            }
            let p = dir.join(name);
            if let Ok(Some(true)) = placeholder_in_sync(&p) {
                log(format!("removed on server: {}", p.display()));
                let _ = std::fs::remove_file(&p);
            }
        }
    }
}

/// After a restart, finds the folders already populated in an earlier run so refresh() keeps them current.
/// Folders still marked RECALL_ON_DATA_ACCESS were never opened and are skipped, so nothing gets listed early.
fn seed_opened(dir: &Path, out: &mut HashSet<PathBuf>) {
    out.insert(dir.to_path_buf());
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    for d in rd.flatten() {
        if let Ok(m) = d.metadata() {
            if m.is_dir() && m.file_attributes() & RECALL_ON_DATA_ACCESS == 0 {
                seed_opened(&d.path(), out);
            }
        }
    }
}

fn update_placeholder(p: &Path, r: &Entry, t: i64) {
    unsafe {
        let Ok(ph) = CfOpenFileWithOplock(&HSTRING::from(p.as_os_str()), CF_OPEN_FILE_FLAG_WRITE_ACCESS) else { return };
        let h = CfGetWin32HandleFromProtectedHandle(ph);
        let meta = metadata(r, t);
        let res = CfUpdatePlaceholder(
            h,
            Some(&meta),
            Some(r.path.as_ptr() as *const c_void),
            r.path.len() as u32,
            None,
            CF_UPDATE_FLAG_MARK_IN_SYNC | CF_UPDATE_FLAG_DEHYDRATE,
            None,
            None,
        );
        CfCloseHandle(ph);
        match res {
            Ok(()) => log(format!("changed on server: {}", p.display())),
            Err(e) => log(format!("update {}: {e}", p.display())),
        }
    }
}

unsafe extern "system" fn on_delete(info: *const CF_CALLBACK_INFO, _: *const CF_CALLBACK_PARAMETERS) {
    let i = unsafe { &*info };
    let path = unsafe { info_path(i, i.NormalizedPath) };
    let r = std::panic::catch_unwind(|| eng().delete(&path)).unwrap_or_else(|_| Err("panic".into()));
    if let Err(e) = &r {
        log(format!("delete {}: {e}", path.display()));
    }
    let mut p: CF_OPERATION_PARAMETERS = unsafe { std::mem::zeroed() };
    p.ParamSize = op_size!(p, AckDelete);
    unsafe {
        p.Anonymous.AckDelete.CompletionStatus = if r.is_ok() { STATUS_SUCCESS } else { STATUS_ACCESS_DENIED };
        let _ = execute(i, CF_OPERATION_TYPE_ACK_DELETE, &mut p);
    }
}

unsafe extern "system" fn on_rename(info: *const CF_CALLBACK_INFO, params: *const CF_CALLBACK_PARAMETERS) {
    let i = unsafe { &*info };
    let from = unsafe { info_path(i, i.NormalizedPath) };
    let to = unsafe { info_path(i, (*params).Anonymous.Rename.TargetPath) };
    let r = std::panic::catch_unwind(|| eng().rename(&from, &to)).unwrap_or_else(|_| Err("panic".into()));
    if let Err(e) = &r {
        log(format!("rename {} -> {}: {e}", from.display(), to.display()));
    }
    let mut p: CF_OPERATION_PARAMETERS = unsafe { std::mem::zeroed() };
    p.ParamSize = op_size!(p, AckRename);
    unsafe {
        p.Anonymous.AckRename.CompletionStatus = if r.is_ok() { STATUS_SUCCESS } else { STATUS_ACCESS_DENIED };
        let _ = execute(i, CF_OPERATION_TYPE_ACK_RENAME, &mut p);
    }
}

struct Table([CF_CALLBACK_REGISTRATION; 5]);
unsafe impl Sync for Table {}
static CALLBACKS: Table = Table([
    CF_CALLBACK_REGISTRATION { Type: CF_CALLBACK_TYPE_FETCH_DATA, Callback: Some(on_fetch_data) },
    CF_CALLBACK_REGISTRATION { Type: CF_CALLBACK_TYPE_FETCH_PLACEHOLDERS, Callback: Some(on_fetch_placeholders) },
    CF_CALLBACK_REGISTRATION { Type: CF_CALLBACK_TYPE_NOTIFY_DELETE, Callback: Some(on_delete) },
    CF_CALLBACK_REGISTRATION { Type: CF_CALLBACK_TYPE_NOTIFY_RENAME, Callback: Some(on_rename) },
    CF_CALLBACK_REGISTRATION { Type: CF_CALLBACK_TYPE_NONE, Callback: None },
]);

// ---- local change watcher ----

fn watch(root: PathBuf, tx: mpsc::Sender<PathBuf>) {
    let h = unsafe {
        CreateFileW(
            &HSTRING::from(root.as_os_str()),
            FILE_LIST_DIRECTORY.0,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            None,
            OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS,
            None,
        )
    };
    let Ok(h) = h else {
        log("watch: cannot open the sync folder");
        return;
    };
    let mut buf = vec![0u32; 16 * 1024]; // u32 for the DWORD alignment ReadDirectoryChangesW needs
    loop {
        let mut got = 0u32;
        let ok = unsafe {
            ReadDirectoryChangesW(
                h,
                buf.as_mut_ptr() as *mut c_void,
                (buf.len() * 4) as u32,
                true,
                FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME | FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_SIZE,
                Some(&mut got),
                None,
                None,
            )
        };
        if ok.is_err() {
            log("watch: ReadDirectoryChangesW failed");
            return;
        }
        if got == 0 {
            continue; // overflow: changes were dropped; they'll be picked up on their next write
        }
        let base = buf.as_ptr() as *const u8;
        let mut off = 0usize;
        loop {
            let fi = unsafe { &*(base.add(off) as *const FILE_NOTIFY_INFORMATION) };
            let name = unsafe { std::slice::from_raw_parts(fi.FileName.as_ptr(), fi.FileNameLength as usize / 2) };
            if matches!(fi.Action, FILE_ACTION_ADDED | FILE_ACTION_MODIFIED | FILE_ACTION_RENAMED_NEW_NAME) {
                let _ = tx.send(root.join(String::from_utf16_lossy(name)));
            }
            if fi.NextEntryOffset == 0 {
                break;
            }
            off += fi.NextEntryOffset as usize;
        }
    }
}

/// Debounces watcher events and uploads each path once its writer has gone quiet.
fn uploader(rx: mpsc::Receiver<PathBuf>) {
    let mut due: HashMap<PathBuf, Instant> = HashMap::new();
    loop {
        match rx.recv_timeout(Duration::from_millis(500)) {
            Ok(p) => {
                due.insert(p, Instant::now() + SETTLE);
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => return,
        }
        let now = Instant::now();
        // Parents first, so a new folder exists on the server before its files.
        let mut ready: Vec<PathBuf> = due.iter().filter(|(_, t)| **t <= now).map(|(p, _)| p.clone()).collect();
        ready.sort_by_key(|p| p.components().count());
        for p in ready {
            due.remove(&p);
            if !eng().push(&p) {
                due.insert(p, now + RETRY);
            }
        }
    }
}

// ---- entry point ----

/// Runs until the user signs out of Neko Cloud.
pub fn run() {
    let _single = match unsafe { CreateMutexW(None, false, &HSTRING::from("Local\\NekoDrive")) } {
        Ok(h) if unsafe { GetLastError() } != ERROR_ALREADY_EXISTS => h,
        _ => return, // already running
    };
    let Some(s) = api::load_settings().session else {
        unregister_all();
        set_autostart(false);
        return;
    };
    if let Err(e) = register(&s) {
        log(format!("register: {e}"));
        return;
    }
    set_autostart(true);
    let root = root_dir();
    let _ = ENGINE.set(Engine { s: s.clone(), root: root.clone(), libs: Mutex::new(Vec::new()), opened: Mutex::new(HashSet::new()), blocked: Mutex::new(HashSet::new()) });
    let key = match unsafe {
        CfConnectSyncRoot(&HSTRING::from(root.as_os_str()), CALLBACKS.0.as_ptr(), None, CF_CONNECT_FLAG_REQUIRE_FULL_FILE_PATH)
    } {
        Ok(k) => k,
        Err(e) => {
            log(format!("connect: {e}"));
            return;
        }
    };
    log(format!("connected {} as {}", root.display(), s.username));
    seed_opened(&root, &mut eng().opened.lock().unwrap());
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || watch(root, tx));
    std::thread::spawn(move || uploader(rx));
    let mut tick = 0u32;
    while api::load_settings().session.as_ref() == Some(&s) {
        std::thread::sleep(Duration::from_secs(5));
        tick += 1;
        if tick % 6 == 0 {
            refresh(); // every 30 s
        }
    }
    let _ = unsafe { CfDisconnectSyncRoot(key) };
    unregister_all();
    if api::load_settings().session.is_none() {
        set_autostart(false);
    }
    log("signed out; disconnected");
}

// ---- time ----

fn filetime_now() -> i64 {
    let unix = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
    (unix + 11_644_473_600) * 10_000_000
}

/// RFC 3339 ("2026-11-25T14:02:11.123+08:00") -> Windows FILETIME ticks.
fn filetime(s: &str) -> Option<i64> {
    let n = |a: usize, b: usize| s.get(a..b)?.parse::<i64>().ok();
    let (y, mo, d, h, mi, se) = (n(0, 4)?, n(5, 7)?, n(8, 10)?, n(11, 13)?, n(14, 16)?, n(17, 19)?);
    let tz = &s[19..];
    let tz = tz.trim_start_matches(|c: char| c == '.' || c.is_ascii_digit());
    let offset = match tz.as_bytes().first()? {
        b'Z' | b'z' => 0,
        c @ (b'+' | b'-') => {
            let v = tz.get(1..3)?.parse::<i64>().ok()? * 3600 + tz.get(4..6)?.parse::<i64>().ok()? * 60;
            if *c == b'-' { -v } else { v }
        }
        _ => return None,
    };
    // days_from_civil (Howard Hinnant)
    let yy = if mo <= 2 { y - 1 } else { y };
    let era = yy.div_euclid(400);
    let yoe = yy - era * 400;
    let doy = (153 * (if mo > 2 { mo - 3 } else { mo + 9 }) + 2) / 5 + d - 1;
    let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468;
    let unix = days * 86_400 + h * 3600 + mi * 60 + se - offset;
    Some((unix + 11_644_473_600) * 10_000_000)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn filetimes() {
        let epoch = 116_444_736_000_000_000;
        assert_eq!(filetime("1970-01-01T00:00:00Z"), Some(epoch));
        assert_eq!(filetime("1970-01-01T08:00:00+08:00"), Some(epoch));
        assert_eq!(filetime("1970-01-01T00:00:01.5-00:00"), Some(epoch + 10_000_000));
        // 2026-11-25T06:02:11Z = 1795586531 unix
        assert_eq!(filetime("2026-11-25T14:02:11.1234567+08:00"), Some((1_795_586_531 + 11_644_473_600) * 10_000_000));
        assert_eq!(filetime(""), None);
    }

    #[test]
    fn maps_paths() {
        let e = Engine {
            s: Session::default(),
            root: PathBuf::from(r"C:\Users\a\Neko Cloud"),
            libs: Mutex::new(vec![Library { id: "L1".into(), name: "家庭相片".into(), photos: true, ..Default::default() }]),
            opened: Mutex::new(HashSet::new()),
            blocked: Mutex::new(HashSet::new()),
        };
        assert_eq!(e.parts(Path::new(r"c:\users\A\neko cloud")), Some(vec![]));
        assert_eq!(e.parts(Path::new(r"C:\Users\a\Neko Cloud\家庭相片\2026\a.jpg")).unwrap().len(), 3);
        assert_eq!(e.parts(Path::new(r"C:\Users\a\Neko Cloud2\x")), None);
        assert_eq!(e.parts(Path::new(r"C:\$Recycle.Bin\x")), None);
        let (l, rel) = e.remote(Path::new(r"C:\Users\a\Neko Cloud\家庭相片\2026\a.jpg")).unwrap();
        assert_eq!((l.id.as_str(), rel.as_str()), ("L1", "2026/a.jpg"));
        assert_eq!(e.remote(Path::new(r"C:\Users\a\Neko Cloud\家庭相片")).unwrap().1, ".");
    }

    #[test]
    fn view_only_refuses_writes() {
        let e = Engine {
            s: Session::default(),
            root: PathBuf::from(r"C:\N"),
            libs: Mutex::new(vec![Library { id: "L1".into(), name: "v".into(), role: "view".into(), ..Default::default() }]),
            opened: Mutex::new(HashSet::new()),
            blocked: Mutex::new(HashSet::new()),
        };
        assert_eq!(e.delete(Path::new(r"C:\N\v\a.jpg")), Err(VIEW_ONLY.into()));
        assert_eq!(e.rename(Path::new(r"C:\N\v\a.jpg"), Path::new(r"C:\N\v\b.jpg")), Err(VIEW_ONLY.into()));
    }
}
