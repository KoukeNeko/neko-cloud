//! Files: browse libraries, download, upload by drag-and-drop, new folder, move to trash.

use crate::api::{self, Entry, Library, Listing, R, Session};
use std::path::PathBuf;
use windows_reactor::*;

pub struct FilesPage {
    s: Session,
    libs: Vec<Library>,
    lib: Option<Library>,
    path: String, // inside the library, "" = its root
    entries: Vec<Entry>,
    selected: Option<usize>,
    loading: bool,
    error: Option<String>,
    info: Option<String>,
    last_download: Option<String>,
    new_folder: String,
    confirm_delete: bool,
}

#[derive(Clone)]
pub enum Msg {
    Libs(R<Vec<Library>>),
    Listed(String, R<Listing>),
    Select(Option<usize>),
    Crumb(String),
    Up,
    Refresh,
    NewFolder(String),
    Mkdir,
    Done(R<String>),
    Download,
    Downloaded(R<String>),
    Reveal,
    OpenExplorer,
    AskDelete,
    DeleteClosed(ContentDialogResult),
    Drop(DroppedData),
    DismissInfo,
}

impl Component for FilesPage {
    type Input = Session;
    type Message = Msg;

    fn create(s: &Session, cx: &ComponentContext<Self>) -> Self {
        let s2 = s.clone();
        cx.spawn_background(move |_| Msg::Libs(s2.get("/libraries", &[])));
        FilesPage {
            s: s.clone(),
            libs: vec![],
            lib: None,
            path: String::new(),
            entries: vec![],
            selected: None,
            loading: true,
            error: None,
            info: None,
            last_download: None,
            new_folder: String::new(),
            confirm_delete: false,
        }
    }

