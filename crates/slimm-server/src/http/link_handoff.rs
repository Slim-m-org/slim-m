// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finishing a Discord, Slack or Steam link from the app of the member who started it.
//! The callback's browser has no session, so it only holds the identity under a
//! handoff code; the app links it with its own bearer, and only for the starter.

use axum::extract::{DefaultBodyLimit, State};
use axum::routing::post;
use axum::{Extension, Router};
use serde::Deserialize;

use super::AppState;
use super::error::ApiError;
use super::extract::{AuthedLimited, Json, WRITE};
use super::link_proof::{Proven, Service};
use super::linked_accounts::{DISCORD, DiscordLinks, LinkedAccountDto, STEAM, store_avatar};
use super::open_buttons::{Help, open_buttons, open_script};
use super::page_shell::{escape, percent_encode, shell};
use super::slack_link::SLACK;
use crate::ids::UserId;
use crate::store::{AccountLinkError, LinkedAccount, PendingLink, SessionContext, now_ms};

/// A code that is wrong, expired, spent or another member's all read the same.
const REFUSED: &str = "that link code is not valid, or it has expired";
const MAX_CODE_CHARS: usize = 64;
/// Room for a code of at most [`MAX_CODE_CHARS`] in a JSON object, with slack for escapes.
pub(super) const BODY_LIMIT: usize = 1024;

