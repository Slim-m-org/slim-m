// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `/version`: what a server says about itself before anyone signs in. Split
//! out of `http.rs` when that file reached its 500-line ceiling.

use std::sync::{Mutex, MutexGuard, PoisonError};

use axum::Router;
use axum::extract::State;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use serde::Serialize;

use super::capability::Capability;
use super::error::ApiError;
use super::extract::{Json, READ, RateLimited};
use super::linked_services::{LinkedServices, owner_reset_url};
use super::portal_link::PortalLinks;
use super::{AppState, PROTOCOL_VERSION, build_id, capability, router};
use crate::host_line::HostLine;
use crate::store::JoinPolicy;

/// Layered on the router when `SLIMM_MANAGED` is set.
#[derive(Clone, Copy)]
pub struct Managed;

#[derive(Serialize)]
pub(crate) struct Version {
    /// The product, always "slim-m"; [`Self::space_name`] is what an admin names it.
    name: &'static str,
    /// This deployment's own name, shown in the channel list header.
    space_name: String,
    /// The Space's description, already public on the invite landing card;
    /// absent when the admin has not written one.
    #[serde(skip_serializing_if = "Option::is_none")]
    space_description: Option<String>,
    version: &'static str,
    /// Short git SHA of the build, so two deploys of one version differ.
    /// Absent when the build was not given one, never a placeholder.
    #[serde(skip_serializing_if = "Option::is_none")]
    build_id: Option<String>,
    protocol: u32,
    /// The add-on API level modules are checked against (decision 0100).
    addon_api: u32,
    push_enabled: bool,
    /// Whether this server is asking its push relay for a key right now, so `push_enabled` may turn
    /// true in a moment and a client should not say yet that push is missing.
    push_pending: bool,
    /// Whether creating an account here needs an invite code. Onboarding
    /// needs this before an account exists, so it rides on /version.
    invite_required: bool,
    /// Whether the first account has registered. Lets a client open an empty
    /// deployment on owner-claim wording; `invite_required` alone cannot, as
    /// it reads true before anyone has joined.
    claimed: bool,
    /// Whether registering here needs `SLIMM_CLAIM_TOKEN`: it is set and nobody owns the server yet.
    claim_token_required: bool,
    /// What a new account has to do here before it is in.
    join_checks: super::join_checks::AheadDto,
    /// Whether this deployment can search and attach GIFs at all (both
    /// `SLIMM_GIF_PROVIDER` and `SLIMM_GIF_API_KEY` are set). The same
    /// two-state shape as `push_enabled`: absent is meaningless here since
    /// this field always exists, so a client reads `false` as "no GIF picker
    /// on this deployment" rather than needing a third "unknown" state.
    gif_search_enabled: bool,
    /// When the space icon was set; here because `/space/settings` is admin-only.
    #[serde(skip_serializing_if = "Option::is_none")]
    icon_updated_at: Option<i64>,
    /// Whether this deployment unfurls pasted links into preview cards
    /// (`SLIMM_LINK_PREVIEWS` is set). Same two-state shape as
    /// `gif_search_enabled`: a client reads `false` as "do not ask this
    /// deployment for link previews".
    link_previews_enabled: bool,
    /// Whether calls work here at all (LiveKit is configured), so a client leaves out call settings.
    voice_enabled: bool,
    /// Whether members can link a Discord account here (all three
    /// `SLIMM_DISCORD_*` settings are set), so a client can hide the option.
    discord_link_enabled: bool,
    /// Whether members can link a Slack account here (all three
    /// `SLIMM_SLACK_CLIENT_*` and `SLIMM_SLACK_REDIRECT_URI` settings are set).
    slack_link_enabled: bool,
    /// Whether members can link Steam here (`SLIMM_STEAM_API_KEY` and
    /// `SLIMM_STEAM_REDIRECT_URI` are set), so a client can hide the option.
    steam_link_enabled: bool,
    /// Whether somebody else runs this machine (`SLIMM_MANAGED`), so a client leaves out hints only an operator can act on.
    managed: bool,
    /// Where the owner gets back in without a password, when the host of this server has a page for it.
    #[serde(skip_serializing_if = "Option::is_none")]
    owner_reset_url: Option<String>,
    /// Everything can be read and nothing changed; see `SLIMM_READ_ONLY`.
    read_only: bool,
    /// The tallest resolution a screen share may publish at. Enforcement is
    /// entirely client-side (see `client/packages/rtc/lib/src/screen_share_control.dart`),
    /// so every client - not only one with MANAGE_SERVER, which is all
    /// `GET /space/screen-share` allows - needs this before it can cap its
    /// own capture, the same reason `invite_required` rides on `/version`
    /// rather than staying behind `/space/settings`.
    screen_share_max_height: i64,
    /// The space's codec preference for outgoing video, on `/version` because
    /// every sender applies it, not only one with MANAGE_SERVER.
    video_codec_preference: &'static str,
    /// The space's cap on a video track's bitrate in kbps, 0 for none; on `/version` for the same reason.
    video_max_bitrate_kbps: i64,
    /// Whether members' microphones default to the stronger noise
    /// suppression, on `/version` for the reason `screen_share_max_height` is.
    strong_noise_suppression: bool,
    /// Whether calls have a soundboard, on `/version` so that every member's app hides the button.
    soundboard_enabled: bool,
    /// Whether hands can be raised in calls, on `/version` for the same reason.
    raised_hands_enabled: bool,
    /// Whether any member may create invites, on `/version` so a member's
    /// client can offer the action without reading admin settings.
    members_can_invite: bool,
    /// Whether the space lets an invite create passwordless trial accounts, on `/version` so the invite page can offer one.
    trial_accounts: bool,
    /// Whether the member list leaves bots out, on `/version` so every member's
    /// client can drop the section without reading admin settings.
    hide_bots_in_member_list: bool,
    /// Whether module badges show beside names in the member list, for everyone.
    module_member_badges: bool,
    /// Whether module sections show on profile cards, for everyone.
    module_profile_sections: bool,
    /// Whether voice messages show their transcripts, so a client hides the ones it already has once they are off.
    transcribe_voice_messages: bool,
    /// The space's server log mode, so every member's client keeps a longer debug log of its own while it is on.
    debug_logging: &'static str,
    /// Whether the canvas accepts a `clear_scoped` op. Always true on a build that has this field;
    /// a client reads its absence as an older server and falls back to its version number.
    canvas_scoped_clear: bool,
    /// Whether the canvas accepts `edge` objects, the connections between objects. A client hides
    /// the Connect tool when it is absent or false.
    canvas_edges: bool,
    /// Whether the canvas accepts `frame` objects and `props.frame_id`. A client hides the Frame
    /// tool when it is absent or false.
    canvas_frames: bool,
    /// Whether an edit of a note merges its props, so a restyle sends only what changed. A client
    /// hides the note style bar when it is absent or false.
    canvas_note_style: bool,
    /// Whether the server has canvas channels: the `canvas` kind, `canvas_enabled` and `voice_enabled` on a channel,
    /// `discard_canvas` on its update, and a `canvas_off` refusal on a closed board. A client reads its absence as an older server.
    canvas_channels: bool,
    /// The most options a poll may have. A client that finds it may also offer several votes;
    /// without it a poll has four options at most and one vote each.
    poll_max_options: usize,
    /// The largest single attachment upload the server accepts, in bytes, so a
    /// client can refuse an oversize pick before sending any of it.
    max_attachment_bytes: u64,
    /// The oldest client this deployment will keep serving, or `None` for no
    /// floor at all, which is the default and the ordinary case.
    ///
    /// The wire is additive, so an old client keeps working across a server
    /// upgrade; this is the one lever an operator has for the case where it
    /// genuinely cannot - a client with a data-loss bug, or one that reads a
    /// shape this server no longer sends. A client below it stops and offers
    /// to update rather than running against a server it cannot speak to.
    /// Being a floor rather than a nudge, it is deliberately awkward to set:
    /// see decision 0025.
    #[serde(skip_serializing_if = "Option::is_none")]
    min_client_version: Option<String>,
    /// The optional features this build serves, read off the router itself.
    /// See [`capability`] for why it is not a list kept by hand.
    capabilities: Vec<&'static str>,
    identity: ServerIdentityDto,
}

