// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Invites made and ended, told to a bot that natively may see that invite: the code lets
//! somebody in, so it is nobody else's to know.

use serde_json::json;

use super::Told;
use crate::discord::native::dto::Invite;
use crate::discord::view::View;
use crate::http;

async fn known(view: &View, code: &str) -> anyhow::Result<Option<Invite>> {
    match http::may_see_invite(&view.discord.app, view.bot(), code).await? {
        true => Ok(view.store().invite(code).await?.map(Invite::from)),
        false => Ok(None),
    }
}

pub(super) async fn made(view: &View, code: &str) -> anyhow::Result<Vec<Told>> {
    let Some(invite) = known(view, code).await? else {
        return Ok(Vec::new());
    };
    let shown = view.managed_invite(&invite).await?;
    let channel = shown.channel.as_ref().map(|channel| channel.id);
    let mut data = serde_json::to_value(&shown)?;
    data["channel_id"] = json!(channel);
    for field in ["guild", "channel"] {
        data.as_object_mut().map(|data| data.remove(field));
    }
    Ok(vec![Told::new("INVITE_CREATE", data)])
}

pub(super) async fn ended(view: &View, code: &str) -> anyhow::Result<Vec<Told>> {
    let Some(invite) = known(view, code).await? else {
        return Ok(Vec::new());
    };
    let shown = view.invite(&invite).await?;
    let channel = shown.channel.map(|channel| channel.id);
    let data = json!({"code": invite.code, "channel_id": channel, "guild_id": shown.guild_id});
    Ok(vec![Told::new("INVITE_DELETE", data)])
}
