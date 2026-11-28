//! Backup: copy a local folder to the NAS. nekod places each file by this PC's device settings
//! (the same rule as the Android app) and remembers what was sent, so files already backed up are
//! skipped without uploading, and nothing on the NAS is ever overwritten.

use crate::api::{self, BackupCheckItem, BackupDevice, Entry, Library, Listing, R, Session};
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use windows_reactor::*;

const CHUNK: usize = 4;
const CHECK_BATCH: usize = 1000;

pub struct BackupPage {
    s: Session,
    folder: String,
    libs: Vec<Library>,
    lib_idx: Option<usize>,
    device: BackupDevice,
    custom: bool, // custom folder chosen (its text may still be empty while typing)
    picking_dir: bool,
    pick_dir: String,
    pick_dirs: Vec<Entry>,
    pick_new: String,
    pick_err: Option<String>,
    running: bool,
    root: PathBuf,
    queue: VecDeque<PathBuf>,
    total: usize,
    uploaded: usize,
    skipped: usize,
    failed: Vec<String>,
    status: Option<String>,
    error: Option<String>,
}

#[derive(Clone)]
pub enum Msg {
    Folder(String),
    Drop(DroppedData),
    Libs(R<Vec<Library>>),
    PickLib(Option<usize>),
    Name(String),
    FolderMode(Option<usize>),
    CustomFolder(String),
    OpenDirPicker,
    PickListed(String, R<Listing>),
    PickEnter(Option<usize>),
    PickUp,
    PickNewChanged(String),
    PickMkdir,
    PickMkdirDone(String, R<()>),
    PickClosed(ContentDialogResult),
    ByMonth(bool),
    Rename(bool),
    Start,
    Scanned(R<(Vec<PathBuf>, usize)>),
    Step(Vec<Outcome>),
    Stop,
}

#[derive(Clone)]
pub enum Outcome {
    Uploaded,
    Skipped,
    Failed(String),
}

/// This PC's saved device, or a new one. Setups from before devices keep their folder.
fn load_device(st: &api::Settings) -> BackupDevice {
    st.backup_device.clone().unwrap_or_else(|| BackupDevice {
        id: api::new_uuid(),
        name: std::env::var("COMPUTERNAME").unwrap_or_else(|_| "PC".into()),
        folder: st.backup_target.clone(),
        by_month: false, // a PC backs up folder trees; keep them as they are unless asked
        rename: false,
    })
}

/// Same check as nekod's validDeviceName (via shared neko_core), so the user hears about it before starting.
fn name_problem(n: &str) -> Option<&'static str> {
    api::validate_device_name(n)
}

impl Component for BackupPage {
    type Input = Session;
    type Message = Msg;

    fn create(s: &Session, cx: &ComponentContext<Self>) -> Self {
        let st = api::load_settings();
        let s2 = s.clone();
        cx.spawn_background(move |_| Msg::Libs(s2.get("/libraries", &[])));
        let device = load_device(&st);
        BackupPage {
            s: s.clone(),
            folder: st.backup_folder,
            libs: vec![],
            lib_idx: None,
            custom: !device.folder.is_empty(),
            picking_dir: false,
            pick_dir: String::new(),
            pick_dirs: vec![],
            pick_new: String::new(),
            pick_err: None,
            device,
            running: false,
            root: PathBuf::new(),
            queue: VecDeque::new(),
            total: 0,
            uploaded: 0,
            skipped: 0,
            failed: vec![],
            status: None,
            error: None,
        }
    }