/// The capability list for this build, learnt at the start or on first ask, and kept.
///
/// Which routes are mounted is a property of the binary and of whether the operator closed the
/// Discord-compatible API, never of the request, so asking once for each is the whole answer; the
/// alternative is rebuilding the router on every unauthenticated `/version`.
static CAPABILITIES: [tokio::sync::OnceCell<Vec<&str>>; 2] =
    [const { tokio::sync::OnceCell::const_new() }; 2];

/// The router of a server that has just started, until the list was read off it. One of its own
/// for the list costs 26 ms and 9 MB for good.
static AT_HAND: [Mutex<Option<Router>>; 2] = [const { Mutex::new(None) }; 2];

const LEARNS_AFTER: std::time::Duration = std::time::Duration::from_millis(500);

/// [`capabilities`] read off the `router` a server has at hand. It waits until whoever woke the
/// server was answered, since it is a hundred requests' worth of work.
pub(crate) async fn learn_capabilities(state: AppState, router: Router) {
    let bots_are_off = state.hub.listening_bots().is_closed();
    *at_hand(bots_are_off) = Some(router);
    tokio::time::sleep(LEARNS_AFTER).await;
    capabilities(state).await;
}

fn at_hand(bots_are_off: bool) -> MutexGuard<'static, Option<Router>> {
    let router = &AT_HAND[usize::from(bots_are_off)];
    router.lock().unwrap_or_else(PoisonError::into_inner)
}

