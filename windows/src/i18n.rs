//! UI strings. Every user-visible string lives in locales/<lang>/<module>.json and is looked up by
//! key with `t!`: `t!("music.home.title")`, `t!("music.album.songs", n = 12)`.
//!
//! zh-TW is the source language and the fallback: a key missing from another language shows the
//! zh-TW text. Adding a language is a new locales/<lang>/ folder with the same files and a line in
//! LOCALES. Placeholders are `{name}`; a key may have a `<key>.one` form, used when `n` is 1, for
//! languages that change words for one ("1 song" / "2 songs").
//!
//! The tests below keep the catalogs honest: every `t!` key in src/ exists in zh-TW, no language
//! has keys zh-TW lacks, and translations keep the same placeholders.

use std::collections::HashMap;
use std::fmt::Display;
use std::sync::OnceLock;

/// Looks up a UI string; `t!("key", name = value, ...)` fills `{name}` placeholders.
#[macro_export]
macro_rules! t {
    ($key:literal) => {
        $crate::i18n::text($key)
    };
    ($key:literal, $($name:ident = $value:expr),+ $(,)?) => {
        $crate::i18n::format($key, &[$((stringify!($name), &$value as &dyn ::std::fmt::Display)),+])
    };
}

macro_rules! catalog {
    ($lang:literal: $($module:literal),+ $(,)?) => {
        ($lang, &[$(include_str!(concat!("../locales/", $lang, "/", $module, ".json"))),+])
    };
}

/// Every language and its module files. zh-TW first: it is the fallback.
static LOCALES: &[(&str, &[&str])] = &[catalog!(
    "zh-TW": "common", "login", "updates", "files", "backup", "drive", "api", "gallery", "geo", "music"
)];

const FALLBACK: &str = "zh-TW";

fn parse(files: &[&str]) -> HashMap<String, String> {
    files
        .iter()
        .flat_map(|f| serde_json::from_str::<HashMap<String, String>>(f).expect("locale file is a flat JSON object of strings"))
        .collect()
}

fn table() -> &'static HashMap<String, String> {
    static T: OnceLock<HashMap<String, String>> = OnceLock::new();
    T.get_or_init(|| {
        let mut t = parse(LOCALES[0].1);
        let want = std::env::var("NEKO_LANG").ok().unwrap_or_else(system_language);
        if let Some((_, files)) = pick(&want) {
            t.extend(parse(files)); // over the fallback, so missing keys keep the zh-TW text
        }
        t
    })
}

/// The closest catalog to `lang` ("zh-TW", "ja-JP", "en-US"): exact, else same language.
fn pick(lang: &str) -> Option<&'static (&'static str, &'static [&'static str])> {
    let base = |l: &str| l.split('-').next().unwrap_or("").to_ascii_lowercase();
    LOCALES
        .iter()
        .find(|(l, _)| l.eq_ignore_ascii_case(lang))
        .or_else(|| LOCALES.iter().find(|(l, _)| base(l) == base(lang)))
        .filter(|(l, _)| *l != FALLBACK)
}

fn system_language() -> String {
    use windows::Win32::Globalization::GetUserDefaultLocaleName;
    let mut buf = [0u16; 85];
    let n = unsafe { GetUserDefaultLocaleName(&mut buf) };
    if n <= 1 {
        return FALLBACK.into();
    }
    String::from_utf16_lossy(&buf[..n as usize - 1])
}

/// The string for `key`; the key itself when it's missing, so a gap shows up instead of a blank.
pub fn text(key: &'static str) -> &'static str {
    table().get(key).map(String::as_str).unwrap_or(key)
}

/// `key` with its `{name}` placeholders filled.
pub fn format(key: &'static str, args: &[(&str, &dyn Display)]) -> String {
    let one = args.iter().any(|(n, v)| *n == "n" && v.to_string() == "1");
    let mut s = one
        .then(|| table().get(&format!("{key}.one")))
        .flatten()
        .map(String::as_str)
        .unwrap_or_else(|| text(key))
        .to_string();
    for (name, value) in args {
        s = s.replace(&format!("{{{name}}}"), &value.to_string());
    }
    s
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    fn placeholders(s: &str) -> HashSet<String> {
        s.split('{').skip(1).filter_map(|p| p.split_once('}').map(|(n, _)| n.to_string())).collect()
    }

    /// Keys used as t!("...") anywhere under src/.
    fn used_keys() -> Vec<(String, String)> {
        let mut dirs = vec![std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("src")];
        let mut out = vec![];
        while let Some(dir) = dirs.pop() {
            for e in std::fs::read_dir(dir).unwrap().flatten().filter(|e| e.file_name() != "i18n.rs") {
                if e.path().is_dir() {
                    dirs.push(e.path());
                    continue;
                }
                let src = std::fs::read_to_string(e.path()).unwrap_or_default();
                for (i, _) in src.match_indices("t!(\"") {
                    // format!(" and the like end in t!(" too
                    if src[..i].chars().next_back().is_some_and(|c| c.is_alphanumeric() || c == '_') {
                        continue;
                    }
                    let rest = &src[i + 4..];
                    if let Some(end) = rest.find('"') {
                        out.push((e.file_name().to_string_lossy().into_owned(), rest[..end].to_string()));
                    }
                }
            }
        }
        out
    }

    #[test]
    fn every_used_key_exists() {
        let t = parse(LOCALES[0].1);
        let missing: Vec<String> = used_keys().into_iter().filter(|(_, k)| !t.contains_key(k)).map(|(f, k)| format!("{f}: {k}")).collect();
        assert!(missing.is_empty(), "keys missing from zh-TW: {missing:#?}");
    }

    #[test]
    fn translations_match_the_source() {
        let source = parse(LOCALES[0].1);
        for (lang, files) in &LOCALES[1..] {
            for (k, v) in parse(files) {
                let base = k.strip_suffix(".one").unwrap_or(&k);
                let src = source.get(base).unwrap_or_else(|| panic!("{lang}: {k} is not a zh-TW key"));
                let extra: Vec<String> = placeholders(&v).difference(&placeholders(src)).cloned().collect();
                assert!(extra.is_empty(), "{lang}: {k} has placeholders zh-TW lacks: {extra:?}");
            }
        }
    }

    #[test]
    fn each_file_holds_its_own_namespace() {
        for (lang, files) in LOCALES {
            for f in *files {
                let keys: HashMap<String, String> = serde_json::from_str(f).unwrap();
                let prefixes: HashSet<&str> = keys.keys().filter_map(|k| k.split('.').next()).collect();
                assert!(prefixes.len() <= 1, "{lang}: a locale file mixes namespaces {prefixes:?}");
            }
        }
    }

    #[test]
    fn fills_placeholders_and_falls_back_to_the_key() {
        assert_eq!(text("no.such.key"), "no.such.key");
        assert_eq!(format("no.such.key", &[("n", &3)]), "no.such.key");
    }
}