    fn input_changed(&mut self, s: &Session, _: &ComponentContext<Self>) {
        self.s = s.clone();
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        match msg {
            Msg::Libs(r) => {
                self.loading = false;
                match r {
                    Ok(l) => self.libs = l,
                    Err(e) => self.error = Some(e),
                }
            }
            Msg::Listed(path, r) => {
                if path != self.path {
                    return; // an older listing arrived after we navigated away
                }
                self.loading = false;
                match r {
                    Ok(l) => self.entries = l.entries,
                    Err(e) => self.error = Some(e),
                }
            }
            Msg::Select(None) => self.selected = None,
            Msg::Select(Some(i)) => {
                if self.lib.is_none() {
                    if let Some(l) = self.libs.get(i).cloned() {
                        self.lib = Some(l);
                        self.go(String::new(), cx);
                    }
                } else if let Some(e) = self.entries.get(i).cloned() {
                    if e.dir {
                        self.go(e.path, cx);
                    } else {
                        self.selected = Some(i);
                    }
                }
            }
            Msg::Crumb(label) => {
                if label == t!("files.page.root") {
                    self.lib = None;
                    self.path.clear();
                    self.entries.clear();
                    self.selected = None;
                    return;
                }
                let parts: Vec<&str> = self.path.split('/').filter(|p| !p.is_empty()).collect();
                // shortcut: a folder named like one of its ancestors resolves to the first match; fine until the breadcrumb reports indices.
                let target = match parts.iter().position(|p| *p == label) {
                    Some(i) => parts[..=i].join("/"),
                    None => String::new(), // the library name itself
                };
                self.go(target, cx);
            }
            Msg::Up => {
                if self.lib.is_some() && self.path.is_empty() {
                    return self.update(Msg::Crumb(t!("files.page.root").into()), cx);
                }
                let parent = self.path.rsplit_once('/').map(|(p, _)| p.to_string()).unwrap_or_default();
                self.go(parent, cx);
            }
            Msg::Refresh => {
                let p = self.path.clone();
                if self.lib.is_some() {
                    self.go(p, cx);
                }
            }
            Msg::NewFolder(v) => self.new_folder = v,
            Msg::Mkdir => {
                let name = self.new_folder.trim().to_string();
                let Some(lib) = self.lib.clone() else { return };
                if name.is_empty() || name.contains(['/', '\\']) {
                    self.error = Some(t!("files.folder.invalid_name").into());
                    return;
                }
                self.new_folder.clear();
                let (s, path) = (self.s.clone(), join(&self.path, &name));
                cx.spawn_background(move |_| {
                    Msg::Done(s.send("POST", "/files/mkdir", &[], Some(serde_json::json!({ "lib": lib.id, "path": path }))).map(|_| t!("files.folder.created", name = name)))
                });
            }
            Msg::Done(r) => {
                match r {
                    Ok(t) => self.info = Some(t),
                    Err(e) => self.error = Some(e),
                }
                self.update(Msg::Refresh, cx);
            }
            Msg::Download => {
                let (Some(lib), Some(e)) = (self.lib.clone(), self.selected.and_then(|i| self.entries.get(i)).cloned()) else { return };
                self.info = Some(t!("files.download.started", name = e.name));
                let s = self.s.clone();
                cx.spawn_background(move |_| {
                    let dest = unique_download_path(&e.name);
                    Msg::Downloaded(s.download(&lib.id, &e.path, &dest).map(|_| dest.to_string_lossy().into_owned()))
                });
            }
            Msg::Downloaded(r) => match r {
                Ok(p) => {
                    self.info = Some(t!("files.download.done", path = p));
                    self.last_download = Some(p);
                }
                Err(e) => {
                    self.info = None;
                    self.error = Some(e);
                }
            },
            Msg::Reveal => {
                if let Some(p) = &self.last_download {
                    let _ = std::process::Command::new("explorer.exe").arg(format!("/select,{p}")).spawn();
                }
            }
            Msg::OpenExplorer => {
                let mut p = crate::api::drive_root();
                if let Some(l) = &self.lib {
                    p.push(&l.name);
                    p.extend(self.path.split('/').filter(|c| !c.is_empty() && *c != "."));
                }
                crate::api::start_drive(); // in case it was closed; folders list on demand once it's up
                let _ = std::process::Command::new("explorer.exe").arg(p).spawn();
            }
            Msg::AskDelete => self.confirm_delete = self.selected.is_some(),
            Msg::DeleteClosed(res) => {
                self.confirm_delete = false;
                if res != ContentDialogResult::Primary {
                    return;
                }
                let (Some(lib), Some(e)) = (self.lib.clone(), self.selected.and_then(|i| self.entries.get(i)).cloned()) else { return };
                self.selected = None;
                let s = self.s.clone();
                cx.spawn_background(move |_| {
                    Msg::Done(s.send("DELETE", "/files", &[("lib", &lib.id), ("path", &e.path)], None).map(|_| t!("files.trash.done", name = e.name)))
                });
            }
            Msg::Drop(DroppedData::StorageItems(items)) => {
                let Some(lib) = self.lib.clone() else {
                    self.error = Some(t!("files.upload.no_library").into());
                    return;
                };
                let files: Vec<PathBuf> = items.into_iter().map(|i| PathBuf::from(i.path)).filter(|p| p.is_file()).collect();
                if files.is_empty() {
                    self.error = Some(t!("files.upload.files_only").into());
                    return;
                }
                self.info = Some(t!("files.upload.started", n = files.len()));
                let (s, dir) = (self.s.clone(), self.path.clone());
                cx.spawn_background(move |_| {
                    let (mut ok, mut skipped) = (0, 0);
                    for f in &files {
                        let name = f.file_name().unwrap().to_string_lossy();
                        match s.upload(&lib.id, &join(&dir, &name), f) {
                            Ok(true) => ok += 1,
                            Ok(false) => skipped += 1,
                            Err(e) => return Msg::Done(Err(t!("files.upload.failed", name = name, error = e))),
                        }
                    }
                    Msg::Done(Ok(if skipped > 0 { t!("files.upload.done_with_skipped", n = ok, skipped = skipped) } else { t!("files.upload.done", n = ok) }))
                });
            }
            Msg::Drop(_) => {}
            Msg::DismissInfo => {
                self.info = None;
                self.error = None;
            }
        }
    }