    fn input_changed(&mut self, s: &Session, _: &ComponentContext<Self>) {
        self.s = s.clone();
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        match msg {
            Msg::Folder(v) => self.folder = v,
            Msg::Drop(DroppedData::StorageItems(items)) => {
                if let Some(d) = items.into_iter().map(|i| i.path).find(|p| Path::new(p).is_dir()) {
                    self.folder = d;
                }
            }
            Msg::Drop(_) => {}
            Msg::Libs(r) => match r {
                Ok(l) => {
                    let saved = api::load_settings().backup_library;
                    self.lib_idx = l.iter().position(|x| x.id == saved).or(if l.is_empty() { None } else { Some(0) });
                    self.libs = l;
                }
                Err(e) => self.error = Some(e),
            },
            Msg::PickLib(i) => self.lib_idx = i,
            Msg::Name(v) => self.device.name = v,
            Msg::FolderMode(_) if self.running => {} // RadioButtons can't be disabled; ignore changes mid-backup
            Msg::FolderMode(i) => {
                self.custom = i == Some(1);
                if !self.custom {
                    self.device.folder.clear();
                } else if self.device.folder.is_empty() {
                    self.device.folder = self.device.default_folder();
                }
            }
            Msg::CustomFolder(v) => self.device.folder = v,
            Msg::OpenDirPicker => {
                if self.lib_idx.is_none() {
                    return;
                }
                self.picking_dir = true;
                self.pick_err = None;
                self.pick_new.clear();
                let start = self.device.folder.trim().trim_matches(['/', '\\']).replace('\\', "/");
                self.load_pick_dir(start, cx);
            }
            Msg::PickListed(path, r) => {
                if !self.picking_dir || path != self.pick_dir {
                    return;
                }
                match r {
                    Ok(l) => {
                        self.pick_err = None;
                        self.pick_dirs = l.entries.into_iter().filter(|e| e.dir && !e.name.starts_with(".neko")).collect();
                    }
                    Err(e) => {
                        if !path.is_empty() {
                            let parent = path.rsplit_once('/').map(|(p, _)| p.to_string()).unwrap_or_default();
                            self.load_pick_dir(parent, cx);
                        } else {
                            self.pick_dirs.clear();
                            self.pick_err = Some(e);
                        }
                    }
                }
            }
            Msg::PickEnter(Some(i)) => {
                if let Some(d) = self.pick_dirs.get(i).cloned() {
                    self.load_pick_dir(d.path, cx);
                }
            }
            Msg::PickEnter(None) => {}
            Msg::PickUp => {
                let parent = self.pick_dir.rsplit_once('/').map(|(p, _)| p.to_string()).unwrap_or_default();
                self.load_pick_dir(parent, cx);
            }
            Msg::PickNewChanged(v) => self.pick_new = v,
            Msg::PickMkdir => {
                let raw = self.pick_new.trim().trim_matches(['/', '\\']).replace('\\', "/");
                let invalid = raw.is_empty()
                    || raw.split('/').any(|seg| seg.is_empty() || seg.starts_with('.') || seg.contains(['\\', ':', '*', '?', '"', '<', '>', '|']));
                if invalid {
                    self.pick_err = Some("資料夾名稱不能空白、不能包含 \\ : * ? \" < > |，也不能以 . 開頭。".into());
                    return;
                }
                let Some(lib) = self.lib_idx.and_then(|i| self.libs.get(i)).cloned() else { return };
                let target = if self.pick_dir.is_empty() { raw } else { format!("{}/{raw}", self.pick_dir) };
                self.pick_new.clear();
                self.pick_err = None;
                let s = self.s.clone();
                let t2 = target.clone();
                cx.spawn_background(move |_| {
                    Msg::PickMkdirDone(t2, s.send("POST", "/files/mkdir", &[], Some(serde_json::json!({ "lib": lib.id, "path": target }))).map(|_| ()))
                });
            }
            Msg::PickMkdirDone(target, r) => match r {
                Ok(()) => self.load_pick_dir(target, cx),
                Err(e) => self.pick_err = Some(e),
            },
            Msg::PickClosed(res) => {
                self.picking_dir = false;
                if res == ContentDialogResult::Primary && !self.pick_dir.is_empty() {
                    self.device.folder = self.pick_dir.clone();
                }
            }
            Msg::ByMonth(v) => self.device.by_month = v,
            Msg::Rename(v) => self.device.rename = v,
            Msg::Start => {
                let root = PathBuf::from(self.folder.trim());
                if !root.is_dir() {
                    self.error = Some("找不到這個資料夾，請確認路徑。".into());
                    return;
                }
                let Some(lib) = self.lib_idx.and_then(|i| self.libs.get(i)).cloned() else {
                    self.error = Some("請選擇要備份到哪個儲存空間。".into());
                    return;
                };
                if let Some(p) = name_problem(&self.device.name) {
                    self.error = Some(p.into());
                    return;
                }
                self.device.name = self.device.name.trim().to_string();
                self.device.folder = if self.custom { self.device.folder.trim().trim_matches(['/', '\\']).replace('\\', "/") } else { String::new() };
                self.custom = !self.device.folder.is_empty();
                let device = self.device.clone();
                api::update_settings(|st| {
                    st.backup_folder = self.folder.trim().to_string();
                    st.backup_library = lib.id.clone();
                    st.backup_device = Some(device.clone());
                });
                self.root = root.clone();
                self.error = None;
                self.running = true;
                self.status = Some("正在列出要備份的檔案…".into());
                (self.total, self.uploaded, self.skipped) = (0, 0, 0);
                self.failed.clear();
                let s = self.s.clone();
                cx.spawn_background(move |_| Msg::Scanned(prepare(&s, &device, &lib.id, &root)));
            }
            Msg::Scanned(r) => match r {
                Ok((files, already)) => {
                    if !self.running {
                        return;
                    }
                    self.total = files.len() + already;
                    self.skipped = already;
                    self.queue = files.into();
                    self.next_chunk(cx);
                }
                Err(e) => {
                    self.running = false;
                    self.status = None;
                    self.error = Some(e);
                }
            },
            Msg::Step(outcomes) => {
                for o in outcomes {
                    match o {
                        Outcome::Uploaded => self.uploaded += 1,
                        Outcome::Skipped => self.skipped += 1,
                        Outcome::Failed(e) => self.failed.push(e),
                    }
                }
                self.next_chunk(cx);
            }
            Msg::Stop => {
                self.running = false;
                self.queue.clear();
                self.status = Some("已停止。下次會從還沒上傳的檔案繼續。".into());
            }
        }
    }

