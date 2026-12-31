// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The pictures posts through webhooks were shown with. Discord keeps them only as long as the
//! server there exists, so each different one is fetched once and kept here.

use std::time::Duration;

use futures_util::StreamExt;
use uuid::Uuid;

use super::job::{Job, Stop, tally};
use super::map::PICTURES;
use super::people::NOT_FETCHED;
use super::pictures::{Look, Picture, fitted};
use crate::http::OwnPicture;
use crate::store::discord_import::Note;

/// Where Discord has all its pictures; the rest is what a source is asked for.
const HOST: &str = "https://cdn.discordapp.com/";
/// A bridge can give every person a picture of their own. The ones used most come first.
const MOST: i64 = 20_000;
/// Before all messages are here nobody knows which are used most, so room is kept for those.
const MOST_AT_FIRST: i64 = MOST / 2;

/// Fetches what is not here yet, unless no pictures are wanted, and has the posts name what is.
/// When Discord refuses, for how long it does.
pub(super) async fn copy(job: &Job, look: &mut Look) -> Result<Option<Duration>, Stop> {
    let store = &job.state.store;
    let mut new = Vec::new();
    let mut refused = None;
    let mut is_new = false;
    for address in store.post_pictures_elsewhere(PICTURES).await? {
        // The sweep must not take a picture away while a post is about to name it again.
        let _guard = job.state.media.profile_guard().await;
        match store.kept_post_picture(&address).await? {
            Some(name) => store.name_post_picture(&address, &name).await?,
            None if path_of(&address).is_some_and(|path| look.wants(path)) => new.push(address),
            None => {}
        }
    }
    if !job.options.avatars {
        return Ok(None);
    }
    let most = if look.is_last { MOST } else { MOST_AT_FIRST };
    let room = (most - store.count_post_pictures().await?).max(0) as usize;
    let left = new.len().saturating_sub(room);
    new.truncate(room);
    let is_patient = look.is_last;
    let mut fetched = futures_util::stream::iter(new)
        .map(|address| async move {
            let picture = fitted(job, path_of(&address).unwrap_or_default(), is_patient).await;
            (address, picture)
        })
        .buffer_unordered(look.at_once());
    while let Some((address, picture)) = fetched.next().await {
        match picture? {
            Picture::Here(bytes) => {
                keep(job, &address, bytes).await?;
                is_new = true;
            }
            Picture::Missing => {
                let path = path_of(&address).unwrap_or_default().to_owned();
                if look.did_not_come(path) {
                    job.tally("avatars", "avatars", NOT_FETCHED).await?;
                }
            }
            Picture::Later(wait) => {
                refused = Some(wait);
                break;
            }
        }
    }
    if is_new {
        job.state.hub.imported_pictures_changed();
    }
    if refused.is_none() && left > 0 && look.is_last {
        let what = "pictures of posts that stay at Discord, because there are too many";
        let note = Note {
            count: left as i64,
            ..tally("avatars", "posts", what)
        };
        store.note_discord_import(job.id, &[note]).await?;
    }
    Ok(refused)
}

/// `avatars/<id>/<hash>.png?size=256`, and nothing else a post may name.
fn path_of(address: &str) -> Option<&str> {
    let path = address.strip_prefix(HOST)?;
    let (id, file) = path.strip_prefix("avatars/")?.split_once('/')?;
    let hash = file.strip_suffix(".png?size=256")?;
    let is_plain = |hash: &str| hash.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_');
    (id.parse::<u64>().is_ok() && is_plain(hash)).then_some(path)
}

async fn keep(job: &Job, address: &str, picture: Vec<u8>) -> Result<(), Stop> {
    let id = Uuid::now_v7();
    let name = OwnPicture::Post(id).to_string();
    let (media, store) = (&job.state.media, &job.state.store);
    let _guard = media.profile_guard().await;
    media
        .write_post_picture(id, picture)
        .await
        .map_err(anyhow::Error::from)?;
    store.keep_post_picture(id, address, &name).await?;
    store.name_post_picture(address, &name).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::path_of;

    #[test]
    fn only_a_picture_of_an_account_is_asked_for() {
        let good = "avatars/12/a_0f.png?size=256";
        assert_eq!(
            path_of(&format!("https://cdn.discordapp.com/{good}")),
            Some(good)
        );
        for other in [
            "https://cdn.discordapp.com/avatars/12/../x.png?size=256",
            "https://cdn.discordapp.com/avatars/me/0f.png?size=256",
            "https://cdn.discordapp.com/icons/12/0f.png?size=256",
            "https://example.org/avatars/12/0f.png?size=256",
        ] {
            assert_eq!(path_of(other), None, "{other}");
        }
    }
}