    fn view(&self, _: &Session, cx: &mut ViewContext<Self>) -> View {
        let mut crumbs = vec![t!("files.page.root").to_string()];
        if let Some(l) = &self.lib {
            crumbs.push(l.name.clone());
            crumbs.extend(self.path.split('/').filter(|p| !p.is_empty()).map(String::from));
        }
        let sel = self.selected.and_then(|i| self.entries.get(i));
        let in_lib = self.lib.is_some();
        let toolbar = StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).children((
            Button::new().is_enabled(in_lib).on_click(cx.message(Msg::Up)).content(t!("common.up")),
            Button::new().is_enabled(in_lib).on_click(cx.message(Msg::Refresh)).content(t!("common.refresh")),
            Button::new().style(ButtonStyle::Accent).is_enabled(sel.is_some()).on_click(cx.message(Msg::Download)).content(t!("files.download.action")),
            Button::new().is_enabled(sel.is_some()).on_click(cx.message(Msg::AskDelete)).content(t!("files.trash.action")),
            TextBox::new().width(180.0).is_enabled(in_lib).placeholder_text(t!("files.folder.new_placeholder")).text(self.new_folder.clone()).on_text_changed(cx.callback(Msg::NewFolder)),
            Button::new().is_enabled(in_lib && !self.new_folder.trim().is_empty()).on_click(cx.message(Msg::Mkdir)).content(t!("files.folder.create")),
            Button::new().on_click(cx.message(Msg::OpenExplorer)).automation_name(t!("files.explorer.open")).content(t!("files.explorer.open")),
        ));
        let notices = StackPanel::new().spacing(4.0).children((
            InfoBar::new()
                .is_open(self.error.is_some())
                .severity(InfoBarSeverity::Error)
                .title(t!("common.error_title"))
                .message(self.error.clone().unwrap_or_default())
                .on_closed(cx.message(Msg::DismissInfo)),
            InfoBar::new()
                .is_open(self.info.is_some() && self.error.is_none())
                .severity(InfoBarSeverity::Success)
                .message(self.info.clone().unwrap_or_default())
                .on_closed(cx.message(Msg::DismissInfo)),
            if self.last_download.as_ref().is_some_and(|p| self.info.as_deref() == Some(t!("files.download.done", path = p).as_str())) {
                HyperlinkButton::new().on_click(cx.message(Msg::Reveal)).content(t!("files.download.reveal")).into()
            } else {
                View::empty()
            },
        ));

        let rows: Vec<KeyedView> = if in_lib {
            self.entries.iter().map(|e| KeyedView::new(e.path.clone(), row(e.dir, &e.name, if e.dir { String::new() } else { api::fmt_bytes(e.size) }, api::fmt_time(&e.mtime)))).collect()
        } else {
            self.libs.iter().map(|l| KeyedView::new(l.id.clone(), row(true, &l.name, String::new(), String::new()))).collect()
        };
        let empty = rows.is_empty() && !self.loading;
        let list: View = if empty {
            TextBlock::new()
                .text(if in_lib { t!("files.page.empty_folder") } else { t!("files.page.no_libraries") })
                .margin(Thickness::xy(0.0, 12.0))
                .into()
        } else {
            ListView::new()
                .margin(Thickness::new(-20.0, 0.0, 0.0, 0.0)) // ListViewItem's 4px margin + 16px padding: keep icons on the page edge, let the highlight bleed
                .selection_mode(ListViewSelectionMode::Single)
                .selected_index(self.selected)
                .on_selection_changed(cx.callback(Msg::Select))
                .collection_slot(ListViewSlot::Items, rows)
        };

