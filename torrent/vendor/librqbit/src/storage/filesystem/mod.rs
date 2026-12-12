mod fs;
mod opened_file;
mod sparse;

// Changed for Watcher: name_stays_inside is public, for the helper to check a torrent before adding it.
pub use fs::{FilesystemStorage, FilesystemStorageFactory, name_stays_inside};
pub use opened_file::OurFileExt;
