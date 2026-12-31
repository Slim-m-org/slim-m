// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server's banner as the Space's: taken by a copy that takes name and picture, or once
//! after an update from what an older copy kept. It never replaces a banner that is there, and
//! one that was taken and removed does not come back. The file store asks for no token.

use std::time::Duration;

use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound_space::Guild;
use slimm_discord_reader::{FileStream, Files, ReadError};

use super::emoji::ONE_PICTURE;
use super::job::{Job, Stop};
use crate::hub::Event;
use crate::sleep::work;
use crate::state::AppState;
use crate::store::discord_import::Origin;
use crate::store::now_ms;

/// The smallest size the file store offers that is not below `BANNER_SIDE`.
const SIZE: u32 = 2048;
const MOST_BYTES: usize = 8 * 1024 * 1024;
/// Between the tries after a start.
const WAITS: [Duration; 4] = [
    Duration::from_secs(60),
    Duration::from_secs(10 * 60),
    Duration::from_secs(60 * 60),
    Duration::from_secs(6 * 60 * 60),
];
/// In all, however often the server restarts.
const TRIES: u32 = WAITS.len() as u32 + 1;

/// What became of the question, kept with the server it was asked about.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub(crate) enum Mark {
    /// It is the Space's banner while that is still the one of this moment.
    Taken {
        at: i64,
    },
    /// The Space had one of its own.
    Kept,
    /// Discord's server had none.
    Missing,
    Trying {
        tries: u32,
    },
    GaveUp,
}

fn path(guild: Snowflake, hash: &str) -> String {
    format!("banners/{guild}/{hash}.png?size={SIZE}")
}

/// Part of a copy that takes name and picture.
pub(super) async fn copy(job: &Job, guild: &Guild) -> Result<(), Stop> {
    if job.origin != Origin::Discord || !may_take(&job.state, job.guild).await? {
        return Ok(());
    }
    if has_banner(&job.state).await? {
        return Ok(mark(&job.state, job.guild, Mark::Kept).await?);
    }
    let Some(hash) = &guild.banner else {
        return Ok(mark(&job.state, job.guild, Mark::Missing).await?);
    };
    let asked = job.patiently(|| job.source.picture(path(job.guild, hash)));
    let fetched = match asked.await {
        Ok(stream) => fitted(stream).await,
        Err(err @ (ReadError::Ended(_) | ReadError::Token)) => return Err(err.into()),
        Err(err) => Err(err.to_string()),
    };
    match fetched {
        Ok(bytes) => place(&job.state, job.guild, bytes).await?,
        Err(why) => {
            let why = format!("the banner was not copied: {why}");
            job.note("picture", "server", &why).await?;
        }
    }
    Ok(())
}

/// The first server whose name and picture were taken is the only one asked, and it is asked again
/// only while the answer was not a picture or a person's own.
async fn may_take(state: &AppState, guild: Snowflake) -> anyhow::Result<bool> {
    let first = state.store.first_discord_identity().await?;
    if first.is_some_and(|(first, _)| first != guild) {
        return Ok(false);
    }
    Ok(match state.store.discord_banner_mark().await? {
        None => true,
        Some((of, found)) => of == guild && !matches!(found, Mark::Taken { .. } | Mark::Kept),
    })
}

/// For a Space copied before banners were: true when it should be tried again later.
pub async fn copy_missing_banner(state: &AppState) -> bool {
    match missing(state).await {
        Ok(again) => again,
        Err(err) => {
            tracing::warn!(error = %err, "the banner of a copied server could not be looked for");
            true
        }
    }
}

async fn missing(state: &AppState) -> anyhow::Result<bool> {
    if is_being_removed(state).await? {
        return Ok(true);
    }
    let Some((guild, hash)) = state.store.first_discord_identity().await? else {
        return Ok(false);
    };
    let tried = match state.store.discord_banner_mark().await? {
        None => 0,
        Some((of, Mark::Trying { tries })) if of == guild => tries,
        Some(_) => return Ok(false),
    };
    if has_banner(state).await? {
        mark(state, guild, Mark::Kept).await?;
        return Ok(false);
    }
    let Some(hash) = hash else {
        mark(state, guild, Mark::Missing).await?;
        return Ok(false);
    };
    if tried >= TRIES {
        mark(state, guild, Mark::GaveUp).await?;
        return Ok(false);
    }
    // Written before the file is asked for, so that a process that dies here has used a try.
    mark(state, guild, Mark::Trying { tries: tried + 1 }).await?;
    let path = path(guild, &hash);
    let fetched = tokio::time::timeout(ONE_PICTURE, fetch(state, &path));
    match fetched.await.unwrap_or(Err("it took too long".to_owned())) {
        Ok(bytes) => {
            place(state, guild, bytes).await?;
            Ok(false)
        }
        Err(why) => {
            tracing::warn!(why, "the banner of a copied server was not fetched");
            if tried + 1 < TRIES {
                return Ok(true);
            }
            mark(state, guild, Mark::GaveUp).await?;
            Ok(false)
        }
    }
}

