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

/// Resolves `file` (an .ico) next to the running executable once, if present. One icon per process.
pub fn window_icon(file: &str) -> Option<&'static str> {
    use std::sync::OnceLock;
    static ICON: OnceLock<Option<&'static str>> = OnceLock::new();
    *ICON.get_or_init(|| {
        let p = std::env::current_exe().ok()?.with_file_name(file);
        p.is_file().then(|| Box::leak(p.to_string_lossy().into_owned().into_boxed_str()) as &'static str)
    })
}
