//! 備份: copy a local folder to the NAS (design frame 03). nekod places each file by this computer's
//! device settings (the rule Windows and Android use) and remembers what was sent, so files already
//! backed up are skipped without uploading, and nothing on the NAS is overwritten.

use crate::api::{self, BackupCheckItem, BackupDevice, Library, Listing, R, Session};
use crate::ui;
use adw::prelude::*;
use gtk::{gio, glib};
use std::cell::RefCell;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

const CHECK_BATCH: usize = 1000;

enum Progress {
    Listed {
        total: usize,
        already: usize,
    },
    Step {
        uploaded: bool,
        failed: Option<String>,
    },
    Done(R<()>),
}

#[derive(Default)]
struct Run {
    total: usize,
    uploaded: usize,
    skipped: usize,
    failed: Vec<String>,
    stop: Option<Arc<AtomicBool>>,
}

/// This computer's saved device, or a new one named after it.
fn load_device(st: &api::Settings) -> BackupDevice {
    st.backup_device.clone().unwrap_or_else(|| BackupDevice {
        id: api::new_uuid(),
        name: api::computer_name(),
        folder: String::new(),
        by_month: false,
        rename: false,
    })
}

pub fn build(s: &Session) -> gtk::Widget {
    let st = api::load_settings();
    let device = Rc::new(RefCell::new(load_device(&st)));
    let folder = Rc::new(RefCell::new(if st.backup_folder.is_empty() {
        glib::user_special_dir(glib::UserDirectory::Pictures)
            .map(|p| p.to_string_lossy().to_string())
            .unwrap_or_default()
    } else {
        st.backup_folder.clone()
    }));
    let libs: Rc<RefCell<Vec<Library>>> = Rc::default();
    let run: Rc<RefCell<Run>> = Rc::default();

    let page = adw::PreferencesPage::new();

    // Status card: the last result, or the one under way, and the button that starts or stops it.
    let card = ui::hbox(18);
    card.add_css_class("card");
    card.add_css_class("backup-card");
    let badge = gtk::Image::builder()
        .icon_name("object-select-symbolic")
        .pixel_size(28)
        .css_classes(["backup-badge"])
        .valign(gtk::Align::Center)
        .build();
    let texts = ui::vbox(2);
    texts.set_hexpand(true);
    texts.set_valign(gtk::Align::Center);
    let title = gtk::Label::builder()
        .xalign(0.0)
        .wrap(true)
        .css_classes(["title-3"])
        .build();
    let detail = gtk::Label::builder()
        .xalign(0.0)
        .wrap(true)
        .css_classes(["dim-label"])
        .build();
    let bar = gtk::ProgressBar::builder()
        .visible(false)
        .margin_top(8)
        .build();
    texts.append(&title);
    texts.append(&detail);
    texts.append(&bar);
    let start = gtk::Button::builder()
        .label("開始備份")
        .css_classes(["pill", "suggested-action"])
        .valign(gtk::Align::Center)
        .build();
    card.append(&badge);
    card.append(&texts);
    card.append(&start);
    let top = adw::PreferencesGroup::new();
    top.add(&card);
    page.add(&top);

    let source = adw::PreferencesGroup::builder().title("來源").build();
    let src_row = adw::ActionRow::new();
    let pick = ui::icon_button("folder-open-symbolic", "選擇資料夾");
    pick.set_valign(gtk::Align::Center);
    pick.remove_css_class("flat");
    src_row.add_suffix(&pick);
    src_row.set_activatable_widget(Some(&pick));
    source.add(&src_row);
    page.add(&source);

    let dest = adw::PreferencesGroup::builder().title("目的地").build();
    let lib_model = gtk::StringList::new(&[]);
    let lib_row = adw::ComboRow::builder()
        .title("儲存空間")
        .model(&lib_model)
        .build();
    let dir_row = adw::ActionRow::builder()
        .title("資料夾")
        .activatable(true)
        .build();
    dir_row.add_suffix(&gtk::Image::from_icon_name("go-next-symbolic"));
    let name_row = adw::EntryRow::builder()
        .title("這台電腦的名稱")
        .text(&device.borrow().name)
        .build();
    dest.add(&lib_row);
    dest.add(&dir_row);
    dest.add(&name_row);
    page.add(&dest);

    let org = adw::PreferencesGroup::builder()
        .title("整理方式")
        .description("只影響之後備份的檔案")
        .build();
    let by_month = adw::SwitchRow::builder()
        .title("依拍攝日期建立年／月資料夾")
        .subtitle("取代原本的子資料夾")
        .active(device.borrow().by_month)
        .build();
    let rename = adw::SwitchRow::builder()
        .title("依拍攝日期改名")
        .subtitle("例如 IMG_20261126_095412.jpg")
        .active(device.borrow().rename)
        .build();
    org.add(&by_month);
    org.add(&rename);
    page.add(&org);

    let view = adw::ToolbarView::new();
    view.add_top_bar(
        &adw::HeaderBar::builder()
            .title_widget(&adw::WindowTitle::new("備份", ""))
            .build(),
    );
    view.set_content(Some(&page));

    // ---- showing state ----
    let show_source = {
        let (src_row, folder) = (src_row.clone(), folder.clone());
        move || {
            let p = folder.borrow().clone();
            let name = Path::new(&p)
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_else(|| "未選擇".into());
            src_row.set_title(&name);
            src_row.set_subtitle(&p);
        }
    };
    show_source();
    let show_dir = {
        let (dir_row, device) = (dir_row.clone(), device.clone());
        move || dir_row.set_subtitle(&device.borrow().target())
    };
    show_dir();
    let show_status = {
        let (title, detail, badge, bar, start, run) = (
            title.clone(),
            detail.clone(),
            badge.clone(),
            bar.clone(),
            start.clone(),
            run.clone(),
        );
        Rc::new(move || {
            let r = run.borrow();
            let running = r.stop.is_some();
            start.set_label(if running { "停止" } else { "開始備份" });
            if running {
                start.remove_css_class("suggested-action")
            } else {
                start.add_css_class("suggested-action")
            }
            bar.set_visible(running && r.total > 0);
            badge.set_visible(!running);
            if running {
                let done = r.uploaded + r.skipped + r.failed.len();
                title.set_label(if r.total == 0 {
                    "正在列出要備份的檔案…"
                } else {
                    "正在備份"
                });
                detail.set_label(&if r.total == 0 {
                    String::new()
                } else {
                    format!(
                        "{done} / {} 個檔案 · 新上傳 {} · 失敗 {}",
                        r.total,
                        r.uploaded,
                        r.failed.len()
                    )
                });
                bar.set_fraction(if r.total > 0 {
                    done as f64 / r.total as f64
                } else {
                    0.0
                });
                return;
            }
            match api::load_settings().last_backup {
                Some((when, files, uploaded, failed)) => {
                    title.set_label(&format!(
                        "{when} {}",
                        if failed == 0 {
                            "備份完成"
                        } else {
                            "備份完成，部分失敗"
                        }
                    ));
                    detail.set_label(&format!(
                        "{} 個檔案 · 新上傳 {uploaded} · 失敗 {failed}",
                        group_digits(files)
                    ));
                    badge.set_icon_name(Some(if failed == 0 {
                        "object-select-symbolic"
                    } else {
                        "dialog-warning-symbolic"
                    }));
                    if failed == 0 {
                        badge.remove_css_class("warning")
                    } else {
                        badge.add_css_class("warning")
                    }
                }
                None => {
                    title.set_label("尚未備份");
                    detail.set_label("選好來源和目的地後開始。");
                    badge.set_icon_name(Some("nc-backup-symbolic"));
                }
            }
        })
    };
    show_status();

    // ---- libraries ----
    let (s2, libs2, lib_model2, lib_row2) =
        (s.clone(), libs.clone(), lib_model.clone(), lib_row.clone());
    let saved_lib = st.backup_library.clone();
    ui::spawn(
        move || s2.get::<Vec<Library>>(api::paths::LIBRARIES, &[]),
        move |r| match r {
            Ok(all) => {
                // Only where this user may write.
                let writable: Vec<Library> = all.into_iter().filter(|l| l.role != "view").collect();
                for l in &writable {
                    lib_model2.append(&l.name);
                }
                if let Some(i) = writable.iter().position(|l| l.id == saved_lib) {
                    lib_row2.set_selected(i as u32);
                }
                *libs2.borrow_mut() = writable;
            }
            Err(e) => ui::toast(&lib_row2, &e),
        },
    );

    // ---- editing ----
    let (folder2, show_source2) = (folder.clone(), Rc::new(show_source));
    pick.connect_clicked(move |b| {
        let dialog = gtk::FileDialog::builder()
            .title("選擇要備份的資料夾")
            .modal(true)
            .build();
        let cur = folder2.borrow().clone();
        if !cur.is_empty() {
            dialog.set_initial_folder(Some(&gio::File::for_path(&cur)));
        }
        let (folder3, show) = (folder2.clone(), show_source2.clone());
        let win = b.root().and_downcast::<gtk::Window>();
        dialog.select_folder(win.as_ref(), gio::Cancellable::NONE, move |r| {
            if let Ok(f) = r
                && let Some(p) = f.path()
            {
                *folder3.borrow_mut() = p.to_string_lossy().to_string();
                show();
                let v = folder3.borrow().clone();
                api::update_settings(|st| st.backup_folder = v);
            }
        });
    });
    let (device2, show_dir2) = (device.clone(), Rc::new(show_dir));
    let sd = show_dir2.clone();
    name_row.connect_changed(move |e| {
        device2.borrow_mut().name = e.text().trim().to_string();
        sd();
    });
    let device2 = device.clone();
    by_month.connect_active_notify(move |r| device2.borrow_mut().by_month = r.is_active());
    let device2 = device.clone();
    rename.connect_active_notify(move |r| device2.borrow_mut().rename = r.is_active());
    let (s2, device2, libs2, lib_row2) = (s.clone(), device.clone(), libs.clone(), lib_row.clone());
    dir_row.connect_activated(move |row| {
        let Some(lib) = libs2.borrow().get(lib_row2.selected() as usize).cloned() else {
            return ui::toast(row, "請先選擇儲存空間。");
        };
        let (device3, sd) = (device2.clone(), show_dir2.clone());
        pick_remote_folder(row, &s2, lib, &device2.borrow(), move |chosen| {
            device3.borrow_mut().folder = chosen;
            sd();
        });
    });

    // ---- running ----
    let (s2, device2, folder2, libs2, lib_row2, run2, show2) = (
        s.clone(),
        device.clone(),
        folder.clone(),
        libs.clone(),
        lib_row.clone(),
        run.clone(),
        show_status.clone(),
    );
    let controls: Vec<gtk::Widget> = vec![
        pick.clone().upcast(),
        lib_row.clone().upcast(),
        dir_row.clone().upcast(),
        name_row.clone().upcast(),
        by_month.clone().upcast(),
        rename.clone().upcast(),
    ];
    start.connect_clicked(move |b| {
        if let Some(stop) = run2.borrow().stop.clone() {
            stop.store(true, Ordering::Relaxed);
            return;
        }
        let root = PathBuf::from(folder2.borrow().trim());
        if !root.is_dir() {
            return ui::toast(b, "找不到這個資料夾，請重新選擇。");
        }
        let Some(lib) = libs2.borrow().get(lib_row2.selected() as usize).cloned() else {
            return ui::toast(b, "請選擇要備份到哪個儲存空間。");
        };
        if let Some(p) = api::validate_device_name(&device2.borrow().name) {
            return ui::toast(b, p);
        }
        let d = device2.borrow().clone();
        api::update_settings(|st| {
            st.backup_folder = root.to_string_lossy().to_string();
            st.backup_library = lib.id.clone();
            st.backup_device = Some(d.clone());
        });
        let stop = Arc::new(AtomicBool::new(false));
        *run2.borrow_mut() = Run {
            stop: Some(stop.clone()),
            ..Default::default()
        };
        for c in &controls {
            c.set_sensitive(false);
        }
        show2();
        let (tx, rx) = std::sync::mpsc::channel::<Progress>();
        let s3 = s2.clone();
        std::thread::spawn(move || {
            let r = run_backup(&s3, &d, &lib.id, &root, &stop, &tx);
            let _ = tx.send(Progress::Done(r));
        });
        let (run3, show3, controls3, b3) =
            (run2.clone(), show2.clone(), controls.clone(), b.clone());
        glib::timeout_add_local(std::time::Duration::from_millis(150), move || {
            let mut finished = None;
            while let Ok(p) = rx.try_recv() {
                let mut r = run3.borrow_mut();
                match p {
                    Progress::Listed { total, already } => {
                        r.total = total;
                        r.skipped = already;
                    }
                    Progress::Step { uploaded, failed } => match failed {
                        Some(e) => r.failed.push(e),
                        None if uploaded => r.uploaded += 1,
                        None => r.skipped += 1,
                    },
                    Progress::Done(res) => finished = Some(res),
                }
            }
            let Some(res) = finished else {
                show3();
                return glib::ControlFlow::Continue;
            };
            let stopped = run3
                .borrow()
                .stop
                .as_ref()
                .is_some_and(|s| s.load(Ordering::Relaxed));
            {
                let mut r = run3.borrow_mut();
                r.stop = None;
                if res.is_ok() && !stopped {
                    let now = glib::DateTime::now_local()
                        .ok()
                        .and_then(|n| n.format("%-m月%-d日 %H:%M").ok())
                        .map(|s| s.to_string())
                        .unwrap_or_default();
                    let last = (now, r.total, r.uploaded, r.failed.len());
                    api::update_settings(|st| st.last_backup = Some(last));
                }
            }
            for c in &controls3 {
                c.set_sensitive(true);
            }
            show3();
            match res {
                Err(e) => ui::toast(&b3, &e),
                Ok(()) if stopped => ui::toast(&b3, "已停止。下次會從還沒上傳的檔案繼續。"),
                Ok(()) => {
                    let failed = run3.borrow().failed.len();
                    if failed > 0 {
                        ui::toast(
                            &b3,
                            &format!("有 {failed} 個檔案失敗，再按一次「開始備份」會重試。"),
                        );
                    }
                }
            }
            glib::ControlFlow::Break
        });
    });

    view.upcast()
}

