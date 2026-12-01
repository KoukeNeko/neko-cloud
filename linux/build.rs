fn main() {
    // Icons Adwaita lacks (heart, lyrics, waveform…) and the app icon, embedded in the binary.
    glib_build_tools::compile_resources(
        &["data"],
        "data/resources.gresource.xml",
        "neko.gresource",
    );
}
