// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Landlock: the files a caged program sees. A kernel without it (before 5.13) leaves the
//! container's read-only root and the forbidden system calls.

use std::fs::File;
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;

const EXECUTE: u64 = 1;
const WRITE_FILE: u64 = 1 << 1;
const READ_FILE: u64 = 1 << 2;
const READ_DIR: u64 = 1 << 3;
const MAKE_REG: u64 = 1 << 8;
const TRUNCATE: u64 = 1 << 14;
const IOCTL_DEV: u64 = 1 << 15;
/// Only these can be given for something that is no folder.
const OF_A_FILE: u64 = EXECUTE | WRITE_FILE | READ_FILE | TRUNCATE | IOCTL_DEV;

const READ: u64 = READ_FILE | READ_DIR;
const LOOK_AT_VERSION: u32 = 1;
const PATH_BENEATH: u32 = 1;
/// TCP, and since version 6 the abstract sockets and signals of others.
const NETWORK: u64 = 0b11;
const OTHERS: u64 = 0b11;

#[repr(C)]
struct Ruleset {
    files: u64,
    network: u64,
    scoped: u64,
}

#[repr(C, packed)]
struct Beneath {
    allowed: u64,
    parent: i32,
}

pub(super) fn version() -> i64 {
    // SAFETY: asks for the version alone, which takes no attributes.
    let version = unsafe {
        libc::syscall(
            libc::SYS_landlock_create_ruleset,
            std::ptr::null::<Ruleset>(),
            0_usize,
            LOOK_AT_VERSION,
        )
    };
    version.max(0)
}

/// Every kind of access a kernel of `version` can refuse.
fn handled(version: i64) -> u64 {
    let bits = match version {
        1 => 13,
        2 => 14,
        3 | 4 => 15,
        _ => 16,
    };
    (1 << bits) - 1
}

/// Leaves the programs, `dir` and `device`.
pub(super) fn keep_to(dir: &Path, device: Option<&Path>) -> io::Result<()> {
    let version = version();
    if version == 0 {
        return Ok(());
    }
    let handled = handled(version);
    let ruleset = Ruleset {
        files: handled,
        network: if version >= 4 { NETWORK } else { 0 },
        scoped: if version >= 6 { OTHERS } else { 0 },
    };
    let size = match version {
        ..4 => 8,
        4 | 5 => 16,
        _ => 24_usize,
    };
    // SAFETY: the struct outlives the call, and `size` is what this version knows of it.
    let made = unsafe {
        libc::syscall(
            libc::SYS_landlock_create_ruleset,
            &raw const ruleset,
            size,
            0,
        )
    };
    let made = i32::try_from(made).unwrap_or(-1);
    if made < 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: the call just made it, and nobody else has it.
    let rules = unsafe { OwnedFd::from_raw_fd(made) };
    let allow = |path: &Path, allowed: u64| allow(&rules, path, allowed & handled);
    for programs in ["/usr", "/lib", "/lib64", "/etc"] {
        allow(Path::new(programs), READ | EXECUTE)?;
    }
    for quiet in ["/dev/null", "/dev/zero", "/dev/urandom"] {
        allow(Path::new(quiet), READ_FILE | WRITE_FILE)?;
    }
    allow(dir, READ | WRITE_FILE | MAKE_REG | TRUNCATE)?;
    if let Some(device) = device {
        allow(device, READ_FILE | WRITE_FILE | IOCTL_DEV)?;
        // The driver asks here which graphics it is.
        allow(Path::new("/sys"), READ)?;
        allow(Path::new("/dev/dri"), READ_DIR)?;
    }
    // SAFETY: a file descriptor that is open.
    match unsafe { libc::syscall(libc::SYS_landlock_restrict_self, rules.as_raw_fd(), 0) } {
        0 => Ok(()),
        _ => Err(io::Error::last_os_error()),
    }
}

/// What does not exist needs no rule.
fn allow(rules: &OwnedFd, path: &Path, allowed: u64) -> io::Result<()> {
    let mut options = File::options();
    let opened = options.read(true).custom_flags(libc::O_PATH).open(path);
    let parent = match opened {
        Ok(parent) => parent,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(err) => return Err(err),
    };
    let allowed = match parent.metadata()?.is_dir() {
        true => allowed,
        false => allowed & OF_A_FILE,
    };
    let beneath = Beneath {
        allowed,
        parent: parent.as_raw_fd(),
    };
    // SAFETY: the struct and both file descriptors outlive the call.
    let added = unsafe {
        libc::syscall(
            libc::SYS_landlock_add_rule,
            rules.as_raw_fd(),
            PATH_BENEATH,
            &raw const beneath,
            0,
        )
    };
    match added {
        0 => Ok(()),
        _ => Err(io::Error::last_os_error()),
    }
}
