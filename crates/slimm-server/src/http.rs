// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! HTTP surface: liveness, version, the auth routes, and the message routes. The
//! WebSocket routes are added as the protocol is built.

use std::time::Duration;

use axum::http::StatusCode;
use axum::{Extension, Router, routing::get};
use tower_http::timeout::{RequestBodyTimeoutLayer, TimeoutLayer};
use tower_http::trace::TraceLayer;

pub use crate::state::{AppState, Services};
use finish_writes::finish_writes;
use load_limits::{
    BODY_READ_TIMEOUT, INFLIGHT_WAIT, MAX_INFLIGHT_REQUESTS, MAX_INFLIGHT_UPLOADS, REQUEST_TIMEOUT,
    SLOW_BODY_TIMEOUT, cap_inflight, liveness_route,
};

mod admin_alerts;
pub mod admin_audit;
mod analytics;
mod app_commands;
mod apps;
mod asset_response;
mod attachment_compress;
mod attachment_ids;
mod attachment_limit;
mod attachment_original;
mod attachment_preview;
pub(crate) mod attachment_range;
mod attachment_uploads;
mod attachment_voice;
mod attachments;
pub(crate) use attachments::sniffable;
mod auth;
mod bot_announce;
mod bot_commands;
pub(crate) mod bot_emoji;
mod bot_look;
mod bot_ui;
mod bots;
pub mod build_id;
mod canvas;
mod claim_token;
mod data_key;
mod download_slots;
mod own_pictures;
mod proxy_hint;
pub(crate) mod storage_room;
pub mod uplink_test;
mod upload_drain;
mod upload_errors;
use canvas::{canvas_media_slots, canvas_object_locks, canvas_purge};
pub mod capability;
mod categories;
mod category_mutes;
mod category_order;
mod category_overwrites;
mod category_sight;
mod channels;
use channels::{
    channel_notification_prefs, channel_order, channel_permissions, channel_retention,
    channel_slow_mode, channel_validation,
};
mod code_runs;
mod connector_gate;
pub mod connector_host;
mod connector_runs;
mod connectors;
mod debug_logs;
mod device_client_info;
mod dms;
pub mod dock;
pub(crate) mod embeds;
mod emoji;
mod emoji_limit;
mod ephemeral_anchor;
mod ephemeral_files;
mod ephemeral_messages;
mod ephemeral_report;
mod error;
mod escalation;
mod extract;
mod first_overwrites;
mod front_page;
pub mod get_app;
pub mod gifs;
mod group_dms;
mod screen_stamps;
pub(crate) mod soundboard;
pub(crate) use crate::hidden_chars;
pub use claim_token::ClaimToken;
pub(crate) use linked_services::LinkedServices;
pub(crate) use space::validate_name as validate_space_name;
pub use version::{Managed, capability_names};
pub(crate) use version::{answer as version_answer, learn_capabilities};
mod connector_limited;
mod form_choices;
mod identity_proof;
pub(crate) mod in_process;
mod interaction_forms;
mod interactions;
mod invite_page;
mod invites;
mod join_checks;
mod join_gate;
pub mod join_requests;
mod joining;
mod link_handoff;
pub mod link_preview;
mod link_proof;
pub mod linked_accounts;
mod linked_avatar;
mod linked_services;
mod manager_limited;
mod member_permissions;
mod members;
mod participant;
pub mod portal_link;
pub mod slack_link;
pub mod steam_api;
pub mod steam_link;
pub mod steam_presence;
use members::{
    member_activity, member_last_online, member_nicknames, member_removal, member_voice,
    members_bulk, members_list,
};
mod messages;
pub(crate) use messages::message_mentions::reply_ping_target;
use messages::{
    message_components, message_dto, message_enrich, message_mentions, message_validation,
    messages_bulk, messages_bulk_window,
};
mod diagnostics;
mod direct_route;
mod discord_rights;
mod metrics;
mod module_breaker;
pub(crate) mod module_call_audio;
mod module_caller;
mod module_commands;
pub mod module_compat;
pub(crate) mod module_events;
pub(crate) mod module_hooks;
pub(crate) mod module_host;
mod module_logs;
mod module_mentions;
mod module_net;
mod module_output_fit;
mod module_panels;
pub mod module_rooms;
mod module_run;
pub(crate) mod module_schedule;
mod module_slot_cache;
mod module_slot_nodes;
mod module_slots;
pub(crate) mod module_timers;
pub(crate) mod new_account;
pub(crate) mod scene_refresh;
pub use canvas::canvas_export::hold_export_slot;
pub use canvas::canvas_render::{
    hold_render_slots, set_picture_budget, set_render_deadline, try_hold_render_slots,
};
pub use members::hold_removal_places;
pub(crate) use members::{AtOnce, log_what_is_left};
pub(crate) use messages::message_layouts::{PieceDto, dtos as layout_dtos};
pub(crate) use module_breaker::FAILURE_LIMIT;
pub use module_events::{EventConsumer, spawn_module_events};
pub use module_schedule::run_due as run_scheduled_modules;
pub use module_timers::run_due as run_module_timers;
pub use reactions::rekey_stored_reactions;
pub use scene_refresh::run_due as run_scene_refreshes;
pub use server_logs::ServerLogsDir;
pub use storage::BackupStatusDir;
pub use thread_care::bring_in;
pub use voice::voice_access::{evict_who_lost_access, spawn_voice_access_watch};
pub(crate) use voice::voice_grants::standing as call_standing;
pub use web_app_messages::{
    IDLE_MS as WEB_APP_MESSAGE_IDLE_MS, sweep_at as sweep_web_app_messages_at,
};
mod channel_read;
pub mod finish_writes;
mod link_preview_removal;
pub mod load_limits;
mod module_permissions;
mod module_poster;
mod notification_schedule;
mod overwrite_changes;
mod overwrites;
mod page_shell;
pub mod panic_guard;
mod picked;
mod pins;
mod polls;
mod post_commit;
mod presence;
mod push;
mod reaction_emoji;
pub(crate) mod read_only;
pub(crate) use channels::channel_is_gone;
pub(crate) use joining::profile_changed;
pub(crate) use messages::announce_deletion;
pub(crate) use messages::message_forwards::publish_cascaded;
pub(crate) use module_rooms::end_channel as end_module_rooms;
pub(crate) use reaction_emoji::reaction_key;
pub(crate) use threads::notify_reply;
mod reactions;
mod read_states;
mod read_sync;
mod reauth;
mod recovery;
mod reports;
mod role_ladder;
mod role_list;
mod roles;
use roles::{role_preview, role_reorder};
mod call_stats;
mod claim_requests;
mod data_exports;
mod discord_claims;
mod discord_imports;
mod download_links;
mod favorites;
mod history_copy;
mod hold_music;
mod hosted_link;
mod hosted_move;
mod imported_people;
mod media_compression;
pub(crate) mod private_threads;
mod request_trace;
mod route_timing;
mod safety;
mod saved_messages;
mod scene_limits;
mod search;
mod search_dates;
mod server_logs;
mod session_revocation;
mod sign_in_alert;
mod slack_imports;
mod slow_store;
mod space;
mod space_afk;
mod space_banner;
mod space_encrypted_calls;
mod space_icon;
mod space_link_previews;
mod space_owner;
pub(crate) use space_owner::turn_of_owner;
mod space_setup;
mod space_themes;
mod space_video_limits;
mod space_voice_commands;
mod still_picture;
mod storage;
mod surface_lock;
mod surface_state;
mod sync;
mod sync_ops;
mod thread_care;
mod threads;
mod totp;
mod transport_check;
mod user_avatars;
mod user_banners;
mod user_look;
mod user_notes;
mod user_status;
mod users;
mod version;
mod viewable_message;
mod voice;
pub(crate) use bot_ui::use_call_control;
pub(crate) use invites::{invite_code_key, may_see_invite, sees_every_invite};
pub(crate) use voice::voice_transcription::{continue_always, resume_always};
use voice::{
    voice_call_audio, voice_calls, voice_encryption, voice_keys, voice_notify_prefs, voice_ring,
    voice_rooms, voice_transcription, voice_transcripts, voice_tts, voice_webhook,
};
pub mod trial_accounts;
mod waiting;
mod watch_seek;
mod watch_session;
pub(crate) mod web_app_messages;
mod web_apps;
pub mod web_relay;
pub(crate) mod webhook_pictures;
mod webhooks;
mod webhooks_admin;
mod welcome;
mod write_refusal;
pub(crate) mod ws;