/// "3,860"
fn group_digits(n: usize) -> String {
    let s = n.to_string();
    let mut out = String::new();
    for (i, c) in s.chars().enumerate() {
        if i > 0 && (s.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(c);
    }
    out
}

/// Registers the device, lists the folder, drops what the NAS already has, then uploads the rest.
fn run_backup(
    s: &Session,
    d: &BackupDevice,
    lib: &str,
    root: &Path,
    stop: &AtomicBool,
    tx: &std::sync::mpsc::Sender<Progress>,
) -> R<()> {
    s.put_device(d, lib)?;
    let files = list_files(root)?;
    let mut todo = Vec::with_capacity(files.len());
    for batch in files.chunks(CHECK_BATCH) {
        if stop.load(Ordering::Relaxed) {
            return Ok(());
        }
        let keys: Vec<BackupCheckItem> = batch
            .iter()
            .map(|p| {
                let (size, sha256) = api::backup_fingerprint(p).unwrap_or_default();
                BackupCheckItem {
                    source: source_key(p),
                    size,
                    sha256,
                }
            })
            .collect();
        let done = s.backup_check(&d.id, &keys)?;
        for ((file, key), backed_up) in batch.iter().zip(keys).zip(done) {
            if !backed_up || key.sha256.is_empty() {
                todo.push(file.clone());
            }
        }
    }
    let _ = tx.send(Progress::Listed {
        total: files.len(),
        already: files.len() - todo.len(),
    });
    for file in todo {
        if stop.load(Ordering::Relaxed) {
            break;
        }
        let name = relative_name(root, &file);
        let step = match s.backup_upload(&d.id, &source_key(&file), &name, &file) {
            Ok(skipped) => Progress::Step {
                uploaded: !skipped,
                failed: None,
            },
            Err(e) => Progress::Step {
                uploaded: false,
                failed: Some(format!("{name}：{e}")),
            },
        };
        let _ = tx.send(step);
    }
    Ok(())
}

/// Identifies a local file to the NAS's backup history by its full path, so the same relative
/// path under two different backed-up folders isn't mistaken for one file.
fn source_key(file: &Path) -> String {
    file.to_string_lossy().to_string()
}

/// The path inside the backed-up folder, which the NAS keeps unless year/month folders replace it.
fn relative_name(root: &Path, file: &Path) -> String {
    file.strip_prefix(root)
        .unwrap_or(file)
        .to_string_lossy()
        .to_string()
}

/// All regular files under `root`, skipping hidden names; symlinks are not followed.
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
            if ent.file_name().to_string_lossy().starts_with('.') {
                continue;
            }
            match ent.file_type() {
                Ok(t) if t.is_dir() => dirs.push(ent.path()),
                Ok(t) if t.is_file() => out.push(ent.path()),
                _ => {}
            }
        }
    }
    out.sort();
    Ok(out)
}

