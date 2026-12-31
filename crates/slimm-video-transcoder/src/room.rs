// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether this container has the memory and the place for one video.

use std::ffi::CString;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::{fs, io, mem};

const MIB: u64 = 1024 * 1024;
/// What the transcoder itself and an ffmpeg need for any video.
const ALWAYS: u64 = 120 * MIB;
/// Measured: 0.5 GB for 1920 x 1080 and 1.7 GB for 3840 x 2160.
const BYTES_PER_PIXEL: u64 = 200;
/// Free space that is never counted on.
const SPARE_PLACE: u64 = 16 * MIB;

/// What making a video of so many pixels smaller takes.
pub fn needs(pixels: u64) -> u64 {
    ALWAYS + pixels * BYTES_PER_PIXEL
}

/// The memory this container may use, or the machine has.
pub fn memory() -> u64 {
    let limit = fs::read_to_string("/sys/fs/cgroup/memory.max").ok();
    let limit = limit.and_then(|it| it.trim().parse::<u64>().ok());
    limit.unwrap_or(u64::MAX).min(machine_memory())
}

fn machine_memory() -> u64 {
    let info = fs::read_to_string("/proc/meminfo").unwrap_or_default();
    let line = info.lines().find_map(|it| it.strip_prefix("MemTotal:"));
    let kib = line.and_then(|it| it.trim().trim_end_matches(" kB").parse::<u64>().ok());
    kib.map_or(u64::MAX, |kib| kib * 1024)
}

/// Whether the video and what is made of it have a place in `work`.
pub fn has_place(work: &Path, size: u64) -> io::Result<bool> {
    let place = place(work)?;
    Ok(size + crate::rules::most_bytes(size) + SPARE_PLACE <= place.free)
}

/// Whether there is the memory for it, files in memory included.
pub fn has_memory(work: &Path, size: u64, pixels: u64) -> io::Result<bool> {
    let files = match place(work)?.is_memory {
        true => size + crate::rules::most_bytes(size),
        false => 0,
    };
    Ok(needs(pixels) + files <= memory())
}

struct Place {
    free: u64,
    is_memory: bool,
}

fn place(work: &Path) -> io::Result<Place> {
    let path = CString::new(work.as_os_str().as_bytes())?;
    // SAFETY: an all-zero statfs is valid, and both pointers outlive the call.
    let (done, about) = unsafe {
        let mut about: libc::statfs = mem::zeroed();
        (libc::statfs(path.as_ptr(), &raw mut about), about)
    };
    if done != 0 {
        return Err(io::Error::last_os_error());
    }
    #[allow(
        clippy::unnecessary_cast,
        reason = "the types differ between processors"
    )]
    Ok(Place {
        free: about.f_bavail as u64 * about.f_bsize as u64,
        is_memory: about.f_type as i64 == libc::TMPFS_MAGIC as i64,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_measured_sizes_fit_the_limits_they_were_measured_at() {
        let gib = 1024 * MIB;
        assert!(needs(1920 * 1080) < gib / 2 + 60 * MIB);
        assert!((gib..2 * gib).contains(&needs(3840 * 2160)));
    }

    #[test]
    fn a_folder_has_room_for_little_and_not_for_everything() {
        let here = std::env::temp_dir();
        assert!(has_place(&here, 1).unwrap());
        assert!(!has_place(&here, 1 << 50).unwrap());
        assert!(!has_memory(&here, 0, 1 << 40).unwrap());
    }
}
