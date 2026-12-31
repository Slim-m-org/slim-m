// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One video at a time, in a folder that goes with it.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::{fs, io};

use tokio::sync::{OwnedSemaphorePermit, Semaphore};

/// The names in the folder: what came, and what is made of it.
pub const IN: &str = "in";
pub const OUT: &str = "out";

pub struct Desk {
    work: PathBuf,
    turn: Arc<Semaphore>,
    count: AtomicU64,
}

/// The one video being worked on. Its folder goes when this does, whichever way it ends.
pub struct Job {
    dir: PathBuf,
    _turn: OwnedSemaphorePermit,
}

impl Desk {
    /// Clears away what a stop in the middle left in `work`.
    pub fn new(work: &Path) -> io::Result<Self> {
        for left in fs::read_dir(work)? {
            let left = left?.path();
            if left.is_dir() {
                fs::remove_dir_all(left)?;
            }
        }
        Ok(Self {
            work: work.to_owned(),
            turn: Arc::new(Semaphore::new(1)),
            count: AtomicU64::new(0),
        })
    }

    /// `None` while another video is worked on.
    pub fn begin(&self) -> io::Result<Option<Job>> {
        let Ok(turn) = self.turn.clone().try_acquire_owned() else {
            return Ok(None);
        };
        let number = self.count.fetch_add(1, Ordering::Relaxed);
        let dir = self.work.join(format!("job-{number}"));
        fs::create_dir(&dir)?;
        Ok(Some(Job { dir, _turn: turn }))
    }
}

impl Job {
    pub fn dir(&self) -> &Path {
        &self.dir
    }
}

impl Drop for Job {
    fn drop(&mut self) {
        if let Err(err) = fs::remove_dir_all(&self.dir) {
            tracing::error!(error = %err, "a video's folder could not be removed");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_at_a_time_and_nothing_stays() {
        let work =
            std::env::temp_dir().join(format!("video-transcoder-desk-{}", std::process::id()));
        fs::create_dir_all(work.join("job-left")).unwrap();
        let desk = Desk::new(&work).unwrap();
        assert!(!work.join("job-left").exists(), "left by a stop");
        let job = desk.begin().unwrap().unwrap();
        fs::write(job.dir().join(IN), b"video").unwrap();
        assert!(desk.begin().unwrap().is_none(), "busy");
        drop(job);
        assert_eq!(fs::read_dir(&work).unwrap().count(), 0);
        assert!(desk.begin().unwrap().is_some());
        fs::remove_dir_all(&work).unwrap();
    }
}
