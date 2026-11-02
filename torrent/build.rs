// On Windows the helper carries Watcher's name and icon, so Task Manager and any system prompt
// say "Watcher" instead of a bare file name.
fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let mut resources = winresource::WindowsResource::new();
    resources
        .set_icon("../windows/runner/resources/app_icon.ico")
        .set("FileDescription", "Watcher")
        .set("ProductName", "Watcher")
        .set("CompanyName", "dev.abhiman")
        .set("InternalName", "watcher-torrent")
        .set("OriginalFilename", "watcher-torrent.exe");
    resources.compile().expect("Windows resources for the torrent helper");
}