/// Lists the folder the picker shows; set once the list exists, since it calls itself.
type Reload = Box<dyn Fn()>;

/// 資料夾: browse the library's folders, make one, or go back to the default.
fn pick_remote_folder(
    parent: &impl IsA<gtk::Widget>,
    s: &Session,
    lib: Library,
    d: &BackupDevice,
    chosen: impl Fn(String) + 'static,
) {
    let list = gtk::ListBox::builder()
        .css_classes(["boxed-list"])
        .selection_mode(gtk::SelectionMode::None)
        .build();
    let here = adw::WindowTitle::new(&lib.name, "");
    let up = ui::icon_button("go-previous-symbolic", "上一層");
    let mkdir = ui::icon_button("folder-new-symbolic", "新資料夾");
    let header = adw::HeaderBar::builder().title_widget(&here).build();
    header.pack_start(&up);
    header.pack_end(&mkdir);
    let use_default = gtk::Button::builder()
        .label(format!(
            "使用預設（{}）",
            api::default_backup_folder(api::PLATFORM, &d.name)
        ))
        .css_classes(["pill"])
        .build();
    let use_here = gtk::Button::builder()
        .label("使用這個資料夾")
        .css_classes(["pill", "suggested-action"])
        .build();
    let actions = ui::hbox(8);
    actions.set_halign(gtk::Align::Center);
    actions.append(&use_default);
    actions.append(&use_here);
    let body = ui::vbox(18);
    body.set_margin_start(18);
    body.set_margin_end(18);
    body.set_margin_top(12);
    body.set_margin_bottom(18);
    body.append(
        &gtk::ScrolledWindow::builder()
            .child(&list)
            .vexpand(true)
            .hscrollbar_policy(gtk::PolicyType::Never)
            .min_content_height(280)
            .build(),
    );
    body.append(&actions);
    let view = adw::ToolbarView::new();
    view.add_top_bar(&header);
    view.set_content(Some(&body));
    let dialog = adw::Dialog::builder()
        .title("備份到")
        .content_width(420)
        .content_height(480)
        .child(&view)
        .build();

    let cur = Rc::new(RefCell::new(d.folder.trim_matches('/').to_string()));
    let load: Rc<RefCell<Option<Reload>>> = Rc::default();
    let l2 = load.clone();
    let (s2, lib2, cur2, list2, here2, up2) = (
        s.clone(),
        lib.clone(),
        cur.clone(),
        list.clone(),
        here.clone(),
        up.clone(),
    );
    *load.borrow_mut() = Some(Box::new(move || {
        let path = cur2.borrow().clone();
        here2.set_subtitle(&path);
        up2.set_sensitive(!path.is_empty());
        list2.remove_all();
        let (s3, lib3, list3, cur3, l3) = (
            s2.clone(),
            lib2.clone(),
            list2.clone(),
            cur2.clone(),
            l2.clone(),
        );
        ui::spawn(
            move || s3.get::<Listing>(api::paths::FILES, &[("lib", &lib3.id), ("path", &path)]),
            move |r| {
                let dirs: Vec<_> = r
                    .map(|l| {
                        l.entries
                            .into_iter()
                            .filter(|e| e.dir && !e.name.starts_with('.'))
                            .collect()
                    })
                    .unwrap_or_default();
                if dirs.is_empty() {
                    list3.append(
                        &adw::ActionRow::builder()
                            .title("沒有子資料夾")
                            .sensitive(false)
                            .build(),
                    );
                }
                for e in dirs {
                    let row = adw::ActionRow::builder()
                        .title(&e.name)
                        .activatable(true)
                        .build();
                    row.add_prefix(&gtk::Image::from_icon_name("folder-symbolic"));
                    row.add_suffix(&gtk::Image::from_icon_name("go-next-symbolic"));
                    let (cur4, l4) = (cur3.clone(), l3.clone());
                    row.connect_activated(move |_| {
                        *cur4.borrow_mut() = e.path.trim_start_matches("./").to_string();
                        if let Some(f) = l4.borrow().as_ref() {
                            f()
                        }
                    });
                    list3.append(&row);
                }
            },
        );
    }));
    let run_load = {
        let load = load.clone();
        move || {
            if let Some(f) = load.borrow().as_ref() {
                f()
            }
        }
    };
    run_load();
    let (cur2, rl) = (cur.clone(), Rc::new(run_load));
    let r2 = rl.clone();
    up.connect_clicked(move |_| {
        let p = cur2.borrow().clone();
        *cur2.borrow_mut() = p
            .rsplit_once('/')
            .map(|(a, _)| a.to_string())
            .unwrap_or_default();
        r2();
    });
    let (s2, cur2, r2) = (s.clone(), cur.clone(), rl.clone());
    mkdir.connect_clicked(move |b| {
        let (s3, cur3, r3, lib3) = (s2.clone(), cur2.clone(), r2.clone(), lib.clone());
        ui::ask_name(b, "新資料夾", "", "建立", move |name| {
            let base = cur3.borrow().clone();
            let target = if base.is_empty() {
                name.clone()
            } else {
                format!("{base}/{name}")
            };
            let (s4, cur4, r4, lib4) = (s3.clone(), cur3.clone(), r3.clone(), lib3.clone());
            ui::spawn(
                move || {
                    s4.send(
                        "POST",
                        api::paths::FILE_MKDIR,
                        &[],
                        Some(serde_json::json!({ "lib": lib4.id, "path": target })),
                    )
                    .map(|_| target)
                },
                move |r| match r {
                    Ok(t) => {
                        *cur4.borrow_mut() = t;
                        r4();
                    }
                    Err(e) => eprintln!("mkdir: {e}"),
                },
            );
        });
    });
    let chosen = Rc::new(chosen);
    let (c2, d2) = (chosen.clone(), dialog.clone());
    use_default.connect_clicked(move |_| {
        c2(String::new());
        d2.close();
    });
    let (c2, d2, cur2) = (chosen.clone(), dialog.clone(), cur.clone());
    use_here.connect_clicked(move |_| {
        c2(cur2.borrow().clone());
        d2.close();
    });
    dialog.present(Some(parent));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn digits_are_grouped() {
        assert_eq!(group_digits(3860), "3,860");
        assert_eq!(group_digits(126), "126");
        assert_eq!(group_digits(1_234_567), "1,234,567");
    }

    #[test]
    fn lists_files_skipping_hidden() {
        let d = std::env::temp_dir().join(format!("neko-list-{}", std::process::id()));
        std::fs::create_dir_all(d.join("sub")).unwrap();
        std::fs::write(d.join("a.jpg"), b"1").unwrap();
        std::fs::write(d.join("sub").join("b.mp4"), b"2").unwrap();
        std::fs::create_dir_all(d.join(".git")).unwrap();
        std::fs::write(d.join(".git").join("c"), b"3").unwrap();
        let got: Vec<String> = list_files(&d)
            .unwrap()
            .iter()
            .map(|p| relative_name(&d, p))
            .collect();
        std::fs::remove_dir_all(&d).unwrap();
        assert_eq!(got, vec!["a.jpg", "sub/b.mp4"]);
    }

    #[test]
    fn new_devices_use_the_desktop_folder() {
        let d = load_device(&api::Settings::default());
        assert!(d.target().starts_with("電腦備份/"));
        assert_eq!(d.id.len(), 36);
    }
}
