// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! SQLite maps the index of its write-ahead log (`-shm`) into memory. On btrfs every change of a mapped page takes new
//! room on the disk, and a process that gets none there is ended by the kernel. So the file is made in place first.

#[cfg(target_os = "linux")]
use std::io;
use std::path::Path;

/// Call before the first use of the log on each connection: the last one that closes deletes the file again.
#[cfg(target_os = "linux")]
pub(crate) fn keep_in_place(database: &Path) {
    if let Err(error) = make(database) {
        tracing::debug!(%error, "the index of the database log stays as the file system makes it");
    }
}

#[cfg(not(target_os = "linux"))]
pub(crate) fn keep_in_place(_: &Path) {}

/// By their paths alone: closing any handle of a database or its index drops the locks that SQLite has on it.
#[cfg(target_os = "linux")]
fn make(database: &Path) -> io::Result<()> {
    let with = |end: &str| {
        let mut path = database.as_os_str().to_owned();
        path.push(end);
        std::path::PathBuf::from(path)
    };
    let index = with("-shm");
    // Somebody uses it, or it was left by a crash and has the mark already.
    if index.exists() || !is_btrfs(database)? {
        return Ok(());
    }
    let new = with(&format!("-shm-{}", uuid::Uuid::now_v7()));
    let made = mark(&new, database).and_then(|()| std::fs::hard_link(&new, &index));
    std::fs::remove_file(&new)?;
    made
}

/// An empty file whose changes go where the bytes lie. Only an empty one can be told so.
#[cfg(target_os = "linux")]
fn mark(new: &Path, like: &Path) -> io::Result<()> {
    use std::os::fd::AsRawFd;
    const NO_COPY_ON_WRITE: libc::c_int = 0x0080_0000;

    let file = std::fs::File::create_new(new)?;
    file.set_permissions(std::fs::metadata(like)?.permissions())?;
    let mut flags: libc::c_int = 0;
    // SAFETY: an open file, and a number that lives for the call.
    if unsafe { libc::ioctl(file.as_raw_fd(), libc::FS_IOC_GETFLAGS, &raw mut flags) } != 0 {
        return Err(io::Error::last_os_error());
    }
    flags |= NO_COPY_ON_WRITE;
    // SAFETY: as above.
    if unsafe { libc::ioctl(file.as_raw_fd(), libc::FS_IOC_SETFLAGS, &raw const flags) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

#[cfg(target_os = "linux")]
fn is_btrfs(path: &Path) -> io::Result<bool> {
    use std::os::unix::ffi::OsStrExt;
    let path = std::ffi::CString::new(path.as_os_str().as_bytes())?;
    // SAFETY: all zeros is a valid value of this plain struct.
    let mut about: libc::statfs = unsafe { std::mem::zeroed() };
    // SAFETY: a path that ends with a zero, and a struct that lives for the call.
    if unsafe { libc::statfs(path.as_ptr(), &raw mut about) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(about.f_type as u32 == 0x9123_683e)
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;

    /// Needs a temporary folder on btrfs to say more than that nothing is left behind elsewhere.
    #[tokio::test]
    async fn the_index_is_in_place_each_time_a_database_is_opened() {
        let folder = std::env::temp_dir().join(format!("index-file-{}", uuid::Uuid::now_v7()));
        let config = crate::config::Config {
            database_path: folder.join("a.db").display().to_string(),
            ..crate::config::Config::default()
        };
        for _ in 0..2 {
            let pool = crate::db::connect(&config).await.unwrap();
            let index = folder.join("a.db-shm");
            let is_btrfs = is_btrfs(&index).unwrap();
            let listed = std::process::Command::new("lsattr").arg(&index).output();
            if let Some(listed) = listed.ok().filter(|it| is_btrfs && it.status.success()) {
                let listed = String::from_utf8(listed.stdout).unwrap();
                assert!(listed.split(' ').next().unwrap().contains('C'), "{listed}");
            }
            let files = std::fs::read_dir(&folder).unwrap();
            let names = files.map(|it| it.unwrap().file_name().into_string().unwrap());
            let more: Vec<_> = names.filter(|it| it.starts_with("a.db-shm-")).collect();
            assert!(more.is_empty(), "{more:?}");
            pool.close().await;
            assert!(
                !index.exists(),
                "SQLite deletes it with the last connection"
            );
        }
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
