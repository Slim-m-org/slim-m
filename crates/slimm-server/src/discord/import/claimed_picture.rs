// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The picture of a copied account goes to the member who claimed it, if they have none. One of
//! their own is never touched, and one they remove afterwards does not come back.

use std::io::{self, ErrorKind};

use slimm_discord::ids::Snowflake;

use crate::http::profile_changed;
use crate::ids::UserId;
use crate::state::AppState;
use crate::store::discord_import::{CLAIMED_PICTURES, is_discords};

/// To `member`, or to everybody who claimed an account; everybody hears of it.
pub(super) async fn hand_over(state: &AppState, member: Option<UserId>) -> anyhow::Result<()> {
    for claim in state.store.claims_without_picture(member).await? {
        let _guard = state.media.profile_guard().await;
        give(state, claim).await?;
    }
    Ok(())
}

/// For everybody who claimed before pictures came along: once, after an update.
pub(super) async fn give_to_earlier_claims(state: &AppState) -> anyhow::Result<()> {
    if state.store.is_mended(CLAIMED_PICTURES).await? {
        return Ok(());
    }
    hand_over(state, None).await?;
    state.store.mended(CLAIMED_PICTURES).await
}

async fn give(state: &AppState, (imported, member): (UserId, UserId)) -> anyhow::Result<()> {
    let (store, media) = (&state.store, &state.media);
    // They may have chosen one since they were looked for, or have had two accounts.
    let is_without = |user: crate::store::User| user.avatar_updated_at.is_none();
    if !store.user_profile(member).await?.is_some_and(is_without) {
        return Ok(());
    }
    let Some(picture) = copied_or_linked(state, imported, member).await? else {
        return Ok(());
    };
    let name = member.to_string();
    media.write_avatar(&name, picture).await?;
    if store.set_avatar_updated(member).await?.is_none() {
        return Ok(media.delete_avatar(&name).await?);
    }
    profile_changed(state, member).await;
    Ok(())
}

/// A copy without pictures has none, but the Discord account they linked can have brought one.
/// Who somebody is on Discord says nothing about an account from Slack.
async fn copied_or_linked(
    state: &AppState,
    imported: UserId,
    member: UserId,
) -> io::Result<Option<Vec<u8>>> {
    let media = &state.media;
    if let Some(copied) = if_any(media.read_avatar(&imported.to_string()).await)? {
        return Ok(Some(copied));
    }
    if !Snowflake::from_uuid(imported.0).is_some_and(is_discords) {
        return Ok(None);
    }
    let member = member.to_string();
    if_any(media.read_linked_avatar("discord", &member).await)
}

fn if_any(read: io::Result<Vec<u8>>) -> io::Result<Option<Vec<u8>>> {
    match read {
        Ok(bytes) => Ok(Some(bytes)),
        Err(err) if err.kind() == ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err),
    }
}