    fn view(&self, _: &Session, cx: &mut ViewContext<Self>) -> View {
        let done = self.uploaded + self.skipped + self.failed.len();
        let summary = if self.total > 0 {
            format!("{done} / {} 個檔案 · 新上傳 {} · 已在 NAS 上 {} · 失敗 {}", self.total, self.uploaded, self.skipped, self.failed.len())
        } else {
            String::new()
        };
        let idle = !self.running;
        let lib_name = self.lib_idx.and_then(|i| self.libs.get(i)).map(|l| l.name.clone()).unwrap_or_else(|| "（未選擇）".into());
        let form = StackPanel::new().spacing(16.0).max_width(640.0).horizontal_alignment(HorizontalAlignment::Left).children((
            crate::login::labeled(
                "要備份的資料夾（也可以把資料夾拖進這個視窗）",
                TextBox::new().text(self.folder.clone()).placeholder_text(r"C:\Users\你\Pictures").is_enabled(idle).on_text_changed(cx.callback(Msg::Folder)),
            ),
            crate::login::labeled(
                "這台電腦的名稱（用在預設資料夾，方便在 NAS 上分辨是哪台裝置）",
                TextBox::new().text(self.device.name.clone()).width(320.0).horizontal_alignment(HorizontalAlignment::Left).is_enabled(idle).on_text_changed(cx.callback(Msg::Name)),
            ),
            crate::login::labeled(
                "備份到儲存空間",
                ComboBox::new()
                    .width(320.0)
                    .placeholder_text(if self.libs.is_empty() { "沒有可用的儲存空間" } else { "選擇儲存空間" })
                    .items_source(self.libs.iter().map(|l| l.name.clone()))
                    .selected_index(self.lib_idx)
                    .is_enabled(idle)
                    .on_selection_changed(cx.callback(Msg::PickLib)),
            ),
            crate::login::labeled(
                "儲存空間裡的資料夾",
                StackPanel::new().spacing(8.0).children((
                    RadioButtons::new()
                        .items_source([format!("預設：{}", self.device.default_folder()), "自訂".to_string()])
                        .selected_index(Some(if self.custom { 1 } else { 0 }))
                        .on_selection_changed(cx.callback(Msg::FolderMode)),
                    if self.custom {
                        StackPanel::new()
                            .orientation(Orientation::Horizontal)
                            .spacing(8.0)
                            .children((
                                TextBox::new()
                                    .width(260.0)
                                    .text(self.device.folder.clone())
                                    .placeholder_text("例如 相片/工作室電腦")
                                    .is_enabled(idle)
                                    .on_text_changed(cx.callback(Msg::CustomFolder)),
                                Button::new()
                                    .is_enabled(idle && self.lib_idx.is_some())
                                    .on_click(cx.message(Msg::OpenDirPicker))
                                    .content("瀏覽資料夾…"),
                            ))
                            .into()
                    } else {
                        View::from(StackPanel::new())
                    },
                )),
            ),
            // The header slot (not a TextBlock above) is what gives the switch its accessible name.
            ToggleSwitch::new()
                .is_on(self.device.by_month)
                .is_enabled(idle)
                .on_toggled(cx.callback(Msg::ByMonth))
                .slots([SlotView::new(ToggleSwitchSlot::Header, TextBlock::new().text("自動建立年／月資料夾（依拍攝日期，取代原本的子資料夾）"))]),
            ToggleSwitch::new()
                .is_on(self.device.rename)
                .is_enabled(idle)
                .on_toggled(cx.callback(Msg::Rename))
                .slots([SlotView::new(ToggleSwitchSlot::Header, TextBlock::new().text("相片和影片依拍攝日期改名，例如 IMG_20261126_095412.jpg"))]),
            InfoBar::new()
                .is_open(true)
                .severity(InfoBarSeverity::Informational)
                .title("新檔案會存到")
                .message(format!("{lib_name} › {}。更改只影響之後備份的檔案；Android 版也用相同的規則。", preview(&self.device)))
                .is_closable(false),
            StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((if self.running {
                Button::new().on_click(cx.message(Msg::Stop)).content("停止")
            } else {
                Button::new().style(ButtonStyle::Accent).is_enabled(!self.folder.trim().is_empty() && self.lib_idx.is_some()).on_click(cx.message(Msg::Start)).content("開始備份")
            },)),
            InfoBar::new().is_open(self.error.is_some()).severity(InfoBarSeverity::Error).title("無法備份").message(self.error.clone().unwrap_or_default()).is_closable(false),
            ProgressBar::new()
                .minimum(0.0)
                .maximum(self.total.max(1) as f64)
                .value(done as f64)
                .is_indeterminate(self.running && self.total == 0)
                .show_error(!self.failed.is_empty()),
            TextBlock::new().text(summary),
            TextBlock::new().text(self.status.clone().unwrap_or_default()).text_wrapping(TextWrapping::Wrap),
            TextBlock::new()
                .text(self.failed.iter().take(5).cloned().collect::<Vec<_>>().join("\n"))
                .text_wrapping(TextWrapping::Wrap)
                .foreground(ThemeBrush::SystemCritical),
        ));
        let crumb = if self.pick_dir.is_empty() {
            lib_name.clone()
        } else {
            format!("{lib_name} › {}", self.pick_dir.replace('/', " › "))
        };
        let pick_rows: Vec<KeyedView> = self
            .pick_dirs
            .iter()
            .map(|d| {
                KeyedView::new(
                    d.path.clone(),
                    StackPanel::new()
                        .orientation(Orientation::Horizontal)
                        .spacing(8.0)
                        .margin(Thickness::xy(0.0, 4.0))
                        .children((SymbolIcon::new().symbol(Symbol::Folder), TextBlock::new().text(d.name.clone()).vertical_alignment(VerticalAlignment::Center))),
                )
            })
            .collect();
        let picker_content = StackPanel::new().spacing(10.0).min_width(420.0).children((
            StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((
                Button::new().is_enabled(!self.pick_dir.is_empty()).on_click(cx.message(Msg::PickUp)).content("上一層"),
                TextBlock::new().text(crumb).vertical_alignment(VerticalAlignment::Center).text_trimming(TextTrimming::CharacterEllipsis),
            )),
            if pick_rows.is_empty() {
                View::from(TextBlock::new().text("沒有子資料夾").opacity(0.68).margin(Thickness::xy(0.0, 8.0)))
            } else {
                ListView::new()
                    .height(220.0)
                    .selection_mode(ListViewSelectionMode::Single)
                    .selected_index(None)
                    .on_selection_changed(cx.callback(Msg::PickEnter))
                    .collection_slot(ListViewSlot::Items, pick_rows)
            },
            StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((
                TextBox::new().width(280.0).text(self.pick_new.clone()).placeholder_text("新資料夾名稱（可用 / 建多層）").on_text_changed(cx.callback(Msg::PickNewChanged)),
                Button::new().is_enabled(!self.pick_new.trim().is_empty()).on_click(cx.message(Msg::PickMkdir)).content("建立"),
            )),
            if self.pick_dir.is_empty() {
                View::from(TextBlock::new().text("請點進一個資料夾或先建立新資料夾作為備份位置。").opacity(0.72).text_wrapping(TextWrapping::Wrap))
            } else {
                View::from(StackPanel::new())
            },
            InfoBar::new().is_open(self.pick_err.is_some()).severity(InfoBarSeverity::Error).message(self.pick_err.clone().unwrap_or_default()).is_closable(false),
        ));
        let page = StackPanel::new().spacing(crate::ui::GAP).margin(crate::ui::band(crate::ui::TOP, crate::ui::BOTTOM)).children((
            TextBlock::new().text("備份").font_size(28.0).font_weight(FontWeight::SEMI_BOLD),
            TextBlock::new()
                .text("把這台電腦的資料夾複製到 NAS。已經備份過的檔案會略過；NAS 上的檔案不會被覆寫，同名的新檔案會加上 _1、_2。")
                .text_wrapping(TextWrapping::Wrap)
                .margin(Thickness::new(0.0, 0.0, 0.0, crate::ui::GAP)),
            form,
            ContentDialog::new()
                .is_open(self.picking_dir)
                .title("選擇備份資料夾")
                .primary_button_text("選擇")
                .is_primary_button_enabled(!self.pick_dir.is_empty())
                .close_button_text("取消")
                .on_closed(cx.callback(Msg::PickClosed))
                .content(picker_content),
        ));
        Border::new()
            .background(Color::transparent())
            .drop_policy(DragDropPolicy::new().storage_items(DragDropAction::new(DragDropOperation::Link).caption("備份這個資料夾")))
            .on_drop(cx.callback(Msg::Drop))
            .content(ScrollViewer::new().content(page))
    }
}

