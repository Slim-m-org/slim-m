// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji of one bot, which it brings along itself: the Discord-compatible API calls these for a
//! bot it has signed in. People meet them in the list of emoji, where each names its bot, and
//! whoever may manage emoji takes one away with `DELETE /emoji/{emoji_id}`.

use super::AppState;
use super::error::ApiError;
use super::reaction_emoji::{ReactionEmoji, is_standard_shortcode, parse};
use crate::emoji::{self, AddError};
use crate::ids::{EmojiId, MessageId, UserId};
use crate::media::{self, FitError};
use crate::store::{CreateEmojiError, EmojiKey};

/// Longest side a wide picture is made small to, since bots bring some that Discord shrinks too.
const SHRUNK_SIDE: u32 = 256;

/// Why a bot's emoji was not added or renamed.
#[derive(Debug)]
pub(crate) enum Refused {
    Picture(AddError),
    /// The server's own storage is full.
    NoRoom,
    /// Other pictures were being made small for too long.
    Busy,
}

impl From<CreateEmojiError> for Refused {
    fn from(refused: CreateEmojiError) -> Self {
        Self::Picture(emoji::refused(refused))
    }
}

impl From<anyhow::Error> for Refused {
    fn from(error: anyhow::Error) -> Self {
        Self::Picture(AddError::Storage(error))
    }
}

/// Whether an emoji of this name would be refused whatever its picture is.
pub(crate) async fn may_add(state: &AppState, (bot, name): (UserId, &str)) -> Result<(), Refused> {
    match state.store.bot_emoji_refusal(bot, name).await? {
        Some(refused) => Err(refused.into()),
        None => Ok(()),
    }
}

/// A still picture that is wider than an emoji may be, made small. The checks see the rest.
async fn shrunk(image: Vec<u8>) -> Result<Vec<u8>, Refused> {
    let still = media::Motion::StillOnly;
    let is_wide = image.len() as u64 <= emoji::MAX_IMAGE_BYTES
        && media::check_image(&image, still, media::MAX_PROFILE_IMAGE_SIDE)
            .is_ok_and(|header| header.width.max(header.height) > media::MAX_EMOJI_SIDE);
    if !is_wide {
        return Ok(image);
    }
    let fitted = media::fit_profile_image(image, SHRUNK_SIDE).await;
    fitted.map_err(|error| match error {
        FitError::Busy => Refused::Busy,
        FitError::Failed(error) => error.into(),
    })
}

pub(crate) async fn add(
    state: &AppState,
    (bot, name): (UserId, &str),
    image: Vec<u8>,
) -> Result<EmojiId, Refused> {
    let image = shrunk(image).await?;
    let room = super::storage_room::room_for(state, image.len() as i64).await;
    room.map_err(|_| Refused::NoRoom)?;
    let added = emoji::add_bot_emoji(&state.store, &state.media, (bot, name), image).await;
    let added = added.map_err(Refused::Picture)?;
    tell(state);
    Ok(added)
}

/// `false` for one that is not this bot's.
pub(crate) async fn rename(
    state: &AppState,
    bot: UserId,
    (id, name): (EmojiId, &str),
) -> Result<bool, Refused> {
    let renamed = state.store.rename_bot_emoji(bot, id, name).await??;
    tell(state);
    Ok(renamed)
}

pub(crate) async fn remove(state: &AppState, bot: UserId, id: EmojiId) -> anyhow::Result<()> {
    if state.store.delete_bot_emoji(bot, id).await? {
        tell(state);
    }
    Ok(())
}

/// Takes along the emoji of a bot that leaves by itself.
pub(crate) async fn leave(state: &AppState, bot: UserId) -> anyhow::Result<()> {
    if state.store.delete_emoji_of_bot(bot).await? {
        tell(state);
    }
    Ok(())
}

/// After bots among `gone` were removed, and their emoji with them.
pub(super) async fn removed(state: &AppState, gone: &[UserId]) {
    match state.store.bot_user_ids(gone).await {
        Ok(bots) if bots.is_empty() => {}
        Ok(_) => tell(state),
        Err(error) => tracing::warn!(%error, "could not tell that a bot's emoji are gone"),
    }
}

pub(super) fn tell(state: &AppState) {
    state.hub.emoji_changed(false);
}

/// Refuses a new `:shortcode:` or emoji id that names neither a shipped emoji nor a live custom one, and any
/// custom emoji of a bot other than `user`. On a message that already carries the latter,
/// everybody may join in, as on Discord.
///
/// Checked on add only, so a reaction on an emoji deleted since keeps drawing.
pub(super) async fn require_usable(
    state: &AppState,
    user: UserId,
    (text, message): (&str, Option<MessageId>),
) -> Result<(), ApiError> {
    let key = match parse(text) {
        Some(ReactionEmoji::Shortcode(name)) if !is_standard_shortcode(name) => {
            EmojiKey::Name(name)
        }
        Some(ReactionEmoji::Id(id)) => EmojiKey::Id(EmojiId(id)),
        _ => return Ok(()),
    };
    let is_usable = match (state.store.emoji_owner(key).await?, message) {
        // One of another server, on the copied message that has it.
        (None, Some(message)) => {
            let name = text.trim_matches(':');
            state.store.has_copied_reaction(message, name).await?
        }
        (None, None) => false,
        (Some(None), _) => true,
        (Some(Some(bot)), _) if bot == user => true,
        (Some(Some(_)), Some(message)) => state.store.has_reaction(message, text).await?,
        (Some(Some(_)), None) => false,
    };
    match is_usable {
        true => Ok(()),
        false => Err(ApiError::BadRequest("that is not a usable emoji")),
    }
}