pub(super) fn routes() -> Router<AppState> {
    Router::new()
        .route("/me/links/discord/complete", post(complete_discord))
        .route("/me/links/steam/complete", post(complete_steam))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
pub(super) struct CompleteBody {
    pub code: String,
}

async fn complete_discord(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    discord: Option<Extension<DiscordLinks>>,
    Json(body): Json<CompleteBody>,
) -> Result<Json<LinkedAccountDto>, ApiError> {
    let pending = take_pending(&state, ctx.user_id, DISCORD, &body.code).await?;
    let account = link_pending_discord(&state, &ctx, discord, pending).await?;
    Ok(Json(account.into()))
}

/// Links who the host of this server says the member is at Discord.
pub(super) async fn link_discord(
    state: &AppState,
    ctx: &SessionContext,
    discord: Option<Extension<DiscordLinks>>,
    who: Proven,
) -> Result<(), ApiError> {
    let pending = PendingLink {
        user_id: ctx.user_id,
        external_id: who.external_id,
        username: who.username,
        display_name: who.display_name,
        workspace: who.workspace,
        avatar_hash: who.avatar_hash,
    };
    link_pending_discord(state, ctx, discord, pending).await?;
    Ok(())
}

async fn link_pending_discord(
    state: &AppState,
    ctx: &SessionContext,
    discord: Option<Extension<DiscordLinks>>,
    pending: PendingLink,
) -> Result<LinkedAccount, ApiError> {
    let avatar = match (discord, pending.avatar_hash.as_deref()) {
        (Some(Extension(discord)), Some(hash)) => {
            discord.fetch_avatar(&pending.external_id, hash).await
        }
        _ => None,
    };
    let account = account_from(DISCORD, pending, avatar.is_some());
    save(state, ctx.user_id, &account).await?;
    store_avatar(state, ctx.user_id, avatar).await;
    // First, because nothing is claimed for somebody who still waits.
    super::joining::links_changed(state, ctx).await?;
    let held_back =
        crate::discord::import::claimed(state, ctx.user_id, &account.external_id).await?;
    if !held_back.is_empty() {
        tracing::info!(user = %ctx.user_id, roles = ?held_back, "an admin has to give these roles of a copied Discord server");
    }
    Ok(account)
}

async fn complete_steam(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Json(body): Json<CompleteBody>,
) -> Result<Json<LinkedAccountDto>, ApiError> {
    let pending = take_pending(&state, ctx.user_id, STEAM, &body.code).await?;
    let account = account_from(STEAM, pending, false);
    save(&state, ctx.user_id, &account).await?;
    Ok(Json(account.into()))
}

pub(super) async fn take_pending(
    state: &AppState,
    user_id: UserId,
    provider: &str,
    code: &str,
) -> Result<PendingLink, ApiError> {
    if code.chars().count() > MAX_CODE_CHARS {
        return Err(ApiError::NotFound(REFUSED));
    }
    state
        .store
        .take_link_handoff(user_id, code, provider)
        .await?
        .ok_or(ApiError::NotFound(REFUSED))
}

pub(super) fn account_from(
    provider: &str,
    pending: PendingLink,
    has_avatar: bool,
) -> LinkedAccount {
    let now = now_ms();
    LinkedAccount {
        provider: provider.to_owned(),
        external_id: pending.external_id,
        username: pending.username,
        display_name: pending.display_name,
        workspace: pending.workspace,
        linked_at: now,
        avatar_updated_at: has_avatar.then_some(now),
        share_activity: false,
    }
}

async fn save(state: &AppState, user_id: UserId, account: &LinkedAccount) -> Result<(), ApiError> {
    let saved = state.store.save_linked_account(user_id, account).await;
    saved.map_err(|error| link_error(&account.provider, error))
}

pub(super) fn link_error(provider: &str, error: AccountLinkError) -> ApiError {
    match (error, provider) {
        (AccountLinkError::Internal(error), _) => error.into(),
        (_, STEAM) => {
            ApiError::Conflict("that Steam account is already linked to someone else here")
        }
        (_, SLACK) => {
            ApiError::Conflict("that Slack account is already linked to someone else here")
        }
        _ => ApiError::Conflict("that Discord account is already linked to someone else here"),
    }
}

/// The code in groups of five, which is how a person reads one off a screen.
fn grouped(code: &str) -> String {
    code.as_bytes()
        .chunks(5)
        .map(|chunk| String::from_utf8_lossy(chunk))
        .collect::<Vec<_>>()
        .join("-")
}

const COPY_SCRIPT: &str = "<script>(function(){var b=document.getElementById('copy');\
if(!b||!navigator.clipboard)return;b.hidden=false;b.onclick=function(){\
navigator.clipboard.writeText(document.getElementById('code').textContent)\
.then(function(){b.textContent='Copied'}).catch(function(){})}})()</script>";

/// What the browser shows once the provider has approved: the way back into
/// the app of `member`, whose username the page names for whoever was only sent here.
pub(super) fn handoff_page(
    Service {
        name: provider,
        label,
        ..
    }: Service,
    code: &str,
    member: &str,
    origin: Option<&str>,
) -> String {
    let code_param = percent_encode(code);
    let server_param = origin
        .map(|origin| format!("&amp;server={}", percent_encode(origin)))
        .unwrap_or_default();
    let app = format!("slimm://{provider}-link?code={code_param}{server_param}");
    let web = format!("/app/#/link/{provider}?code={code_param}{server_param}");
    let place = origin.and_then(|origin| origin.split_once("://"));
    let place = place.map(|(_, host)| format!(" on {}", escape(host)));
    let inner = format!(
        "<h1>Finish in slim-m</h1>\
         <p>This links your {label} account to <strong>@{member}</strong>{place}.</p>\
         <p class=\"muted note\">Not you? Close this page. Give the code below to nobody.</p>\
         {open}\
         <p class=\"muted foot\">You can also paste this code in Settings, Connections.</p>\
         <p class=\"code\" id=\"code\">{grouped}</p>\
         <button class=\"btn\" id=\"copy\" type=\"button\" hidden>Copy code</button>\
         <p class=\"muted foot\">It works once, for ten minutes.</p>",
        open = open_buttons(Some(&app), &web, Help::PasteCode),
        grouped = grouped(code),
        member = escape(member),
        place = place.unwrap_or_default(),
    );
    shell(
        "Finish linking - slim-m",
        &inner,
        &format!("{}{COPY_SCRIPT}", open_script()),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    const DISCORD_LINK: Service = Service {
        name: "discord",
        label: "Discord",
        longest_code: 256,
    };

    #[test]
    fn the_page_says_whose_account_gets_the_link_and_to_keep_the_code() {
        let html = handoff_page(
            DISCORD_LINK,
            "ABCDE",
            "ada<b>",
            Some("https://chat.example"),
        );
        assert!(html.contains("to <strong>@ada&lt;b&gt;</strong> on chat.example."));
        assert!(html.contains("Give the code below to nobody."));
        assert!(html.contains(&open_script()));
        assert!(!html.contains("data-skips"), "the warning is never skipped");
    }

    #[test]
    fn the_page_carries_the_code_three_ways() {
        let html = handoff_page(DISCORD_LINK, "ABCDEFGHJKLMNPQRSTUVWXYZ2", "ada", None);
        assert!(html.contains("slimm://discord-link?code=ABCDEFGHJKLMNPQRSTUVWXYZ2"));
        assert!(html.contains("href=\"/app/#/link/discord?code=ABCDEFGHJKLMNPQRSTUVWXYZ2\""));
        assert!(html.contains("ABCDE-FGHJK-LMNPQ-RSTUV-WXYZ2"));
    }

    #[test]
    fn the_page_names_the_server_the_link_came_from() {
        let html = handoff_page(DISCORD_LINK, "ABCDE", "ada", Some("https://chat.example"));
        assert!(
            html.contains(
                "slimm://discord-link?code=ABCDE&amp;server=https%3A%2F%2Fchat.example\""
            )
        );
        assert!(
            html.contains("/app/#/link/discord?code=ABCDE&amp;server=https%3A%2F%2Fchat.example\"")
        );
    }

    #[test]
    fn the_steam_page_points_at_the_steam_link() {
        let steam = Service {
            name: "steam",
            label: "Steam",
            longest_code: 256,
        };
        let html = handoff_page(steam, "ABCDEFGHJKLMNPQRSTUVWXYZ2", "ada", None);
        assert!(html.contains("slimm://steam-link?code="));
        assert!(html.contains("your Steam account"));
    }

    #[test]
    fn grouping_a_short_tail_keeps_every_character() {
        assert_eq!(grouped("ABCDEFG"), "ABCDE-FG");
    }
}
