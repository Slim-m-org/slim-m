// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The files of a private message: which ones a bot may put on it, and which are there for it only.

use super::AppState;
use super::attachment_ids::parse_attachment_ids;
use super::error::ApiError;
use crate::arrange::Arrange as _;
use crate::components::INTERACTION_WINDOW_MS;
use crate::ids::{ChannelId, UserId};
use crate::media::{from_hex, to_hex};
use crate::permissions::Permissions;
use crate::private_messages::Held;
use crate::store::{AttachmentSummary, now_ms};

pub(super) const NOT_THEIRS: ApiError = ApiError::BadRequest(
    "an attachment must be the bot's own upload or already visible to the member",
);

/// What a request says about files.
pub(super) struct Asked {
    ids: Vec<Vec<u8>>,
    spoilers: Vec<Vec<u8>>,
}

impl Asked {
    pub(super) fn read(ids: &[String], spoilers: &[String]) -> Result<Self, ApiError> {
        let (ids, spoilers) = (parse_attachment_ids(ids)?, parse_attachment_ids(spoilers)?);
        match spoilers.iter().all(|id| ids.contains(id)) {
            true => Ok(Self { ids, spoilers }),
            false => Err(ApiError::BadRequest(
                "spoiler_attachment_ids must be among attachment_ids",
            )),
        }
    }

    pub(super) fn is_empty(&self) -> bool {
        self.ids.is_empty()
    }
}

#[derive(Default)]
pub(super) struct Files {
    pub(super) shown: Vec<AttachmentSummary>,
    /// Those the bot uploaded, which the recipient may fetch for as long as the message lives.
    pub(super) own: Vec<String>,
}

impl Files {
    fn of(held: &Held) -> Self {
        Self {
            shown: held.message.attachments.clone(),
            own: held.own_files.clone(),
        }
    }
}

/// The files `bot` may show to `recipient`: its own uploads, and what both can fetch already.
/// Anything else is one 400 that does not say which side failed. Each has the bot's own name for
/// it and its voice mark, as in a stored send.
pub(super) async fn files_for(
    state: &AppState,
    (bot, recipient): (UserId, UserId),
    asked: &Asked,
) -> Result<Files, ApiError> {
    let (store, mut files) = (&state.store, Files::default());
    for id in &asked.ids {
        let is_own = store.is_attachment_uploader(bot, id).await?;
        let both = is_own
            || store.can_fetch_attachment(bot, id).await?
                && store.can_fetch_attachment(recipient, id).await?;
        let summary = store.attachment_summary(id).await?;
        let mut file = summary.filter(|_| both).ok_or(NOT_THEIRS)?;
        if let Some(name) = store.attachment_display_filename(bot, id).await? {
            file.filename = name;
        }
        file.original = None;
        file.spoiler = asked.spoilers.contains(id);
        file.voice = store.uploaded_voice(id, bot).await?;
        if is_own {
            files.own.push(file.id.clone());
        }
        files.shown.push(file);
    }
    Ok(files)
}

/// The files of a message after an edit: all of them unless it names the ones it is to have.
pub(super) async fn files_after(
    state: &AppState,
    before: &Held,
    asked: Option<Asked>,
) -> Result<Files, ApiError> {
    let old = Files::of(before);
    let Some(mut asked) = asked else {
        return Ok(old);
    };
    let order: Vec<String> = asked.ids.iter().map(|id| to_hex(id)).collect();
    let is_old = |id: &str| old.shown.iter().any(|file| file.id == id);
    asked.ids.retain(|id| !is_old(&to_hex(id)));
    let mut files = Files::default();
    if !asked.is_empty() {
        let (bot, channel) = (before.message.author_id, before.message.channel_id);
        may_attach(state, bot, channel).await?;
        files = files_for(state, (bot, before.recipient_id), &asked).await?;
    }
    files.shown.extend(old.shown);
    files.own.extend(old.own);
    files.shown.retain(|file| order.contains(&file.id));
    files.own.retain(|id| order.contains(id));
    let place = |id: &String| order.iter().position(|one| one == id);
    files.shown.arrange_by_key(|file| place(&file.id));
    Ok(files)
}

async fn may_attach(state: &AppState, bot: UserId, channel: ChannelId) -> Result<(), ApiError> {
    let needed = Permissions::ATTACH_FILES;
    match state.store.has_permission(bot, channel, needed).await? {
        true => Ok(()),
        false => Err(ApiError::Forbidden),
    }
}

/// A message has a quarter of an hour, which every edit gives it anew, and its files with it.
/// Answers until when, and whether they are all still there.
pub(super) async fn keep(
    state: &AppState,
    bot: UserId,
    own: &[String],
) -> anyhow::Result<(i64, bool)> {
    let (until, mut all) = (now_ms() + INTERACTION_WINDOW_MS, true);
    for sha256 in own.iter().filter_map(|id| from_hex(id)) {
        all &= state.store.keep_private_file(&sha256, bot, until).await?;
    }
    Ok((until, all))
}