        let page = Grid::new()
            .rows([GridLength::Auto, GridLength::Auto, GridLength::Auto, GridLength::Auto, GridLength::STAR])
            .row_spacing(crate::ui::GAP)
            .margin(crate::ui::band(crate::ui::TOP, crate::ui::BOTTOM))
            .children((
                TextBlock::new().text(t!("files.page.title")).font_size(28.0).font_weight(FontWeight::SEMI_BOLD),
                BreadcrumbBar::new().grid_row(1).items_source(crumbs).on_item_clicked(cx.callback(Msg::Crumb)),
                Border::new().grid_row(2).content(toolbar),
                Border::new().grid_row(3).content(notices),
                Border::new().grid_row(4).content(list),
                ContentDialog::new()
                    .is_open(self.confirm_delete)
                    .title(t!("files.trash.confirm_title", name = sel.map(|e| e.name.as_str()).unwrap_or("")))
                    .primary_button_text(t!("files.trash.action"))
                    .close_button_text(t!("common.cancel"))
                    .on_closed(cx.callback(Msg::DeleteClosed))
                    .content(TextBlock::new().text(t!("files.trash.confirm_body")).text_wrapping(TextWrapping::Wrap)),
            ));
        Border::new()
            .background(Color::transparent()) // transparent but hit-testable, so drops land anywhere
            .drop_policy(DragDropPolicy::new().storage_items(DragDropAction::new(DragDropOperation::Copy).caption(t!("files.upload.drop_caption"))))
            .on_drop(cx.callback(Msg::Drop))
            .content(page)
    }
}

impl FilesPage {
    fn go(&mut self, path: String, cx: &ComponentContext<Self>) {
        let Some(lib) = self.lib.clone() else { return };
        self.path = path.clone();
        self.selected = None;
        self.loading = true;
        self.error = None;
        let s = self.s.clone();
        cx.spawn_background(move |_| Msg::Listed(path.clone(), s.get("/files", &[("lib", &lib.id), ("path", &path)])));
    }
}

fn row(dir: bool, name: &str, size: String, when: String) -> View {
    Grid::new()
        .columns([GridLength::Pixel(32.0), GridLength::STAR, GridLength::Pixel(110.0), GridLength::Pixel(150.0)])
        .margin(Thickness::xy(0.0, 6.0))
        .children((
            SymbolIcon::new().symbol(if dir { Symbol::Folder } else { Symbol::Document }),
            TextBlock::new().grid_column(1).text(name.to_string()).text_trimming(TextTrimming::CharacterEllipsis).vertical_alignment(VerticalAlignment::Center),
            TextBlock::new().grid_column(2).text(size).opacity(0.68).vertical_alignment(VerticalAlignment::Center),
            TextBlock::new().grid_column(3).text(when).opacity(0.68).vertical_alignment(VerticalAlignment::Center),
        ))
        .into()
}

fn join(dir: &str, name: &str) -> String {
    if dir.is_empty() || dir == "." { name.to_string() } else { format!("{dir}/{name}") }
}

/// %USERPROFILE%\Downloads\name, adding " (n)" instead of overwriting.
fn unique_download_path(name: &str) -> PathBuf {
    let dir = std::env::var_os("USERPROFILE").map(PathBuf::from).unwrap_or_else(std::env::temp_dir).join("Downloads");
    let _ = std::fs::create_dir_all(&dir);
    let p = std::path::Path::new(name);
    let (stem, ext) = (p.file_stem().unwrap_or_default().to_string_lossy(), p.extension().map(|e| format!(".{}", e.to_string_lossy())).unwrap_or_default());
    let mut dest = dir.join(name);
    let mut n = 1;
    while dest.exists() {
        dest = dir.join(format!("{stem} ({n}){ext}"));
        n += 1;
    }
    dest
}
