// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may open a module's web app in a channel, asked when a session is made, when a socket
//! opens and every half minute after.

use super::tickets::Grant;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::http::messages::parse_uuid;
use crate::http::module_host::effective_capabilities;
use crate::http::participant::require_participant;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{
    CANVAS_CHANNEL_KIND, InstalledModule, TEXT_CHANNEL_KIND, VOICE_CHANNEL_KIND, WebAppMeta,
};

/// The host capability a module needs to ship a web app.
pub(crate) const WEB_APP: &str = "web.app";

/// Whether an admin approved `module` to open a page inside the app.
pub(crate) fn approved(module: &InstalledModule) -> bool {
    effective_capabilities(module).iter().any(|c| c == WEB_APP)
}

/// The channel `raw` names, for someone who may view it; a DM is never a place to play.
pub(crate) async fn channel(
    state: &AppState,
    user: UserId,
    raw: &str,
) -> Result<ChannelId, ApiError> {
    let channel = ChannelId(parse_uuid(raw)?);
    let permissions = state.store.permissions_in_channel(user, channel).await?;
    if !permissions.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::Forbidden);
    }
    match state.store.channel(channel).await?.map(|c| c.kind) {
        Some(kind)
            if kind == TEXT_CHANNEL_KIND
                || kind == VOICE_CHANNEL_KIND
                || kind == CANVAS_CHANNEL_KIND =>
        {
            Ok(channel)
        }
        _ => Err(ApiError::NotFound("channel not found")),
    }
}

/// Whether `user` holds the module permission `app` asks for, or it asks for none.
pub(crate) async fn may_play(
    state: &AppState,
    user: UserId,
    module_id: &str,
    app: &WebAppMeta,
) -> Result<bool, ApiError> {
    match &app.permission {
        None => Ok(true),
        Some(key) => Ok(state
            .store
            .user_has_module_permission(user, module_id, key)
            .await?),
    }
}

/// The module's web app when `user` may open it in `channel`.
pub(crate) async fn open(
    state: &AppState,
    user: UserId,
    channel: ChannelId,
    module_id: &str,
) -> Result<WebAppMeta, ApiError> {
    let permissions = state.store.permissions_in_channel(user, channel).await?;
    if !permissions.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::Forbidden);
    }
    require_participant(state, user).await?;
    let module = state
        .store
        .installed_module(module_id)
        .await?
        .filter(approved)
        .ok_or(ApiError::NotFound("no module has a web app by that id"))?;
    let app = state
        .store
        .module_web_app(module_id)
        .await?
        .ok_or(ApiError::NotFound("no module has a web app by that id"))?;
    if !module.enabled {
        return Err(ApiError::Conflict("module is not enabled"));
    }
    if !may_play(state, user, module_id, &app).await? {
        return Err(ApiError::Forbidden);
    }
    Ok(app)
}

/// Why a grant could not be confirmed.
pub(super) enum Denied {
    /// It no longer holds, for this `bye` reason.
    Gone(&'static str),
    /// The check itself failed, so nothing is known; ask again later.
    Unknown,
}

/// The module's web app while `grant` still holds.
pub(super) async fn still_allowed(state: &AppState, grant: &Grant) -> Result<WebAppMeta, Denied> {
    match state.store.session_is_live(grant.session).await {
        Ok(true) => {}
        Ok(false) => return Err(Denied::Gone("removed")),
        Err(_) => return Err(Denied::Unknown),
    }
    open(state, grant.user, grant.channel, &grant.module_id)
        .await
        .map_err(|err| match err {
            ApiError::NotFound(_) | ApiError::Conflict(_) => Denied::Gone("module_off"),
            ApiError::Forbidden | ApiError::ForbiddenBecause(_) | ApiError::TimedOut { .. } => {
                Denied::Gone("removed")
            }
            _ => Denied::Unknown,
        })
}
