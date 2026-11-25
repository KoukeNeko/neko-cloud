fn main() {
    // Copies the Windows App SDK runtime next to the exe, so users need no separate installer.
    windows_reactor_setup::as_self_contained();
}
