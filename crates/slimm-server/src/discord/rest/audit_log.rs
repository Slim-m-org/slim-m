// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who did what: the native moderation history and admin log, read as Discord's audit log.

use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::{Kind, Snowflake};
use uuid::Uuid;

use super::caller::{Ask, At, Caller};
use crate::arrange::Arrange as _;
use crate::discord::Discord;
use crate::discord::fault::Answer;
use crate::discord::view::{AuditSight, people_of};
use crate::ids::UserId;
use crate::ratelimit::Class;
use crate::store::Edge;

const PAGE: i64 = 50;
const PAGE_MAX: i64 = 100;

pub(super) fn routes() -> Router<Discord> {
    Router::new().route("/guilds/{guild}/audit-logs", get(list))
}

#[derive(Deserialize)]
struct Page {
    user_id: Option<Snowflake>,
    target_id: Option<Snowflake>,
    action_type: Option<u16>,
    before: Option<Snowflake>,
    after: Option<Snowflake>,
    limit: Option<i64>,
}

/// Everything a number may name that an entry can be about.
async fn named(caller: &Caller, id: Snowflake) -> Answer<Vec<Uuid>> {
    let ids = caller.view.ids();
    let person = ids.find_user(id).await?.map(|user| user.0);
    let channel = ids.find_channel(id).await?.map(|channel| channel.0);
    let role = ids.find_role(id).await?.map(|role| role.0);
    let emoji = ids.find_emoji(id).await?.map(|emoji| emoji.0);
    let sound = ids.find(Kind::Sound, id).await?;
    let webhook = ids.find(Kind::Webhook, id).await?;
    // One log has its account, the other the webhook itself.
    let account = match webhook {
        Some(webhook) => caller.view.store().account_of_webhook(webhook).await?,
        None => None,
    };
    Ok([person, channel, role, emoji, sound, webhook, account]
        .into_iter()
        .flatten()
        .collect())
}

async fn list(
    mut caller: Caller,
    At(guild): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Value>> {
    caller.guild(guild).await?;
    caller.charge(Class::AuthedRead)?;
    caller.has_paid();
    let store = caller.view.store();
    let sight = AuditSight::of(store.base_permissions(caller.view.bot()).await?);
    if sight.is_blind() {
        return Err(error::MISSING_PERMISSIONS.into());
    }
    let limit = page.limit.unwrap_or(PAGE);
    if !(1..=PAGE_MAX).contains(&limit) {
        let said = "int value should be between 1 and 100.";
        return Err(FieldErrors::one("limit", "NUMBER_TYPE_MAX", said).into());
    }
    let mut search = sight.search(page.action_type);
    search.limit = limit;
    search.edge = match (page.before, page.after) {
        (Some(before), _) => Some(Edge::Before(before)),
        (None, Some(after)) => Some(Edge::After(after)),
        (None, None) => None,
    };
    let mut nobody = false;
    if let Some(actor) = page.user_id {
        search.actor = caller.view.ids().find_user(actor).await?;
        nobody = search.actor.is_none();
    }
    if let Some(target) = page.target_id {
        let target = named(&caller, target).await?;
        nobody |= target.is_empty();
        search.target = Some(target);
    }
    let lines = match nobody {
        true => Vec::new(),
        false => store.audit_lines(&search).await?,
    };
    let mut people: Vec<Uuid> = lines.iter().flat_map(people_of).collect();
    people.arrange();
    people.dedup();
    caller.view.meet(people.iter().copied()).await?;
    let mut users = Vec::with_capacity(people.len());
    for id in people {
        users.push(caller.view.user_or_gone(UserId(id)).await?);
    }
    // Which webhooks there are is for those who manage them.
    let lists_webhooks = sight.reads_admin() && store.manages_webhooks(caller.view.bot()).await?;
    let webhooks = match lists_webhooks {
        true => caller.webhooks_named(&lines).await?,
        false => Vec::new(),
    };
    let none: [Value; 0] = [];
    Ok(Json(json!({
        "audit_log_entries": caller.view.audit_entries(lines).await?,
        "users": users,
        "integrations": none,
        "webhooks": webhooks,
        "guild_scheduled_events": none,
        "threads": none,
        "application_commands": none,
        "auto_moderation_rules": none,
    })))
}
