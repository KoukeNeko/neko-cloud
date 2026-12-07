//! Spacing shared by both apps (see design/unified-layout.html): every page's title,
//! context row and content start on one 40px edge.

use windows_reactor::Thickness;

pub const EDGE: f64 = 40.0; // page left and right edge
pub const TOP: f64 = 28.0; // top of the page area to the page title
pub const BOTTOM: f64 = 24.0; // end of page content to the window bottom
pub const GAP: f64 = 12.0; // between page header rows: title, context, content
pub const INSET: f64 = 16.0; // things floating over content (map controls, info bars) and pane footers
pub const PANEL: f64 = 24.0; // inside a side panel

/// A full-width page band: page edges left and right, `top` and `bottom` as given.
pub fn band(top: f64, bottom: f64) -> Thickness {
    Thickness::new(EDGE, top, EDGE, bottom)
}

/// The window in front, to own a dialog opened from a click in it.
pub fn foreground_window() -> isize {
    unsafe { windows::Win32::UI::WindowsAndMessaging::GetForegroundWindow().0 as isize }
}

/// The open-file dialog for audio files, several at once, owned by `owner`; empty when cancelled.
/// Blocks until it closes, on a thread of its own (the dialog wants a single-threaded apartment).
pub fn pick_audio_files(owner: isize, title: &str, kind: &str) -> Vec<std::path::PathBuf> {
    let (title, kind) = (title.to_string(), kind.to_string());
    std::thread::spawn(move || unsafe {
        use windows::Win32::Foundation::HWND;
        use windows::Win32::System::Com::*;
        use windows::Win32::UI::Shell::Common::COMDLG_FILTERSPEC;
        use windows::Win32::UI::Shell::*;
        use windows::core::{HSTRING, PCWSTR};
        if CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE).is_err() {
            return vec![];
        }
        let run = || -> windows::core::Result<Vec<std::path::PathBuf>> {
            let d: IFileOpenDialog = CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER)?;
            d.SetOptions(d.GetOptions()? | FOS_ALLOWMULTISELECT | FOS_FILEMUSTEXIST | FOS_FORCEFILESYSTEM)?;
            d.SetTitle(&HSTRING::from(title))?;
            let (name, spec) = (HSTRING::from(kind), HSTRING::from("*.flac;*.mp3;*.m4a;*.aac;*.alac;*.wav;*.aif;*.aiff;*.ogg;*.opus;*.wma;*.ape;*.wv;*.dsf;*.dff"));
            d.SetFileTypes(&[COMDLG_FILTERSPEC { pszName: PCWSTR(name.as_ptr()), pszSpec: PCWSTR(spec.as_ptr()) }])?;
            if d.Show(Some(HWND(owner as *mut _))).is_err() {
                return Ok(vec![]); // cancelled
            }
            let items = d.GetResults()?;
            let mut out = vec![];
            for i in 0..items.GetCount()? {
                let p = items.GetItemAt(i)?.GetDisplayName(SIGDN_FILESYSPATH)?;
                out.push(std::path::PathBuf::from(p.to_string().unwrap_or_default()));
                CoTaskMemFree(Some(p.0 as _));
            }
            Ok(out)
        };
        let files = run().unwrap_or_default();
        CoUninitialize();
        files
    })
    .join()
    .unwrap_or_default()
}

/// Resolves `file` (an .ico) next to the running executable once, if present. One icon per process.
pub fn window_icon(file: &str) -> Option<&'static str> {
    use std::sync::OnceLock;
    static ICON: OnceLock<Option<&'static str>> = OnceLock::new();
    *ICON.get_or_init(|| {
        let p = std::env::current_exe().ok()?.with_file_name(file);
        p.is_file().then(|| Box::leak(p.to_string_lossy().into_owned().into_boxed_str()) as &'static str)
    })
}
