// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The pictures posts through webhooks were shown with. Discord keeps them only as long as the
//! server there exists, so each different one is fetched once and kept here.

use futures_util::{StreamExt, TryStreamExt};
use uuid::Uuid;

use super::job::{Job, Stop, tally};
use super::map::PICTURES;
use super::people::{AT_ONCE, fitted};
use crate::http::OwnPicture;
use crate::store::discord_import::Note;

/// Where Discord has all its pictures; the rest is what a source is asked for.
const HOST: &str = "https://cdn.discordapp.com/";
/// A bridge can give every person a picture of their own. The ones used most come first.
const MOST: i64 = 20_000;

/// Fetches what is not here yet, unless `is_wanted` is false, and has the posts name what is.
pub(super) async fn copy(job: &Job, is_wanted: bool) -> Result<(), Stop> {
    let store = &job.state.store;
    let mut new = Vec::new();
    for address in store.post_pictures_elsewhere(PICTURES).await? {
        // The sweep must not take a picture away while a post is about to name it again.
        let _guard = job.state.media.profile_guard().await;
        match store.kept_post_picture(&address).await? {
            Some(name) => store.name_post_picture(&address, &name).await?,
            None if path_of(&address).is_some() => new.push(address),
            None => {}
        }
    }
    if !is_wanted {
        return Ok(());
    }
    let room = (MOST - store.count_post_pictures().await?).max(0) as usize;
    let left = new.len().saturating_sub(room);
    new.truncate(room);
    futures_util::stream::iter(new)
        .map(|address| fetch(job, address))
        .buffer_unordered(AT_ONCE)
        .try_collect::<()>()
        .await?;
    if left > 0 {
        let what = "pictures of posts that stay at Discord, because there are too many";
        let note = Note {
            count: left as i64,
            ..tally("avatars", "posts", what)
        };
        store.note_discord_import(job.id, &[note]).await?;
    }
    Ok(())
}

/// `avatars/<id>/<hash>.png?size=256`, and nothing else a post may name.
fn path_of(address: &str) -> Option<&str> {
    let path = address.strip_prefix(HOST)?;
    let (id, file) = path.strip_prefix("avatars/")?.split_once('/')?;
    let hash = file.strip_suffix(".png?size=256")?;
    let is_plain = |hash: &str| hash.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_');
    (id.parse::<u64>().is_ok() && is_plain(hash)).then_some(path)
}

async fn fetch(job: &Job, address: String) -> Result<(), Stop> {
    let Some(path) = path_of(&address) else {
        return Ok(());
    };
    let Some(picture) = fitted(job, path).await? else {
        return Ok(job
            .tally("avatars", "avatars", "pictures that could not be fetched")
            .await?);
    };
    let id = Uuid::now_v7();
    let name = OwnPicture::Post(id).to_string();
    let (media, store) = (&job.state.media, &job.state.store);
    let _guard = media.profile_guard().await;
    media
        .write_post_picture(id, picture)
        .await
        .map_err(anyhow::Error::from)?;
    store.keep_post_picture(id, &address, &name).await?;
    store.name_post_picture(&address, &name).await?;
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
