use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

fn main() {
    // Copies the Windows App SDK runtime next to the exe, so users need no separate installer.
    windows_reactor_setup::as_self_contained();
    embed_windows_icon();
}

fn embed_windows_icon() {
    let rc_exe = find_rc_exe();
    if rc_exe.is_none() {
        println!("cargo:warning=rc.exe not found; skipping .exe icon resource embedding");
    }
    for (icon, bins) in [("neko-cloud", &["neko-cloud", "neko-drive", "neko-music"][..]), ("neko-photos", &["neko-photos"][..])] {
        embed_icon(icon, bins, rc_exe.as_deref());
    }
}

fn embed_icon(name: &str, bins: &[&str], rc_exe: Option<&Path>) {
    let ico = PathBuf::from(format!("assets/{name}.ico"));
    let rc_file = PathBuf::from(format!("assets/{name}.rc"));
    println!("cargo:rerun-if-changed={}", rc_file.display());
    println!("cargo:rerun-if-changed={}", ico.display());
    if !ico.is_file() || !rc_file.is_file() {
        return;
    }

    let out_dir = PathBuf::from(env::var("OUT_DIR").expect("OUT_DIR not set"));
    // Place the .ico next to the built binaries so WindowVisuals::icon can load it at runtime.
    if let Some(target_dir) = env::var_os("PROFILE")
        .and_then(|p| out_dir.ancestors().find(|a| a.file_name() == Some(&p)).map(Path::to_path_buf))
    {
        let _ = fs::copy(&ico, target_dir.join(format!("{name}.ico")));
    }

    let Some(rc_exe) = rc_exe else { return };
    let res_path = out_dir.join(format!("{name}.res"));
    let status = Command::new(rc_exe)
        .args(["/nologo", "/fo"])
        .arg(&res_path)
        .arg(&rc_file)
        .status();

    if matches!(status, Ok(s) if s.success()) {
        for bin in bins {
            println!("cargo:rustc-link-arg-bin={bin}={}", res_path.display());
        }
    } else {
        println!("cargo:warning=rc.exe failed to compile {}", rc_file.display());
    }
}

fn find_rc_exe() -> Option<PathBuf> {
    if let Some(paths) = env::var_os("PATH") {
        for dir in env::split_paths(&paths) {
            let candidate = dir.join("rc.exe");
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }

    let arch = match env::var("CARGO_CFG_TARGET_ARCH").as_deref() {
        Ok("aarch64") => "arm64",
        Ok("x86") => "x86",
        _ => "x64",
    };

    for env_var in ["ProgramFiles(x86)", "ProgramFiles"] {
        let Some(pf) = env::var_os(env_var) else { continue };
        let bin_root = PathBuf::from(pf).join("Windows Kits").join("10").join("bin");
        let Ok(entries) = fs::read_dir(&bin_root) else { continue };
        let mut versions: Vec<PathBuf> = entries
            .flatten()
            .map(|e| e.path().join(arch).join("rc.exe"))
            .filter(|p| p.is_file())
            .collect();
        versions.sort();
        if let Some(latest) = versions.pop() {
            return Some(latest);
        }
    }
    None
}
