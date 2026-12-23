// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Registered commands, from the stored form to Discord's.

use serde_json::json;
use slimm_discord::command::{CHAT, Command, CommandBody, MESSAGE, USER};
use slimm_discord::ids::Kind;

use super::ids::Ids;
use crate::store::StoredCommand;

/// The body as sent, without anything that the check has only refused since it was stored.
pub(crate) fn body_of(stored: &StoredCommand) -> CommandBody {
    let body: CommandBody = serde_json::from_str(&stored.body).unwrap_or_default();
    body.mended()
}

pub(crate) async fn wire(ids: Ids<'_>, stored: &StoredCommand) -> anyhow::Result<Command> {
    let body = body_of(stored);
    let permissions = body.member_permissions().map(|bits| bits.to_string());
    let description = body.description.unwrap_or_default();
    Ok(Command {
        id: ids.out(Kind::Command, stored.id).await?,
        application_id: ids.user(stored.bot_id).await?,
        // A version is no row of its own, so it follows the rule or nothing.
        version: slimm_discord::ids::Snowflake::from_uuid(stored.version).unwrap_or_default(),
        guild_id: match stored.in_guild {
            true => Some(ids.guild().await?),
            false => None,
        },
        default_member_permissions: permissions,
        kind: u8::try_from(stored.kind).unwrap_or(CHAT),
        name: stored.name.clone(),
        name_localizations: body.name_localizations,
        description,
        description_localizations: body.description_localizations,
        dm_permission: body.dm_permission.unwrap_or(true),
        contexts: body
            .contexts
            .or_else(|| (!stored.in_guild).then(|| json!([0, 1]))),
        integration_types: vec![0],
        options: body.options.unwrap_or_default(),
        nsfw: body.nsfw.unwrap_or_default(),
    })
}

/// How many commands of one kind a bot may have in one scope.
pub(crate) fn most_of(kind: i64) -> usize {
    match u8::try_from(kind) {
        Ok(USER | MESSAGE) => 15,
        _ => 100,
    }
}
