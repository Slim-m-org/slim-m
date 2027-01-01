// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pictures of people and of posts, fetched beside the messages: files can take hours longer, and
//! a history without faces looks like a copy that went wrong.

use std::collections::HashSet;
use std::time::Duration;

use slimm_discord_reader::ReadError;
use tokio::sync::{Notify, watch};

use super::job::{Job, Stop};
use super::people::{self, AT_ONCE, PICTURE_MAX, picture, whole};
use super::post_pictures;

/// Between two looks for people and posts that messages brought along.
const LOOK_EVERY: Duration = Duration::from_secs(30);
/// Fetched at once while messages and files come as well.
const FEW: usize = 3;

pub(super) enum Picture {
    /// In the size profile pictures have here.
    Here(Vec<u8>),
    Missing,
    /// Discord asks to wait so long before the next one.
    Later(Duration),
}

/// One look for every picture that is not here yet.
#[derive(Default)]
pub(super) struct Look {
    /// After the last message. Only then a picture is waited for, and one that does not come is told.
    pub is_last: bool,
    /// What gave no picture before is not asked for in every look, but once more in the last.
    missing: HashSet<String>,
}

impl Look {
    pub fn at_once(&self) -> usize {
        if self.is_last { AT_ONCE } else { FEW }
    }

    pub fn wants(&self, path: &str) -> bool {
        self.is_last || !self.missing.contains(path)
    }

    /// A picture did not come. Whether that is one for the report.
    pub fn did_not_come(&mut self, path: String) -> bool {
        if !self.is_last {
            self.missing.insert(path);
        }
        self.is_last
    }
}

/// Fetches until `all_read` says that no more people and posts will come, and none is left.
pub(super) async fn copy(job: &Job, mut all_read: watch::Receiver<bool>) -> Result<(), Stop> {
    let mut look = Look::default();
    loop {
        look.is_last = *all_read.borrow();
        let mut refused = None;
        if job.options.avatars {
            refused = people::avatars(job, &mut look).await?;
        }
        if refused.is_none() && (job.options.avatars || look.is_last) {
            refused = post_pictures::copy(job, &mut look).await?;
        }
        if look.is_last {
            return Ok(());
        }
        let rest = LOOK_EVERY.max(refused.unwrap_or_default());
        if let Ok(ended) = tokio::time::timeout(rest, all_read.wait_for(|all| *all)).await {
            ended.map_err(anyhow::Error::from)?;
        }
    }
}

/// [`copy`] for a sync, which has no last message: looks when told of somebody new, and now and
/// then for whoever has another picture.
pub(super) async fn keep_up(job: &Job, news: &Notify) -> Result<(), Stop> {
    let mut look = Look::default();
    loop {
        let mut refused = None;
        if job.options.avatars {
            refused = people::avatars(job, &mut look).await?;
        }
        if refused.is_none() {
            refused = post_pictures::copy(job, &mut look).await?;
        }
        match refused {
            Some(wait) => tokio::time::sleep(wait).await,
            None => {
                tokio::time::timeout(LOOK_EVERY, news.notified()).await.ok();
            }
        }
    }
}

/// A profile picture by its path in the file store.
pub(super) async fn fitted(job: &Job, path: &str, is_patient: bool) -> Result<Picture, Stop> {
    let bytes = match is_patient {
        true => picture(job, path, PICTURE_MAX).await?,
        false => match job.source.picture(path.to_owned()).await {
            Err(ReadError::Busy(wait)) => return Ok(Picture::Later(wait)),
            answer => whole(answer, PICTURE_MAX).await?,
        },
    };
    let Ok(bytes) = bytes else {
        return Ok(Picture::Missing);
    };
    let fitted = crate::media::fit_profile_image(bytes, crate::media::AVATAR_SIDE).await;
    Ok(fitted.map_or(Picture::Missing, Picture::Here))
}

#[cfg(test)]
mod tests {
    use super::Look;

    #[test]
    fn what_did_not_come_is_asked_for_once_more_and_told_only_then() {
        let mut look = Look::default();
        assert!(look.wants("a"));
        assert!(!look.did_not_come("a".to_owned()));
        assert!(!look.wants("a") && look.wants("b"));
        look.is_last = true;
        assert!(look.wants("a") && look.did_not_come("a".to_owned()));
    }
}