async fn is_being_removed(state: &AppState) -> anyhow::Result<bool> {
    let removal = state.store.discord_removal().await?;
    Ok(removal.is_some_and(|removal| removal.finished_at.is_none()))
}

async fn fetch(state: &AppState, path: &str) -> Result<Vec<u8>, String> {
    let config = state.discord_imports.reader_config();
    let files = Files::new(&config.file_origins).map_err(|err| err.to_string())?;
    let address = format!("{}/{path}", config.cdn.trim_end_matches('/'));
    let stream = files.open(&address).await.map_err(|err| err.to_string())?;
    fitted(stream).await
}

async fn whole(stream: FileStream) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::new();
    let mut parts = stream.bytes;
    while let Some(part) = parts.next().await {
        bytes.extend(part.map_err(|err| err.to_string())?);
        if bytes.len() > MOST_BYTES {
            return Err("the picture is too large".to_owned());
        }
    }
    Ok(bytes)
}

/// A still picture in the size banners have here, or why there is none.
async fn fitted(stream: FileStream) -> Result<Vec<u8>, String> {
    let read = tokio::time::timeout(ONE_PICTURE, whole(stream)).await;
    let bytes = read.unwrap_or(Err("it took too long".to_owned()))?;
    let side = crate::media::MAX_PROFILE_IMAGE_SIDE;
    if crate::media::check_image(&bytes, crate::media::Motion::StillOnly, side).is_err() {
        return Err("it is no picture this server can read".to_owned());
    }
    crate::media::fit_profile_image(bytes, crate::media::BANNER_SIDE)
        .await
        .map_err(|err| format!("it could not be compressed: {err:?}"))
}

async fn has_banner(state: &AppState) -> anyhow::Result<bool> {
    Ok(state
        .store
        .space_landing()
        .await?
        .banner_updated_at
        .is_some())
}

async fn place(state: &AppState, guild: Snowflake, bytes: Vec<u8>) -> anyhow::Result<()> {
    // An admin's upload holds the same guard, so theirs is seen here or comes after.
    let _guard = state.media.profile_guard().await;
    // The server may have been taken out again since its banner was asked for.
    if is_being_removed(state).await? || !state.store.is_discord_server_here(guild).await? {
        return Ok(());
    }
    if has_banner(state).await? {
        // A copy and the look after a start may both get here; the second changes nothing.
        let found = state.store.discord_banner_mark().await?;
        if !matches!(found, Some((_, Mark::Taken { .. }))) {
            mark(state, guild, Mark::Kept).await?;
        }
        return Ok(());
    }
    state.media.write_space_banner(bytes).await?;
    let at = now_ms();
    state.store.set_space_banner(Some(at)).await?;
    mark(state, guild, Mark::Taken { at }).await?;
    state.hub.publish(Event::SpaceSettingsChanged);
    Ok(())
}

/// Takes the banner of a server that is being removed out as well, unless somebody here chose
/// another since. Whoever calls tells everybody.
pub(super) async fn take_out(state: &AppState, guild: i64) -> anyhow::Result<()> {
    let _guard = state.media.profile_guard().await;
    let Some((of, Mark::Taken { at })) = state.store.discord_banner_mark().await? else {
        return Ok(());
    };
    let shown = state.store.space_landing().await?.banner_updated_at;
    if of.0 as i64 != guild || shown != Some(at) {
        return Ok(());
    }
    state.store.set_space_banner(None).await?;
    if let Err(err) = state.media.delete_space_banner().await {
        tracing::warn!(error = %err, "failed to delete the file of a banner that is taken out");
    }
    Ok(())
}

async fn mark(state: &AppState, guild: Snowflake, found: Mark) -> anyhow::Result<()> {
    state.store.set_discord_banner_mark(guild, found).await
}

/// After a look that did not get it. A server that falls asleep meanwhile looks at its next start.
pub(super) fn try_again(state: AppState) {
    crate::blocking::detached(async move {
        for wait in WAITS {
            tokio::time::sleep(wait).await;
            let once = state.clone();
            let look = work::spawn("start_up", async move {
                let _one_at_a_time = once.discord_imports.0.mending.lock().await;
                copy_missing_banner(&once).await
            });
            if !matches!(look.await, Ok(true)) {
                return;
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn a_picture_that_never_ends_is_not_waited_for() {
        let stream = FileStream {
            kind: None,
            length: None,
            bytes: futures_util::stream::pending().boxed(),
        };
        assert_eq!(fitted(stream).await, Err("it took too long".to_owned()));
    }
}