impl BackupPage {
    fn load_pick_dir(&mut self, path: String, cx: &ComponentContext<Self>) {
        let Some(lib) = self.lib_idx.and_then(|i| self.libs.get(i)).cloned() else { return };
        self.pick_dir = path.clone();
        self.pick_err = None;
        let s = self.s.clone();
        cx.spawn_background(move |_| Msg::PickListed(path.clone(), s.get("/files", &[("lib", &lib.id), ("path", &path)])));
    }

    fn next_chunk(&mut self, cx: &ComponentContext<Self>) {
        if !self.running {
            return;
        }
        if self.queue.is_empty() {
            self.running = false;
            self.status = Some(if self.failed.is_empty() { "備份完成。".into() } else { format!("備份完成，有 {} 個檔案失敗，再按一次「開始備份」會重試。", self.failed.len()) });
            return;
        }
        let chunk: Vec<PathBuf> = self.queue.drain(..self.queue.len().min(CHUNK)).collect();
        self.status = chunk.first().map(|p| format!("正在處理 {}", p.display()));
        let (s, root, id) = (self.s.clone(), self.root.clone(), self.device.id.clone());
        cx.spawn_background(move |_| Msg::Step(chunk.iter().map(|p| backup_one(&s, &id, &root, p)).collect()));
    }
}

