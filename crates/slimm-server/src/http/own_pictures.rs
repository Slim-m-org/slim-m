// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pictures of this server in an embed: a member's, the server's own, an emoji.
//!
//! An embed keeps such a picture by name and not by address, so that showing it asks nobody
//! outside, whether links are previewed or not. Every kind there is may be seen by each member
//! already. A file on a message is none of them: who may see that one depends on its channel.

use std::collections::{HashMap, HashSet};
use std::fmt;

use axum::http::header::CACHE_CONTROL;
use axum::response::{IntoResponse, Response};
use uuid::Uuid;

use super::AppState;
use super::error::ApiError;
use crate::ids::{EmojiId, UserId};
use crate::store::Store;

/// The moment is when the picture was last changed. Apps keep pictures by their token, so a new
/// one needs a token of its own.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum OwnPicture {
    Avatar(UserId, i64),
    Banner(UserId, i64),
    SpaceIcon(i64),
    SpaceBanner(i64),
    Emoji(EmojiId),
    /// Drawn for somebody without a picture, by number.
    StandIn(usize),
    /// What one copied post through a webhook was shown with; it never changes.
    Post(Uuid),
}

const SCHEME: &str = "slimm-picture:";

impl fmt::Display for OwnPicture {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(SCHEME)?;
        match self {
            Self::Avatar(user, at) => write!(f, "avatar/{user}/{at}"),
            Self::Banner(user, at) => write!(f, "banner/{user}/{at}"),
            Self::SpaceIcon(at) => write!(f, "space-icon/{at}"),
            Self::SpaceBanner(at) => write!(f, "space-banner/{at}"),
            Self::Emoji(id) => write!(f, "emoji/{}", id.0),
            Self::StandIn(number) => write!(f, "stand-in/{number}"),
            Self::Post(id) => write!(f, "post/{id}"),
        }
    }
}

impl OwnPicture {
    pub(crate) fn read(name: &str) -> Option<Self> {
        let parts: Vec<&str> = name.strip_prefix(SCHEME)?.split('/').collect();
        let user = |id: &str| Uuid::parse_str(id).ok().map(UserId);
        Some(match parts[..] {
            ["avatar", id, at] => Self::Avatar(user(id)?, at.parse().ok()?),
            ["banner", id, at] => Self::Banner(user(id)?, at.parse().ok()?),
            ["space-icon", at] => Self::SpaceIcon(at.parse().ok()?),
            ["space-banner", at] => Self::SpaceBanner(at.parse().ok()?),
            ["emoji", id] => Self::Emoji(EmojiId(Uuid::parse_str(id).ok()?)),
            ["post", id] => Self::Post(Uuid::parse_str(id).ok()?),
            ["stand-in", number] => Self::StandIn(number.parse().ok()?),
            _ => return None,
        })
    }
}

/// Names our own pictures in `places` as they are now, and takes out those that are gone.
///
/// Apps show what they kept under a token without asking again, so a message read after a change
/// has to come with another one.
pub(super) async fn as_they_are(
    store: &Store,
    places: impl Iterator<Item = &mut Option<String>>,
) -> anyhow::Result<()> {
    let ours = places.filter_map(|place| Some((OwnPicture::read(place.as_deref()?)?, place)));
    let ours: Vec<_> = ours.collect();
    if ours.is_empty() {
        return Ok(());
    }
    let now = Now::of(store, ours.iter().map(|(picture, _)| *picture)).await?;
    for (picture, place) in ours {
        *place = now.of_same(picture).map(|picture| picture.to_string());
    }
    Ok(())
}

/// What there is now of the pictures asked for.
#[derive(Default)]
struct Now {
    people: HashMap<UserId, (Option<i64>, Option<i64>)>,
    icon: Option<i64>,
    banner: Option<i64>,
    emoji: HashSet<EmojiId>,
}