async fn capabilities(state: AppState) -> Vec<&'static str> {
    let bots_are_off = state.hub.listening_bots().is_closed();
    let learn = || {
        let from = at_hand(bots_are_off).take();
        capability_names(from.unwrap_or_else(|| router(state)))
    };
    let known = &CAPABILITIES[usize::from(bots_are_off)];
    known.get_or_init(learn).await.clone()
}

/// The `/version` capability list a router serves, as wire names.
///
/// Extracted as its own seam so a test can feed it a router that serves a
/// different set. `capabilities` above is then a trivial one-liner over the
/// real router, but the derivation, empty case included, is provable here
/// against a bare router where a hardcoded `["block", "report"]` would give
/// itself away.
pub async fn capability_names(router: Router) -> Vec<&'static str> {
    capability::served_by(router)
        .await
        .into_iter()
        .map(capability::Capability::wire_name)
        .collect()
}

/// The wire shape of [`crate::identity::ServerIdentity`]. Kept as a distinct
/// DTO (rather than deriving `Serialize` on the domain type itself) so the
/// domain module never has to think about base64 or hex, only bytes.
#[derive(Serialize)]
struct ServerIdentityDto {
    /// Standard base64 of the 32-byte Ed25519 public key. This, not
    /// `fingerprint`, is what a client should actually pin and compare
    /// byte-for-byte on every later connect.
    public_key: String,
    /// 32 lowercase hex characters (a truncated SHA-256 of the public key),
    /// with no separators, for a client to store or compare programmatically.
    fingerprint: String,
    /// The same fingerprint, split into eight 4-character hex groups, ready
    /// for the onboarding design's two-rows-of-four display.
    fingerprint_groups: Vec<String>,
    /// Four indices into the client's six-entry cursor colour palette
    /// (`AppCanvasColors.cursors`), deterministically derived from the
    /// fingerprint, for an at-a-glance colour strip alongside the hex.
    color_strip: [u8; 4],
}

/// Where a proof of an account elsewhere can come from on this server.
pub(super) type LinkSources = (
    Option<axum::Extension<super::linked_accounts::DiscordLinks>>,
    Option<axum::Extension<super::slack_link::SlackLinks>>,
    Option<axum::Extension<PortalLinks>>,
);

/// The services whose accounts are compared with copied people.
fn providers(is_offered: impl Fn(&str) -> bool) -> Vec<&'static str> {
    [super::linked_accounts::DISCORD, super::slack_link::SLACK]
        .into_iter()
        .filter(|service| is_offered(service))
        .collect()
}

/// What can be linked right now, by either way of proving an account.
pub(super) fn link_providers((discord, slack, portal): &LinkSources) -> Vec<&'static str> {
    providers(|service| {
        let has_own = match service {
            super::slack_link::SLACK => slack.is_some(),
            _ => discord.is_some(),
        };
        has_own || portal.as_ref().is_some_and(|it| it.0.offers(service))
    })
}

/// Build version, the wire-protocol envelope version a client negotiates,
/// whether this deployment can deliver push at all, what optional features it
/// serves, and the server's trust-on-first-use identity.
///
/// All of it is here rather than behind auth because onboarding needs it
/// before an account exists: someone choosing a LAN-only server should learn
/// their phone will not get notifications while they can still choose
/// differently, someone joining a server with no report or block route should
/// learn there is no recourse here before they commit, and the "connect by
/// address" flow shows the fingerprint before anyone has signed in. All of it
/// reveals deployment configuration only, never user data.
pub(super) async fn version(
    _limited: RateLimited<READ>,
    State(state): State<AppState>,
    (discord, slack, portal): LinkSources,
    steam: Option<axum::Extension<super::steam_link::SteamLinks>>,
    managed: Option<axum::Extension<Managed>>,
    claim: Option<axum::Extension<super::ClaimToken>>,
    line: Option<axum::Extension<HostLine>>,
) -> Result<Json<Version>, ApiError> {
    let links = LinkedServices {
        discord: discord.is_some(),
        slack: slack.is_some(),
        portal: portal.map(|axum::Extension(portal)| portal),
        steam: steam.is_some(),
        managed: managed.is_some(),
        claim: claim.is_some(),
        owner_reset_url: owner_reset_url(line.as_deref()),
    };
    answer(&state, &links).await.map(Json)
}

