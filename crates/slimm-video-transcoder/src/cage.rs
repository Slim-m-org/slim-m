// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an ffmpeg may do. It reads strangers' files, so each gets a process of its own that has no
//! network, sees nothing but the programs and its one folder, and ends with its file.
//!
//! The transcoder starts itself again as `cage`, which gives up what it may do and then becomes ffmpeg.
//! None of this needs a privilege, so the container has none.

use std::ffi::OsString;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::Stdio;
use std::{fs, io};

use anyhow::{Context, bail};
use tokio::process::{Child, Command};

mod files;
mod syscalls;

/// The first argument of a start that ends as another program.
pub const WORD: &str = "cage";
const NONE: &str = "-";

/// The walls around one run.
#[derive(Debug, Clone, Copy)]
pub struct Limits {
    /// Bytes of memory it may ask for.
    pub memory: u64,
    /// The largest file it may write.
    pub file: u64,
}

/// `program`, to be run in the cage with `dir` as the only folder it may write to.
pub fn command(program: &Path, dir: &Path, device: Option<&Path>, limits: Limits) -> Command {
    let own = std::env::var_os("VIDEO_TRANSCODER_SELF").map(Into::into);
    let own = own.unwrap_or_else(|| "/proc/self/exe".into());
    let mut command = Command::new::<std::path::PathBuf>(own);
    command
        .arg(WORD)
        .args([limits.memory.to_string(), limits.file.to_string()])
        .arg(dir)
        .arg(device.unwrap_or(Path::new(NONE)))
        .arg(program)
        .env_clear()
        .current_dir(dir)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .process_group(0)
        .kill_on_drop(true);
    command
}

/// Whatever a caged program started, which ends when this goes. It cannot leave its group.
pub struct Family(Option<i32>);

impl Family {
    pub fn of(child: &Child) -> Self {
        Self(child.id().and_then(|id| i32::try_from(id).ok()))
    }
}

impl Drop for Family {
    fn drop(&mut self) {
        if let Some(group) = self.0 {
            // SAFETY: plain numbers; the group is the one `command` made.
            unsafe { libc::kill(-group, libc::SIGKILL) };
        }
    }
}

/// Keeps the transcoder's own memory and environment, where the secret is, from a child of the same user.
pub fn hide_from_children() {
    // SAFETY: plain numbers, and it only takes a right away.
    unsafe { libc::prctl(libc::PR_SET_DUMPABLE, 0, 0, 0, 0) };
}

/// `what` is one of `RLIMIT_*`, whose type is not the same in every libc.
#[allow(clippy::unnecessary_cast)]
fn limit(what: i64, most: u64) -> io::Result<()> {
    let limit = libc::rlimit {
        rlim_cur: most,
        rlim_max: most,
    };
    // SAFETY: the struct lives until the call returns.
    match unsafe { libc::setrlimit(what as _, &raw const limit) } {
        0 => Ok(()),
        _ => Err(io::Error::last_os_error()),
    }
}

/// Gives everything up and becomes the program. Returns only when that failed.
pub fn enter(mut args: impl Iterator<Item = OsString>) -> anyhow::Result<()> {
    let mut next = || args.next().context("an argument is missing");
    let number = |arg: OsString| arg.to_str().and_then(|it| it.parse::<u64>().ok());
    let (memory, file) = (number(next()?), number(next()?));
    let (Some(memory), Some(file)) = (memory, file) else {
        bail!("a limit is no number");
    };
    let (dir, device, program) = (next()?, next()?, next()?);
    let device = (device != NONE).then_some(device);

    limit(libc::RLIMIT_DATA as i64, memory).context("memory")?;
    limit(libc::RLIMIT_FSIZE as i64, file).context("file size")?;
    // SAFETY: plain numbers. Everybody else comes first, and a file past its limit is an error, not a signal.
    unsafe {
        libc::setpriority(libc::PRIO_PROCESS, 0, 19);
        libc::signal(libc::SIGXFSZ, libc::SIG_IGN);
    }
    // When the container runs out of memory, this goes and the transcoder stays.
    fs::write("/proc/self/oom_score_adj", "1000").ok();
    // SAFETY: plain numbers.
    if unsafe { libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) } != 0 {
        return Err(io::Error::last_os_error()).context("no new privileges");
    }
    files::keep_to(Path::new(&dir), device.as_deref().map(Path::new)).context("files")?;
    syscalls::forbid().context("system calls")?;
    Err(std::process::Command::new(&program).args(args).exec()).context("the program")
}

/// Whether this kernel keeps a caged program to its own files.
pub fn hides_files() -> bool {
    files::version() > 0
}