impl Now {
    async fn of(store: &Store, pictures: impl Iterator<Item = OwnPicture>) -> anyhow::Result<Self> {
        let (mut people, mut space, mut emoji) = (HashSet::new(), false, false);
        for picture in pictures {
            match picture {
                OwnPicture::Avatar(user, _) | OwnPicture::Banner(user, _) => {
                    people.insert(user);
                }
                OwnPicture::SpaceIcon(_) | OwnPicture::SpaceBanner(_) => space = true,
                OwnPicture::Emoji(_) => emoji = true,
                OwnPicture::StandIn(_) | OwnPicture::Post(_) => {}
            }
        }
        let mut now = Self::default();
        let people: Vec<UserId> = people.into_iter().collect();
        for one in store.user_profiles(&people).await? {
            let changed = (one.avatar_updated_at, one.banner_updated_at);
            now.people.insert(one.id, changed);
        }
        if space {
            let landing = store.space_landing().await?;
            (now.icon, now.banner) = (landing.icon_updated_at, landing.banner_updated_at);
        }
        if emoji {
            let all = store.list_custom_emoji().await?;
            now.emoji = all
                .iter()
                .filter_map(|one| Uuid::parse_str(&one.id).ok())
                .map(EmojiId)
                .collect();
        }
        Ok(now)
    }

    /// The picture that is now where `old` was.
    fn of_same(&self, old: OwnPicture) -> Option<OwnPicture> {
        let person = |user| self.people.get(&user).copied().unwrap_or_default();
        match old {
            OwnPicture::Avatar(user, _) => person(user).0.map(|at| OwnPicture::Avatar(user, at)),
            OwnPicture::Banner(user, _) => person(user).1.map(|at| OwnPicture::Banner(user, at)),
            OwnPicture::SpaceIcon(_) => self.icon.map(OwnPicture::SpaceIcon),
            OwnPicture::SpaceBanner(_) => self.banner.map(OwnPicture::SpaceBanner),
            OwnPicture::Emoji(id) => self.emoji.contains(&id).then_some(old),
            OwnPicture::StandIn(_) | OwnPicture::Post(_) => Some(old),
        }
    }
}

/// The picture, or a 404 when it is gone or another took its place: an app would go on showing
/// that one under the old token.
pub(super) async fn serve(state: &AppState, picture: OwnPicture) -> Result<Response, ApiError> {
    let now = Now::of(&state.store, std::iter::once(picture)).await?;
    if now.of_same(picture) != Some(picture) {
        return Err(ApiError::NotFound(
            "that preview image is no longer available",
        ));
    }
    let mut response = match picture {
        OwnPicture::Avatar(user, at) => {
            super::avatar_of(state, user, &super::PictureAddress::of(at)).await?
        }
        OwnPicture::Banner(user, at) => {
            super::banner_of(state, user, &super::PictureAddress::of(at)).await?
        }
        OwnPicture::SpaceIcon(_) => super::space_picture_image(state, super::SpacePicture::Icon)
            .await
            .into_response(),
        OwnPicture::SpaceBanner(_) => {
            super::space_picture_image(state, super::SpacePicture::Banner)
                .await
                .into_response()
        }
        OwnPicture::Emoji(id) => super::emoji_image(state, id).await.into_response(),
        OwnPicture::StandIn(number) => crate::discord::cdn::stand_in(number),
        OwnPicture::Post(id) => post_picture(state, id).await?,
    };
    if response.status().is_success() {
        let headers = response.headers_mut();
        headers.insert(CACHE_CONTROL, super::link_preview::READER_KEEP);
    }
    Ok(response)
}

async fn post_picture(state: &AppState, id: Uuid) -> Result<Response, ApiError> {
    let gone = ApiError::NotFound("that preview image is no longer available");
    let Ok(bytes) = state.media.read_post_picture(id).await else {
        return Err(gone);
    };
    let content_type = crate::media::sniff_content_type(&bytes).ok_or(gone)?;
    Ok(super::asset_response::serve(bytes, content_type, "avatar"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_name_reads_back_as_the_picture_it_stands_for() {
        let id = Uuid::now_v7();
        for picture in [
            OwnPicture::Avatar(UserId(id), 5),
            OwnPicture::Banner(UserId(id), 5),
            OwnPicture::SpaceIcon(5),
            OwnPicture::SpaceBanner(5),
            OwnPicture::Emoji(EmojiId(id)),
            OwnPicture::StandIn(5),
            OwnPicture::Post(id),
        ] {
            assert_eq!(OwnPicture::read(&picture.to_string()), Some(picture));
        }
        for other in [
            "https://example.org/a.png",
            "slimm-picture:file/1",
            "avatar/1/2",
        ] {
            assert_eq!(OwnPicture::read(other), None, "{other}");
        }
    }
}
