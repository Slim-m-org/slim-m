// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether a process still holds SQLite's locks on a database file (decision 0157).

use std::os::unix::fs::MetadataExt;
use std::path::Path;

/// Whether the process `pid` holds a lock on `path`, as the kernel tells it. Its list can leave a
/// lock out while others come and go, but never invents one, so it is read until the lock shows.
pub fn is_locked_by(pid: u32, path: &Path) -> bool {
    (0..50).any(|turn| {
        std::thread::sleep(std::time::Duration::from_millis(turn));
        is_listed(pid, path)
    })
}

fn is_listed(pid: u32, path: &Path) -> bool {
    let inode = std::fs::metadata(path).unwrap().ino().to_string();
    let locks = std::fs::read_to_string("/proc/locks").unwrap();
    let pid = pid.to_string();
    locks.lines().any(|line| {
        let fields: Vec<&str> = line.split_whitespace().collect();
        let file = fields.iter().find(|field| field.matches(':').count() == 2);
        fields.contains(&pid.as_str())
            && file.is_some_and(|file| file.rsplit(':').next() == Some(inode.as_str()))
    })
}
