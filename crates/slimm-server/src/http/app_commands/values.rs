// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Options as a client or a person writes them, in the form a bot reads.

use serde_json::Value;
use slimm_discord::command::{CommandOption, Refused, literal, option};
use slimm_discord::ids::Snowflake;
use slimm_discord::interaction::OptionValue;
use uuid::Uuid;

use super::refused;
use crate::discord::ids::Ids;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::http::joining::is_shown;
use crate::ids::{ChannelId, RoleId, UserId};
use crate::permissions::Permissions;

type Asking = (UserId, ChannelId);

/// Replaces our ids with the numbers a bot knows, two levels deep, as deep as options go.
pub(super) async fn from_client(
    state: &AppState,
    asking: Asking,
    mut options: Vec<OptionValue>,
) -> Result<Vec<OptionValue>, ApiError> {
    for one in &mut options {
        number(state, asking, one).await?;
        for inner in one.options.iter_mut().flatten() {
            number(state, asking, inner).await?;
            for last in inner.options.iter_mut().flatten() {
                number(state, asking, last).await?;
            }
        }
    }
    Ok(options)
}

async fn number(state: &AppState, asking: Asking, one: &mut OptionValue) -> Result<(), ApiError> {
    let is_id = matches!(
        one.kind,
        option::USER | option::CHANNEL | option::ROLE | option::MENTIONABLE
    );
    let id = one.value.as_ref().and_then(Value::as_str);
    let Some(id) = id.filter(|_| is_id).and_then(|id| Uuid::parse_str(id).ok()) else {
        return Ok(());
    };
    let found = by_id(state, asking, one.kind, id).await?;
    let found = found.ok_or_else(|| refused(unknown(&one.name)))?;
    one.value = Some(Value::from(found.to_string()));
    Ok(())
}

fn unknown(option: &str) -> Refused {
    Refused(format!("{option} was not found."))
}

/// `None` for something that is not there or that the person cannot see.
async fn by_id(
    state: &AppState,
    (person, _): Asking,
    kind: u8,
    id: Uuid,
) -> anyhow::Result<Option<Snowflake>> {
    let (store, ids) = (&state.store, Ids(&state.store));
    if matches!(kind, option::USER | option::MENTIONABLE)
        && store.user_profile(UserId(id)).await?.is_some()
        && is_shown(state, person, UserId(id)).await?
    {
        return Ok(Some(ids.user(UserId(id)).await?));
    }
    if matches!(kind, option::ROLE | option::MENTIONABLE) {
        let known = store
            .list_roles()
            .await?
            .iter()
            .any(|role| role.id == RoleId(id));
        return Ok(match known {
            true => Some(ids.role(RoleId(id)).await?),
            false => None,
        });
    }
    let sees = store.has_permission(person, ChannelId(id), Permissions::VIEW_CHANNEL);
    if kind == option::CHANNEL && sees.await? {
        return Ok(Some(ids.channel(ChannelId(id)).await?));
    }
    Ok(None)
}

/// One typed word as the value of `spec`.
pub(super) async fn from_text(
    state: &AppState,
    asking: Asking,
    spec: &CommandOption,
    text: &str,
) -> Result<OptionValue, ApiError> {
    let value = match spec.kind {
        option::USER | option::CHANNEL | option::ROLE | option::MENTIONABLE => {
            let found = by_name(state, asking, spec.kind, text).await?;
            let found = found.ok_or_else(|| refused(unknown(&spec.name)))?;
            Value::from(found.to_string())
        }
        _ => literal(spec, text).map_err(refused)?,
    };
    Ok(OptionValue {
        name: spec.name.clone(),
        kind: spec.kind,
        value: Some(value),
        ..OptionValue::default()
    })
}

/// `@name`, `@[Role name]`, `<#id>` and `#name`, as the composer writes them.
async fn by_name(
    state: &AppState,
    asking: Asking,
    kind: u8,
    text: &str,
) -> anyhow::Result<Option<Snowflake>> {
    let store = &state.store;
    let name = text.trim_start_matches(['@', '#']);
    let name = name
        .strip_prefix('[')
        .and_then(|name| name.strip_suffix(']'))
        .unwrap_or(name);
    if matches!(kind, option::USER | option::MENTIONABLE)
        && let Some(user) = store.live_user_id_by_username(name).await?
    {
        return by_id(state, asking, kind, user.0).await;
    }
    if matches!(kind, option::ROLE | option::MENTIONABLE) {
        let roles = store.list_roles().await?;
        let same = |role: &&crate::store::Role| role.name.to_lowercase() == name.to_lowercase();
        return match roles.iter().find(same) {
            Some(role) => by_id(state, asking, option::ROLE, role.id.0).await,
            None => Ok(None),
        };
    }
    if kind != option::CHANNEL {
        return Ok(None);
    }
    let marked = text.strip_prefix("<#").and_then(|id| id.strip_suffix('>'));
    if let Some(id) = marked.and_then(|id| Uuid::parse_str(id).ok()) {
        return by_id(state, asking, kind, id).await;
    }
    for (channel, _, _) in store.visible_channels_with_permissions(asking.0).await? {
        if channel.name.eq_ignore_ascii_case(name) {
            return by_id(state, asking, kind, channel.id.0).await;
        }
    }
    Ok(None)
}
