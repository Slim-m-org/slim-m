// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Keeps the server's memory, with its messages and keys, out of crash dumps on the host
//! (docs/OPERATING.md, Crash dumps).

/// Set to `on` to leave the process as the host started it, for a debugger or a profiler.
const SWITCH: &str = "SLIMM_CRASH_DUMPS";

/// Whether the operator asked to keep crash dumps.
pub fn allowed() -> bool {
    std::env::var(SWITCH).is_ok_and(|value| value == "on")
}

/// Turns crash dumps off for this process and, through the core limit, for what it starts.
pub fn refuse_unless_asked() -> std::io::Result<()> {
    if allowed() {
        return Ok(());
    }
    refuse()
}

#[cfg(unix)]
fn refuse() -> std::io::Result<()> {
    let mut limit = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    // SAFETY: `limit` is a valid rlimit that outlives the call.
    if unsafe { libc::getrlimit(libc::RLIMIT_CORE, &mut limit) } != 0 {
        return Err(std::io::Error::last_os_error());
    }
    // Linux ignores 0 when core_pattern is a pipe to a collector, and takes 1 as "do not dump".
    limit.rlim_max = limit.rlim_max.min(1);
    limit.rlim_cur = limit.rlim_max;
    // SAFETY: `limit` is a valid rlimit that outlives the call.
    if unsafe { libc::setrlimit(libc::RLIMIT_CORE, &limit) } != 0 {
        return Err(std::io::Error::last_os_error());
    }
    not_dumpable()
}

#[cfg(not(unix))]
fn refuse() -> std::io::Result<()> {
    Ok(())
}

#[cfg(target_os = "linux")]
fn not_dumpable() -> std::io::Result<()> {
    // SAFETY: PR_SET_DUMPABLE takes integers only.
    if unsafe { libc::prctl(libc::PR_SET_DUMPABLE, 0, 0, 0, 0) } != 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}

#[cfg(all(unix, not(target_os = "linux")))]
fn not_dumpable() -> std::io::Result<()> {
    Ok(())
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use std::process::Command;

    const PROBE: &str = "SLIMM_TEST_CRASH_DUMPS_PROBE";

    /// What the server reads about itself, and the binary it starts again for PDF text.
    fn assert_still_reads_itself() {
        for path in [
            "/proc/self/status",
            "/proc/self/cgroup",
            "/proc/net/route",
            "/proc/meminfo",
        ] {
            std::fs::read_to_string(path).unwrap_or_else(|err| panic!("{path}: {err}"));
        }
        let again = Command::new("/proc/self/exe").arg("--list").output();
        assert!(again.unwrap().status.success());
    }

    fn probe() {
        super::refuse_unless_asked().unwrap();
        // SAFETY: PR_GET_DUMPABLE takes no arguments.
        assert_eq!(unsafe { libc::prctl(libc::PR_GET_DUMPABLE) }, 0);
        let mut limit = libc::rlimit {
            rlim_cur: 9,
            rlim_max: 9,
        };
        // SAFETY: `limit` is a valid rlimit that outlives the call.
        assert_eq!(unsafe { libc::getrlimit(libc::RLIMIT_CORE, &mut limit) }, 0);
        assert!(limit.rlim_cur <= 1 && limit.rlim_max <= 1);
        assert_still_reads_itself();
    }

    /// In a child, since neither setting can be undone for the test runner.
    #[test]
    fn a_process_that_refused_dumps_still_does_its_work() {
        if std::env::var_os(PROBE).is_some() {
            return probe();
        }
        let output = Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "crash_dumps::tests::a_process_that_refused_dumps_still_does_its_work",
                "--nocapture",
            ])
            .env(PROBE, "1")
            .env_remove(super::SWITCH)
            .output()
            .unwrap();
        let text = String::from_utf8_lossy(&output.stdout);
        assert!(output.status.success(), "{text}");
        assert!(text.contains("1 passed"), "{text}");
    }
}