/// Registers the device, lists the folder and drops files the NAS already has from this PC.
fn prepare(s: &Session, d: &BackupDevice, lib: &str, root: &Path) -> R<(Vec<PathBuf>, usize)> {
    s.put_device(d, lib)?;
    let files = list_files(root)?;
    let mut todo = Vec::with_capacity(files.len());
    for batch in files.chunks(CHECK_BATCH) {
        let keys: Vec<_> = batch.iter().map(|p| {
            let (size, sha256) = api::backup_fingerprint(p).unwrap_or_default();
            BackupCheckItem { source: source_key(p), size, sha256 }
        }).collect();
        let done = s.backup_check(&d.id, &keys)?;
        for ((file, key), backed_up) in batch.iter().zip(keys).zip(done) {
            if !backed_up || key.sha256.is_empty() {
                todo.push(file.clone());
            }
        }
    }
    let already = files.len() - todo.len();
    Ok((todo, already))
}

/// Identifies a local file to the NAS's backup history: its full path, so the same relative
/// path under two different backed-up folders isn't mistaken for one file.
fn source_key(file: &Path) -> String {
    file.to_string_lossy().replace('\\', "/")
}

/// The path inside the backed-up folder, which the NAS keeps unless year/month folders replace it.
fn relative_name(root: &Path, file: &Path) -> String {
    file.strip_prefix(root).unwrap_or(file).to_string_lossy().replace('\\', "/")
}

