//! Backup: copy a local folder to the NAS. Files already there with the same size are skipped;
//! a same-named file of a different size is never overwritten.

use crate::api::{self, Library, R, Session};
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use windows_reactor::*;

const CHUNK: usize = 4;

pub struct BackupPage {
    s: Session,
    folder: String,
    libs: Vec<Library>,
    lib_idx: Option<usize>,
    target: String,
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
    Target(String),
    Start,
    Scanned(R<Vec<PathBuf>>),
    Step(Vec<Outcome>),
    Stop,
}

#[derive(Clone)]
pub enum Outcome {
    Uploaded,
    Skipped,
    Failed(String),
}

impl Component for BackupPage {
    type Input = Session;
    type Message = Msg;

    fn create(s: &Session, cx: &ComponentContext<Self>) -> Self {
        let st = api::load_settings();
        let s2 = s.clone();
        cx.spawn_background(move |_| Msg::Libs(s2.get("/libraries", &[])));
        let host = std::env::var("COMPUTERNAME").unwrap_or_else(|_| "PC".into());
        BackupPage {
            s: s.clone(),
            folder: st.backup_folder,
            libs: vec![],
            lib_idx: None,
            target: if st.backup_target.is_empty() { format!("Backup/{host}") } else { st.backup_target },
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
            Msg::Target(v) => self.target = v,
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
                let target = self.target.trim().trim_matches('/').replace('\\', "/");
                api::update_settings(|st| {
                    st.backup_folder = self.folder.trim().to_string();
                    st.backup_library = lib.id.clone();
                    st.backup_target = target.clone();
                });
                self.target = target;
                self.root = root.clone();
                self.error = None;
                self.running = true;
                self.status = Some("正在列出要備份的檔案…".into());
                (self.total, self.uploaded, self.skipped) = (0, 0, 0);
                self.failed.clear();
                cx.spawn_background(move |_| Msg::Scanned(list_files(&root)));
            }
            Msg::Scanned(r) => match r {
                Ok(files) => {
                    if !self.running {
                        return;
                    }
                    self.total = files.len();
                    self.queue = files.into();
                    self.next_chunk(cx);
                }
                Err(e) => {
                    self.running = false;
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
            format!("{done} / {} 個檔案 · 新上傳 {} · 已存在 {} · 失敗 {}", self.total, self.uploaded, self.skipped, self.failed.len())
        } else {
            String::new()
        };
        let form = StackPanel::new().spacing(16.0).max_width(640.0).horizontal_alignment(HorizontalAlignment::Left).children((
            crate::login::labeled(
                "要備份的資料夾（也可以把資料夾拖進這個視窗）",
                TextBox::new().text(self.folder.clone()).placeholder_text(r"C:\Users\你\Pictures").is_enabled(!self.running).on_text_changed(cx.callback(Msg::Folder)),
            ),
            crate::login::labeled(
                "備份到儲存空間",
                ComboBox::new()
                    .width(320.0)
                    .placeholder_text(if self.libs.is_empty() { "沒有可用的儲存空間" } else { "選擇儲存空間" })
                    .items_source(self.libs.iter().map(|l| l.name.clone()))
                    .selected_index(self.lib_idx)
                    .is_enabled(!self.running)
                    .on_selection_changed(cx.callback(Msg::PickLib)),
            ),
            crate::login::labeled("儲存空間裡的資料夾", TextBox::new().text(self.target.clone()).is_enabled(!self.running).on_text_changed(cx.callback(Msg::Target))),
            StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((
                if self.running {
                    Button::new().on_click(cx.message(Msg::Stop)).content("停止")
                } else {
                    Button::new().style(ButtonStyle::Accent).is_enabled(!self.folder.trim().is_empty() && self.lib_idx.is_some()).on_click(cx.message(Msg::Start)).content("開始備份")
                },
            )),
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
        let page = StackPanel::new().spacing(crate::ui::GAP).margin(crate::ui::band(crate::ui::TOP, crate::ui::BOTTOM)).children((
            TextBlock::new().text("備份").font_size(28.0).font_weight(FontWeight::SEMI_BOLD),
            TextBlock::new()
                .text("把這台電腦的資料夾複製到 NAS。已經在 NAS 上、大小相同的檔案會略過；同名但不同的檔案不會被覆寫。")
                .text_wrapping(TextWrapping::Wrap)
                .margin(Thickness::new(0.0, 0.0, 0.0, crate::ui::GAP)),
            form,
        ));
        Border::new()
            .background(Color::transparent())
            .drop_policy(DragDropPolicy::new().storage_items(DragDropAction::new(DragDropOperation::Link).caption("備份這個資料夾")))
            .on_drop(cx.callback(Msg::Drop))
            .content(ScrollViewer::new().content(page))
    }
}

impl BackupPage {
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
        let (s, root, target) = (self.s.clone(), self.root.clone(), self.target.clone());
        let lib = self.lib_idx.and_then(|i| self.libs.get(i)).map(|l| l.id.clone()).unwrap_or_default();
        cx.spawn_background(move |_| Msg::Step(chunk.iter().map(|p| backup_one(&s, &lib, &root, &target, p)).collect()));
    }
}

fn remote_path(root: &Path, target: &str, file: &Path) -> String {
    let rel = file.strip_prefix(root).unwrap_or(file).to_string_lossy().replace('\\', "/");
    if target.is_empty() { rel } else { format!("{target}/{rel}") }
}

fn backup_one(s: &Session, lib: &str, root: &Path, target: &str, file: &Path) -> Outcome {
    let remote = remote_path(root, target, file);
    let local_size = match std::fs::metadata(file) {
        Ok(m) => m.len(),
        Err(e) => return Outcome::Failed(format!("{}：{e}", file.display())),
    };
    match s.remote_size(lib, &remote) {
        Ok(Some(n)) if n == local_size => return Outcome::Skipped,
        Ok(Some(_)) => return Outcome::Failed(format!("{remote}：NAS 上已有同名但不同的檔案，未覆寫")),
        Ok(None) => {}
        Err(e) => return Outcome::Failed(format!("{remote}：{e}")),
    }
    match s.upload(lib, &remote, file) {
        Ok(true) => Outcome::Uploaded,
        Ok(false) => Outcome::Skipped,
        Err(e) => Outcome::Failed(format!("{remote}：{e}")),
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
    fn remote_paths_use_forward_slashes() {
        let root = Path::new(r"C:\Pics");
        assert_eq!(remote_path(root, "Backup/PC", Path::new(r"C:\Pics\2026\a.jpg")), "Backup/PC/2026/a.jpg");
        assert_eq!(remote_path(root, "", Path::new(r"C:\Pics\a.jpg")), "a.jpg");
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
        let got: Vec<String> = list_files(&d).unwrap().iter().map(|p| remote_path(&d, "", p)).collect();
        assert_eq!(got, vec!["a.jpg", "sub/b.mp4"]);
        std::fs::remove_dir_all(d).unwrap();
    }
}