/// The body of `/version`, also for whoever answers it while this server sleeps.
pub(crate) async fn answer(state: &AppState, links: &LinkedServices) -> Result<Version, ApiError> {
    let identity = state.store.server_identity().await?;
    let landing = state.store.space_landing().await?;
    let video_limits = state.store.video_limits().await?;
    let display = state.store.module_display().await?;
    let claimed = state.store.is_bootstrapped().await?;
    let raised_hands_enabled = state.store.raised_hands_enabled().await?;
    let mut capabilities = capabilities(state.clone()).await;
    // An app from before the switch reads only this list, and would offer a hand that never goes up.
    if !raised_hands_enabled {
        capabilities.retain(|name| *name != Capability::RaisedHands.wire_name());
    }
    let offered = |service| links.portal.as_ref().is_some_and(|it| it.offers(service));
    let discord_link_enabled = links.discord || offered(super::linked_accounts::DISCORD);
    let slack_link_enabled = links.slack || offered(super::slack_link::SLACK);
    let to_link = providers(|service| match service {
        super::slack_link::SLACK => slack_link_enabled,
        _ => discord_link_enabled,
    });
    Ok(Version {
        name: "slim-m",
        space_name: state.store.deployment_name().await?,
        space_description: Some(landing.description).filter(|d| !d.is_empty()),
        version: env!("CARGO_PKG_VERSION"),
        build_id: build_id::current(),
        protocol: PROTOCOL_VERSION,
        addon_api: crate::module_runtime::ADDON_API,
        push_enabled: state.push.is_enabled(),
        push_pending: state.push.relay_standing() == crate::push::RelayStanding::Registering,
        invite_required: state.store.join_policy().await? == JoinPolicy::Invite,
        claimed,
        claim_token_required: links.claim && !claimed,
        join_checks: super::join_checks::ahead(state, to_link).await?,
        gif_search_enabled: state.gifs.is_enabled(),
        icon_updated_at: landing.icon_updated_at,
        link_previews_enabled: state.link_previews.is_enabled(),
        voice_enabled: state.voice.is_enabled(),
        discord_link_enabled,
        slack_link_enabled,
        steam_link_enabled: links.steam,
        managed: links.managed,
        owner_reset_url: links.owner_reset_url.clone(),
        read_only: state.hub.is_read_only(),
        screen_share_max_height: state.store.screen_share_max_height().await?,
        video_codec_preference: video_limits.codec.as_str(),
        video_max_bitrate_kbps: video_limits.max_bitrate_kbps,
        strong_noise_suppression: state.store.strong_noise_suppression().await?,
        soundboard_enabled: state.store.soundboard_enabled().await?,
        raised_hands_enabled,
        members_can_invite: state.store.members_can_invite().await?,
        trial_accounts: state.store.trial_accounts_enabled().await?,
        hide_bots_in_member_list: state.store.hide_bots_in_member_list().await?,
        module_member_badges: display.member_badges,
        module_profile_sections: display.profile_sections,
        transcribe_voice_messages: state.store.transcribe_voice_messages().await?,
        debug_logging: state.store.log_mode().await?.as_str(),
        canvas_scoped_clear: true,
        canvas_edges: true,
        canvas_frames: true,
        canvas_note_style: true,
        canvas_channels: true,
        poll_max_options: crate::store::MAX_OPTIONS,
        max_attachment_bytes: super::attachments::effective_attachment_max(state).await?,
        min_client_version: min_client_version(),
        capabilities,
        identity: ServerIdentityDto {
            public_key: BASE64.encode(identity.public_key()),
            fingerprint: identity.fingerprint_hex(),
            fingerprint_groups: identity.fingerprint_groups(),
            color_strip: identity.color_strip(),
        },
    })
}

/// `SLIMM_MIN_CLIENT_VERSION`, empty read as unset.
///
/// Read here rather than carried on [`AppState`] from [`crate::config::Config`],
/// unlike every other deployment setting: `AppState` is built literally at 157
/// sites across the integration tests, and threading one immutable string
/// through all of them buys nothing this read does not already give. It is
/// also the one setting whose right value is a property of the build being
/// deployed rather than of the deployment, so it belongs beside the version
/// it qualifies.
fn min_client_version() -> Option<String> {
    std::env::var("SLIMM_MIN_CLIENT_VERSION")
        .ok()
        .filter(|value| !value.trim().is_empty())
}