/// Where a file taken now would go (display only; nekod decides the real path).
fn preview(d: &BackupDevice) -> String {
    let t = unsafe { windows::Win32::System::SystemInformation::GetLocalTime() };
    let mut parts: Vec<String> = d.target().split('/').filter(|x| !x.is_empty()).map(String::from).collect();
    if d.by_month {
        parts.extend([format!("{:04}", t.wYear), format!("{:02}", t.wMonth)]);
    } else {
        parts.push("子資料夾".into());
    }
    parts.push(if d.rename {
        format!("IMG_{:04}{:02}{:02}_{:02}{:02}{:02}.jpg", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond)
    } else {
        "原檔名.jpg".into()
    });
    parts.join(" › ")
}

fn backup_one(s: &Session, device: &str, root: &Path, file: &Path) -> Outcome {
    let name = relative_name(root, file);
    match s.backup_upload(device, &source_key(file), &name, file) {
        Ok((_, false)) => Outcome::Uploaded,
        Ok((_, true)) => Outcome::Skipped,
        Err(e) => Outcome::Failed(format!("{name}：{e}")),
    }
}

/// All regular files under `root`, skipping hidden names and Windows thumbnail caches.
fn list_files(root: &Path) -> R<Vec<PathBuf>> {
    let mut out = vec![];
    let mut dirs = vec![root.to_path_buf()];
    while let Some(d) = dirs.pop() {
        let rd = match std::fs::read_dir(&d) {
            Ok(rd) => rd,
            Err(e) if d == root => return Err(e.to_string()),
            Err(_) => continue, // unreadable subfolder: skip it, back up the rest
        };
        for ent in rd.flatten() {
            let name = ent.file_name().to_string_lossy().to_lowercase();
            if name.starts_with('.') || name == "thumbs.db" || name == "desktop.ini" || name.starts_with('$') {
                continue;
            }
            match ent.file_type() {
                Ok(t) if t.is_dir() => dirs.push(ent.path()),
                Ok(t) if t.is_file() => out.push(ent.path()),
                _ => {} // symlinks and junctions are not followed
            }
        }
    }
    out.sort();
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn relative_names_use_forward_slashes() {
        let root = Path::new(r"C:\Pics");
        assert_eq!(relative_name(root, Path::new(r"C:\Pics\2026\a.jpg")), "2026/a.jpg");
        assert_eq!(source_key(Path::new(r"C:\Pics\2026\a.jpg")), "C:/Pics/2026/a.jpg");
    }
    #[test]
    fn old_setups_keep_their_folder() {
        let st = api::Settings { backup_target: "Backup/DESK".into(), ..Default::default() };
        let d = load_device(&st);
        assert_eq!(d.target(), "Backup/DESK");
        assert!(!d.by_month && !d.rename && d.id.len() == 36);
        let fresh = load_device(&api::Settings::default());
        assert!(fresh.target().starts_with("電腦備份/"));
    }
    #[test]
    fn device_names_match_the_server_rule() {
        assert!(name_problem("DESK-01").is_none());
        assert!(name_problem("a/b").is_some());
        assert!(name_problem(".hidden").is_some());
        assert!(name_problem(" ").is_some());
    }
    #[test]
    fn lists_files_skipping_hidden() {
        let d = std::env::temp_dir().join(format!("neko-list-{}", std::process::id()));
        std::fs::create_dir_all(d.join("sub")).unwrap();
        std::fs::write(d.join("a.jpg"), b"1").unwrap();
        std::fs::write(d.join("sub").join("b.mp4"), b"2").unwrap();
        std::fs::write(d.join("Thumbs.db"), b"x").unwrap();
        std::fs::create_dir_all(d.join(".git")).unwrap();
        std::fs::write(d.join(".git").join("c"), b"3").unwrap();
        let got: Vec<String> = list_files(&d).unwrap().iter().map(|p| relative_name(&d, p)).collect();
        assert_eq!(got, vec!["a.jpg", "sub/b.mp4"]);
        std::fs::remove_dir_all(d).unwrap();
    }
}
