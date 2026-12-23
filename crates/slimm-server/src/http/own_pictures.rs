// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pictures of this server in an embed: a member's, the server's own, an emoji.
//!
//! An embed keeps such a picture by name and not by address, so that showing it asks nobody
//! outside, whether links are previewed or not. Every kind there is may be seen by each member
//! already. A file on a message is none of them: who may see that one depends on its channel.

use std::fmt;

use axum::http::header::CACHE_CONTROL;
use axum::response::{IntoResponse, Response};
use uuid::Uuid;

use super::AppState;
use super::error::ApiError;
use crate::ids::{EmojiId, UserId};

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
            ["stand-in", number] => Self::StandIn(number.parse().ok()?),
            _ => return None,
        })
    }
}

/// The picture as it is now, or a 404 when it is gone.
pub(super) async fn serve(state: &AppState, picture: OwnPicture) -> Result<Response, ApiError> {
    let mut response = match picture {
        OwnPicture::Avatar(user, _) => super::avatar_of(state, user).await?,
        OwnPicture::Banner(user, _) => super::banner_of(state, user).await?,
        OwnPicture::SpaceIcon(_) => super::space_icon_image(state).await.into_response(),
        OwnPicture::SpaceBanner(_) => super::space_banner_image(state).await.into_response(),
        OwnPicture::Emoji(id) => super::emoji_image(state, id).await.into_response(),
        OwnPicture::StandIn(number) => crate::discord::cdn::stand_in(number),
    };
    if response.status().is_success() {
        let headers = response.headers_mut();
        headers.insert(CACHE_CONTROL, super::link_preview::READER_KEEP);
    }
    Ok(response)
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