pub(crate) use asset_response::{PictureAddress, only_as_download};
pub(crate) use emoji::image_of as emoji_image;
pub(crate) use extract::user_limit_key;
pub(crate) use own_pictures::OwnPicture;
pub(crate) use space_banner::banner_response as space_banner_image;
pub(crate) use space_icon::icon_response as space_icon_image;
pub(crate) use user_avatars::avatar_of;
pub(crate) use user_banners::banner_of;

/// The wire-protocol envelope version a client negotiates on connect. Bumped
/// only for a breaking change to the envelope; additive changes keep it.
pub(crate) const PROTOCOL_VERSION: u32 = 1;

/// Wraps `router` so a panicking handler answers 500 and the process keeps
/// serving; see [`panic_guard`]. Public so a test can wrap a route that panics.
pub fn guard_panics<S: Clone + Send + Sync + 'static>(router: Router<S>) -> Router<S> {
    router
        .layer(axum::middleware::from_fn(panic_guard::mark_request))
        .layer(panic_guard::catch_layer())
}

/// Builds the router over the shared application state.
///
/// The trailing `TraceLayer` is given a `make_span_with` that labels its span
/// by the matched route *template* (`MatchedPath`), never the raw request
/// URI `TraceLayer::new_for_http()` records by default. Several routes carry
/// a caller-controlled credential in the path itself - most pressingly
/// `/webhooks/{webhook_id}/{token}`, whose token is a bearer credential in
/// plaintext - and the default span would write it into every debug-level
/// log line. `route_timing::record` already reads `MatchedPath` the same way
/// for the same reason (unbounded cardinality from a caller-supplied id or
/// search term), and the template is strictly more useful in a log besides:
/// "which route" beats "which exact URL" for grepping. See
/// `docs/decisions/0030-incoming-webhooks.md`'s "Leak" section.
pub fn router(state: AppState) -> Router {
    router_with_slow_body_timeout(state, SLOW_BODY_TIMEOUT)
}

