// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a program in the cage can still do, tried with a shell in place of ffmpeg.

use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::Output;

use slimm_video_transcoder::cage::{Family, Limits, command, hides_files};

const MIB: u64 = 1024 * 1024;

struct Folder(PathBuf);

impl Folder {
    fn new(name: &str) -> Self {
        let folder = std::env::temp_dir().join(format!("cage-{name}-{}", std::process::id()));
        std::fs::create_dir_all(folder.join("own")).unwrap();
        Self(folder)
    }

    fn own(&self) -> PathBuf {
        self.0.join("own")
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        std::fs::remove_dir_all(&self.0).ok();
    }
}

/// Runs `script` in the cage, with 64 MiB of memory and files of up to 1 MiB.
async fn caged(folder: &Folder, script: &str) -> Output {
    // SAFETY: every test sets the same value before its first start.
    unsafe {
        std::env::set_var(
            "VIDEO_TRANSCODER_SELF",
            env!("CARGO_BIN_EXE_slimm-video-transcoder"),
        )
    };
    let limits = Limits {
        memory: 64 * MIB,
        file: MIB,
    };
    let mut command = command(Path::new("/usr/bin/bash"), &folder.own(), None, limits);
    let child = command.args(["-c", script]).spawn().unwrap();
    let _family = Family::of(&child);
    child.wait_with_output().await.unwrap()
}

/// Whether process `id` still does something.
fn is_alive(id: &str) -> bool {
    let about = std::fs::read_to_string(format!("/proc/{id}/stat")).unwrap_or_default();
    about
        .rsplit(") ")
        .next()
        .is_some_and(|it| !it.is_empty() && !it.starts_with('Z'))
}

#[tokio::test]
async fn nothing_it_started_outlives_it() {
    let folder = Folder::new("family");
    for start in ["sleep 60", "setsid sleep 60"] {
        let script = format!("{start} >/dev/null 2>&1 & echo $!");
        let done = caged(&folder, &script).await;
        let id = String::from_utf8(done.stdout).unwrap();
        for _ in 0..100 {
            if !is_alive(id.trim()) {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        assert!(!is_alive(id.trim()), "{start} goes on as {id}");
    }
}

#[tokio::test]
async fn it_works_in_its_own_folder() {
    let folder = Folder::new("own");
    let done = caged(&folder, "echo hello > made && cat made && nice").await;
    assert!(done.status.success(), "{done:?}");
    assert_eq!(done.stdout, b"hello\n19\n");
}

#[tokio::test]
async fn it_reaches_nobody() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let folder = Folder::new("network");
    let done = caged(&folder, &format!("echo hello > /dev/tcp/127.0.0.1/{port}")).await;
    assert!(!done.status.success());
    listener.set_nonblocking(true).unwrap();
    assert!(listener.accept().is_err(), "somebody came");
}

#[tokio::test]
async fn it_sees_no_other_file_and_no_other_program() {
    let folder = Folder::new("files");
    let other = folder.0.join("other");
    std::fs::write(&other, b"private").unwrap();
    for signal in ["kill -0 $PPID", "/usr/bin/kill -q 1 -s CONT $PPID"] {
        let signalled = caged(&folder, signal).await;
        assert!(!signalled.status.success(), "it may signal the transcoder");
    }
    let limited = caged(&folder, "prlimit --pid $PPID --nofile").await;
    assert!(!limited.status.success(), "it may limit the transcoder");
    let own = caged(&folder, "ulimit -n 64 && ulimit -n").await;
    assert_eq!(own.stdout, b"64\n");
    if !hides_files() {
        eprintln!("this kernel has no Landlock, so files are not looked at");
        return;
    }
    for script in [
        format!("cat {}", other.display()),
        format!("echo more >> {}", other.display()),
        format!("echo new > {}", folder.0.join("new").display()),
        "cat /proc/$PPID/environ".to_owned(),
        "ls /".to_owned(),
    ] {
        let done = caged(&folder, &script).await;
        assert!(!done.status.success(), "{script}: {done:?}");
        assert!(done.stdout.is_empty(), "{script}: {done:?}");
    }
    assert_eq!(std::fs::read(&other).unwrap(), b"private");
}

#[tokio::test]
async fn it_gets_no_more_memory_and_no_larger_file() {
    let folder = Folder::new("limits");
    let large = caged(&folder, "head -c 3000000 /dev/zero > large").await;
    assert!(!large.status.success());
    let made = std::fs::metadata(folder.own().join("large")).unwrap().len();
    assert_eq!(made, MIB);
    // tail keeps in memory whatever it may have to print.
    let much = caged(
        &folder,
        "head -c 300000000 /dev/zero | tail -c 200000000 | head -c 1",
    )
    .await;
    assert!(much.stdout.is_empty(), "{much:?}");
    let little = caged(
        &folder,
        "head -c 2000000 /dev/zero | tail -c 1000000 | wc -c",
    )
    .await;
    assert_eq!(little.stdout, b"1000000\n");
}

#[tokio::test]
async fn it_knows_nothing_of_the_helper() {
    let folder = Folder::new("environment");
    let done = caged(&folder, "echo \"[$VIDEO_TRANSCODER_SELF$HOME]\"").await;
    assert_eq!(done.stdout, b"[]\n");
}
