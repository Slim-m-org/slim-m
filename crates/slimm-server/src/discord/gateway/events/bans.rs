// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bans, told to a bot that may ban as well. Others see somebody leave or come back.

use serde_json::json;

use super::Told;
use crate::discord::view::View;
use crate::ids::UserId;
use crate::permissions::Permissions;

pub(super) async fn given(view: &View, user: UserId) -> anyhow::Result<Vec<Told>> {
    match view.store().is_banned(user).await? {
        true => told(view, "GUILD_BAN_ADD", user).await,
        false => Ok(Vec::new()),
    }
}

pub(super) async fn lifted(view: &View, user: UserId) -> anyhow::Result<Vec<Told>> {
    told(view, "GUILD_BAN_REMOVE", user).await
}

async fn told(view: &View, name: &'static str, user: UserId) -> anyhow::Result<Vec<Told>> {
    let rights = view.store().base_permissions(view.bot()).await?;
    if !rights.contains(Permissions::BAN_MEMBERS) {
        return Ok(Vec::new());
    }
    let data = json!({"user": view.user_or_gone(user).await?});
    let guild = view.guild_id().await?;
    Ok(vec![Told::new(name, data).within(Some(guild))])
}
