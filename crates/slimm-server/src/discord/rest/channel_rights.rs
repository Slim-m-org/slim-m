// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a member, or somebody with one role, may do in a channel the bot sees.

use axum::routing::get;
use axum::{Json, Router};
use serde_json::Value;
use slimm_discord::channel::Overwrite;
use slimm_discord::ids::Snowflake;
use slimm_discord::permissions;

use super::caller::{At, Caller};
use super::guild::rights;
use super::spot::Spot;
use crate::discord::Discord;
use crate::discord::fault::Answer;
use crate::permissions::Permissions;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route(
            "/channels/{channel}/permissions/member/{user}",
            get(of_member),
        )
        .route("/channels/{channel}/permissions/role/{role}", get(of_role))
}

type Asked = (Snowflake, Snowflake);

async fn of_member(caller: Caller, At((channel, user)): At<Asked>) -> Answer<Json<Value>> {
    let spot = Spot::at(&caller, channel).await?;
    let user = caller.member(user).await?;
    caller.charge(Class::AuthedRead)?;
    let store = caller.view.store();
    let (held, there) = match &spot {
        Spot::Category(category) => (
            store.permissions_in_category(user, category.id).await?,
            None,
        ),
        Spot::Channel(channel) | Spot::Thread(channel) | Spot::Private(channel) => {
            let held = store.permissions_in_channel(user, channel.id).await?;
            (held, Some(channel.id))
        }
    };
    Ok(rights(caller.view.rights_shown(user, held, there).await?))
}

async fn of_role(caller: Caller, At((channel, role)): At<Asked>) -> Answer<Json<Value>> {
    let shown = Spot::at(&caller, channel).await?.show(&caller.view).await?;
    let role = caller.role(role).await?;
    caller.charge(Class::AuthedRead)?;
    let all = caller.view.roles().await?;
    let everyone = all.iter().find(|role| role.is_everyone);
    let everyone = everyone.map_or(0, |role| role.permissions.bits());
    let bits = role.permissions.bits() | everyone;
    if bits & Permissions::ADMINISTRATOR.bits() != 0 {
        return Ok(rights(permissions::ALL));
    }
    // A thread has none of its own and goes by its channel's.
    let rows = match (shown.permission_overwrites, shown.parent_id) {
        (Some(rows), _) => rows,
        (None, Some(parent)) => {
            let parent = Spot::at(&caller, parent).await?;
            let shown = parent.show(&caller.view).await?;
            shown.permission_overwrites.unwrap_or_default()
        }
        (None, None) => Vec::new(),
    };
    let ids = caller.view.ids();
    let row = |id: Snowflake| rows.iter().find(|row| row.id == id);
    let own = match role.is_everyone {
        true => None,
        false => row(ids.role(role.id).await?),
    };
    let changed = [row(ids.guild().await?), own];
    let bits = changed
        .into_iter()
        .flatten()
        .fold(permissions::to_discord(bits), over);
    Ok(rights(match bits & permissions::VIEW_CHANNEL {
        0 => 0,
        _ => bits,
    }))
}

fn over(bits: u64, row: &Overwrite) -> u64 {
    let read = |bits: &str| bits.parse::<u64>().unwrap_or(0);
    bits & !read(&row.deny) | read(&row.allow)
}