/// [`router`] with the timeout of the large-JSON-body routes spelled out, so a test need not wait minutes.
pub fn router_with_slow_body_timeout(state: AppState, slow_body_timeout: Duration) -> Router {
    tracing::debug!("building the routes");
    // Fresh per call, like `state.limiter`; see `route_timing`'s own doc.
    let route_timings = route_timing::RouteTimings::new();
    let uploads = attachments::upload_routes()
        .merge(diagnostics::transfer_routes())
        .merge(slack_imports::part_routes(&state))
        .route_layer(axum::middleware::from_fn(route_timing::record))
        .layer(Extension(route_timings.clone()));
    let uploads = cap_inflight(uploads, MAX_INFLIGHT_UPLOADS, INFLIGHT_WAIT)
        .layer(TimeoutLayer::with_status_code(
            StatusCode::GATEWAY_TIMEOUT,
            state.media.upload_timeout(),
        ))
        .layer(RequestBodyTimeoutLayer::new(BODY_READ_TIMEOUT))
        .layer(axum::middleware::from_fn(upload_drain::drain_unread_body));
    let slow_bodies = Router::new()
        .merge(emoji::bulk_routes())
        .merge(dock::package_routes())
        .merge(space_themes::publish_routes())
        .route_layer(axum::middleware::from_fn_with_state(
            state.clone(),
            admin_audit::record,
        ))
        .route_layer(axum::middleware::from_fn(route_timing::record))
        .layer(Extension(route_timings.clone()));
    let slow_bodies = finish_writes(slow_bodies, slow_body_timeout);
    let slow_bodies = cap_inflight(slow_bodies, MAX_INFLIGHT_REQUESTS, INFLIGHT_WAIT)
        .layer(TimeoutLayer::with_status_code(
            StatusCode::GATEWAY_TIMEOUT,
            slow_body_timeout,
        ))
        .layer(RequestBodyTimeoutLayer::new(BODY_READ_TIMEOUT))
        .layer(axum::middleware::from_fn(upload_drain::drain_unread_body));
    let app = Router::new()
        .route("/version", get(version::version))
        .merge(identity_proof::routes())
        .merge(admin_audit::routes())
        .merge(debug_logs::routes())
        .merge(analytics::routes())
        .merge(attachment_limit::routes())
        .merge(emoji_limit::routes())
        .merge(media_compression::routes())
        .merge(module_schedule::routes())
        .merge(module_call_audio::routes())
        .merge(module_rooms::routes())
        .merge(web_apps::routes())
        .merge(module_hooks::routes())
        .merge(channel_retention::routes())
        .merge(space_themes::routes())
        .merge(apps::routes())
        .merge(auth::routes())
        .merge(canvas::routes())
        .merge(canvas_media_slots::routes())
        .merge(canvas_object_locks::routes())
        .merge(canvas_purge::routes())
        .merge(categories::routes())
        .merge(category_mutes::routes())
        .merge(category_order::routes())
        .merge(category_overwrites::routes())
        .merge(channel_notification_prefs::routes())
        .merge(channels::routes())
        .merge(channel_order::routes())
        .merge(channel_permissions::routes())
        .merge(diagnostics::ping_routes())
        .merge(direct_route::routes())
        .merge(dock::routes())
        .merge(connectors::routes())
        .merge(connector_runs::routes())
        .merge(module_panels::routes())
        .merge(module_slots::routes())
        .merge(emoji::routes())
        .merge(soundboard::routes())
        .merge(screen_stamps::routes())
        .merge(invites::routes())
        .merge(front_page::routes())
        .merge(invite_page::routes())
        .merge(get_app::routes())
        .merge(space_link_previews::routes())
        .merge(server_logs::routes())
        .merge(space_setup::routes())
        .merge(members::routes())
        .merge(new_account::routes())
        .merge(member_permissions::routes())
        .merge(member_activity::routes())
        .merge(member_last_online::routes())
        .merge(member_nicknames::routes())
        .merge(member_removal::routes())
        .merge(member_voice::routes())
        .merge(members_bulk::routes())
        .merge(messages::routes())
        .merge(messages_bulk::router())
        .merge(messages_bulk_window::router())
        .merge(metrics::routes())
        .merge(code_runs::routes())
        .merge(module_commands::routes())
        .merge(module_permissions::routes())
        .merge(overwrites::routes())
        .merge(presence::routes())
        .merge(reactions::routes())
        .merge(push::routes())
        .merge(notification_schedule::routes())
        .merge(link_preview_removal::routes())
        .merge(pins::routes())
        .merge(call_stats::routes())
        .merge(hold_music::routes())
        .merge(saved_messages::routes())
        .merge(favorites::routes())
        .merge(recovery::routes())
        .merge(reports::routes())
        .merge(roles::routes())
        .merge(role_reorder::routes())
        .merge(role_preview::routes())
        .merge(safety::routes())
        .merge(data_exports::routes())
        .merge(claim_requests::routes())
        .merge(discord_claims::routes())
        .merge(discord_imports::routes())
        .merge(hosted_move::routes())
        .merge(slack_imports::routes(&state))
        .merge(imported_people::routes())
        .merge(history_copy::routes())
        .merge(download_links::routes())
        .merge(dms::routes())
        .merge(group_dms::routes())
        .merge(search::routes())
        .merge(space::routes())
        .merge(join_gate::routes())
        .merge(join_checks::routes())
        .merge(join_requests::routes())
        .merge(waiting::routes())
        .merge(space_banner::routes())
        .merge(space_afk::routes())
        .merge(space_encrypted_calls::routes())
        .merge(space_video_limits::routes())
        .merge(space_icon::routes())
        .merge(totp::routes())
        .merge(storage::routes())
        .merge(admin_alerts::routes())
        .merge(data_key::routes())
        .merge(uplink_test::routes())
        .merge(sync::routes())
        .merge(read_states::routes())
        .merge(private_threads::routes())
        .merge(thread_care::routes())
        .merge(threads::routes())
        .merge(bots::routes())
        .merge(bot_announce::routes())
        .merge(app_commands::routes())
        .merge(bot_look::routes())
        .merge(bot_commands::routes())
        .merge(bot_ui::routes())
        .merge(ephemeral_messages::routes())
        .merge(interactions::routes())
        .merge(interaction_forms::routes())
        .merge(message_components::routes())
        .merge(voice::routes())
        .merge(voice_call_audio::routes())
        .merge(voice_transcription::routes())
        .merge(voice_tts::routes())
        .merge(voice_transcripts::routes())
        .merge(voice_calls::routes())
        .merge(voice_encryption::routes())
        .merge(voice_keys::routes())
        .merge(voice_ring::routes())
        .merge(voice_notify_prefs::routes())
        .merge(voice_rooms::routes())
        .merge(voice_webhook::routes())
        .merge(watch_session::routes())
        .merge(webhooks::routes())
        .merge(webhooks_admin::routes())
        .merge(polls::routes())
        .merge(users::routes())
        .merge(members_list::routes())
        .merge(user_notes::routes())
        .merge(gifs::routes())
        .merge(link_preview::routes())
        .merge(linked_accounts::routes())
        .merge(attachments::routes())
        // Matched routes only, like the timing layer below; see `admin_audit`.
        .route_layer(axum::middleware::from_fn_with_state(
            state.clone(),
            admin_audit::record,
        ))
        // Only applies to a route above, once matched; see `route_timing`.
        .route_layer(axum::middleware::from_fn(route_timing::record))
        // Outer to the line above, so its `Extension` is on the request already.
        .layer(Extension(route_timings));
    let app = finish_writes(app, REQUEST_TIMEOUT)
        .layer(axum::middleware::from_fn(slow_store::answer_in_time));
    // Bounded, and the socket and the liveness probe are deliberately outside this.
    let app = cap_inflight(app, MAX_INFLIGHT_REQUESTS, INFLIGHT_WAIT)
        .layer(TimeoutLayer::with_status_code(
            StatusCode::GATEWAY_TIMEOUT,
            REQUEST_TIMEOUT,
        ))
        .layer(RequestBodyTimeoutLayer::new(BODY_READ_TIMEOUT))
        .merge(uploads)
        .merge(slow_bodies)
        .merge(liveness_route())
        .merge(ws::routes())
        // Outermost of the matched routes, so a refused write reaches nothing behind it.
        .route_layer(axum::middleware::from_fn_with_state(
            state.clone(),
            read_only::gate,
        ));
    let native = guard_panics(app)
        // Route-template span labeling; see this function's own doc comment.
        .fallback(request_trace::unmatched)
        .layer(
            TraceLayer::new_for_http()
                .make_span_with(request_trace::make_span)
                .on_request(request_trace::QuietOnRequest::default())
                .on_response(request_trace::QuietOnResponse::default()),
        )
        .layer(axum::middleware::from_fn_with_state(
            state.clone(),
            transport_check::observe,
        ))
        .with_state(state.clone());
    crate::discord::mount(native, state)
}
