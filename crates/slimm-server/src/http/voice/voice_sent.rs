// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a call asks of somebody who is sent into it rather than asking to come: a moderator's
//! move and the AFK timeout hold them to what a join of their own would meet. Rights are settled
//! by each sender first, because they differ in what a lacking one leads to.

use super::super::AppState;
use super::super::error::ApiError;
use super::super::module_hooks::{Action, check_permission};
use super::voice_rooms::refusal;
use crate::ids::{ChannelId, UserId};
use crate::store::{Channel, Store};
use crate::voice::VoiceService;
use crate::voice::encrypted_join::{KeptOut, Newcomer, kept_out, wanted};
use crate::voice::join_rules::Terms;

/// Somebody on their way from one call to another.
#[derive(Clone, Copy)]
pub(crate) struct Sent<'a> {
    pub user: UserId,
    pub from: ChannelId,
    pub to: &'a Channel,
    /// Others on their way there whom the SFU does not list yet.
    pub coming: usize,
}

/// Who is asked about somebody sent into a call.
#[derive(Clone, Copy)]
pub(crate) struct Askers<'a> {
    pub store: &'a Store,
    pub voice: &'a VoiceService,
    /// `None` where no module can be asked.
    pub modules: Option<&'a AppState>,
}

/// Why `sent` would be turned away now with `present` in that call, or `None` if it takes them.
pub(crate) async fn turned_away(
    askers: Askers<'_>,
    sent: Sent<'_>,
    present: &[UserId],
) -> Result<Option<ApiError>, ApiError> {
    let Askers {
        store,
        voice,
        modules,
    } = askers;
    let Sent {
        user,
        from,
        to,
        coming,
    } = sent;
    let mode = match voice.running_call(to.id) {
        Some(call) => call.mode,
        None => wanted(store, voice, to).await?,
    };
    if mode.is_none() {
        let who = Newcomer {
            user_id: user,
            is_bot: store.is_bot(user).await?,
            // An app nothing is known of counts as one that cannot encrypt.
            can_encrypt: voice.is_known_to_encrypt(user, from),
        };
        match kept_out(voice, to.id, mode, who, coming) {
            Some(KeptOut::Bot) => {
                return Ok(Some(ApiError::Conflict(
                    "bots cannot join an encrypted call",
                )));
            }
            Some(KeptOut::App) => {
                return Ok(Some(ApiError::Conflict(
                    "that person's app cannot join an encrypted call",
                )));
            }
            Some(KeptOut::Full) => return Ok(Some(ApiError::Conflict("that call is full"))),
            None => {}
        }
    }
    if let Some(terms) = Terms::of(store, voice, to, user).await?
        && let Some(refused) = terms.refuse(user, present)
    {
        return Ok(Some(refusal(refused)));
    }
    let Some(state) = modules else {
        return Ok(None);
    };
    let asked = (Action::VoiceJoin, Some(to.id));
    match check_permission(state, user, asked, async { Ok(()) }).await {
        Ok(_) => Ok(None),
        // A module's "no" is about the person sent, not about the rights of whoever sent them.
        Err(ApiError::ForbiddenDetail(why)) => Ok(Some(ApiError::ConflictDetail(why))),
        Err(err) => Err(err),
    }
}
