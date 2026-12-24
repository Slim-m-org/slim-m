// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! slim-m home server.
//!
//! The binary in `main.rs` is a thin wrapper; the server logic lives here as a
//! library so it can be exercised by integration tests.

pub mod admin_alerts;
mod attachment_text;
pub mod auth;
pub mod blob_rekey;
pub mod blob_seal_sweep;
pub mod blob_sealing;
pub mod blobs;
pub mod bot_ui;
pub mod call_audio;
pub mod call_history;
pub mod call_stats;
pub mod canvas_edge;
pub mod canvas_frame;
pub mod canvas_render;
pub mod canvas_text;
pub mod capacity;
pub(crate) mod code_fences;
pub mod code_runner;
mod command_suggestions;
pub mod components;
pub mod config;
pub mod cors;
pub mod crash_dumps;
mod damaged_cli;
pub mod data_key;
mod data_key_cli;
mod database_cli;
pub mod db;
pub mod discord;
pub mod emoji;
pub mod ephemeral;
pub mod export;
pub mod fd_limit;
mod forward_backfill;
mod forward_events;
pub(crate) mod hidden_chars;
pub mod http;
pub mod hub;
pub mod identity;
pub mod ids;
mod jobs;
mod lazy_client;
pub mod limits;
pub mod logging;
pub mod media;
mod mention_directness_backfill;
pub mod mentions;
pub mod module_runtime;
mod net_guard;
pub mod notifications;
mod one_task;
pub mod soundboard;
pub mod watch_player;
pub use notifications::notification_schedule;
pub mod form_files;
pub mod permissions;
pub mod presence;
mod private_files;
pub mod private_messages;
pub mod profile_sweep;
pub mod space_theme;
pub use presence::presence_activity;
pub use presence::typing;
pub use presence::viewing;
mod process_metrics;
pub mod push;
pub mod ratelimit;
mod read_announce;
pub mod room_cleanup;
pub mod serve;
mod sidecar_url;
pub mod sleep;
pub mod state;
pub mod store;
mod sweeps;
pub mod totp;
pub mod tts;
pub mod voice;
pub mod voice_notify;
mod voice_session_sweeps;

pub use attachment_text::WORKER_ARG as PDF_WORKER_ARG;
pub use attachment_text::{Limit, PdfParse, PdfWorker, TextExtractor, run_pdf_worker};
pub use damaged_cli::open_damaged;
pub use data_key_cli::{KeyCheck, check_data_key, export_data_key};
pub use database_cli::{change_data_key, export_database, unseal_database};
pub mod voice_transcripts;
pub use private_files::release_private_files;
pub use sweeps::{
    afk_pass_at, flush_canvas_viewers, flush_canvas_viewers_at, run_attachment_sweep_pass,
    run_audit_log_sweep_pass, run_message_retention_sweep_pass, run_poll_end_sweep_pass,
    run_token_sweep_pass, run_transcript_retention_sweep_pass, spawn_canvas_viewer_flush,
    sweep_stale_call_rings, sweep_stale_call_rings_at, sweep_stale_voice_calls,
    sweep_stale_voice_calls_at, sweep_voice_calls,
};
pub use voice_session_sweeps::{
    close_stale_sessions, reconcile_on_startup, reopen_deferred, retry_deferred_reopens,
};

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;

/// Prints this deployment's identity fingerprint where its operator can read
/// it, as the same five words a client shows when a pinned key changes.
///
/// A client that sees the key change asks the person to check it with whoever
/// runs the server, so the operator needs a copy to read aloud. It is public
/// information by construction - every client that connects is handed it - so
/// logging it discloses nothing. Generating the keypair on the first call is
/// also why this runs here: the line doubles as the record of when a
/// deployment's identity was established.
async fn log_server_identity(store: &store::Store) -> anyhow::Result<()> {
    let identity = store.server_identity().await?;
    tracing::info!(
        fingerprint = %identity.fingerprint_words().join(" "),
        "server identity; a client whose pinned key changed shows these words, so read them out"
    );
    Ok(())
}

/// Applies `SLIMM_SPACE_NAME` to a new database; a name the settings page would refuse stops the start.
async fn name_new_space(store: &store::Store, name: Option<&str>) -> anyhow::Result<()> {
    let Some(name) = name else { return Ok(()) };
    let name = http::validate_space_name(name).map_err(|_| {
        anyhow::anyhow!(
            "SLIMM_SPACE_NAME is not a name a Space can have: 1 to 64 visible characters"
        )
    })?;
    if store.name_new_space(name).await? {
        tracing::info!("the new Space is named from SLIMM_SPACE_NAME");
    }
    Ok(())
}

/// Says so, loudly, while the deployment has no administrator yet.
///
/// The first account to register claims the deployment: it is granted the
/// admin role and seeds `@everyone` and a general channel. Until that
/// happens the invite gate is skipped entirely, because there is nobody to
/// issue an invite. So between `docker compose up` and the operator getting
/// round to registering, whoever reaches `/auth/register` first becomes the
/// permanent administrator - and the stack is already publicly reverse-proxied
/// by then.
///
/// That window is short and usually harmless, but it is invisible, which is
/// the part worth fixing. An operator who reads their own startup log should
/// not have to learn this from the source.
async fn warn_if_unclaimed(store: &store::Store, token_set: bool) -> anyhow::Result<()> {
    if !store.is_bootstrapped().await? && !token_set {
        tracing::warn!(
            "this deployment has no administrator yet; the first account to \
             register claims it, so register yours before sharing the address"
        );
    }
    Ok(())
}

/// Loads configuration, opens the embedded database (running migrations), and
/// serves the HTTP surface until a shutdown signal.
pub async fn run() -> anyhow::Result<()> {
    let config = config::Config::from_env_with_key()?;
    let task = one_task::OneTask::asked(&config)?;
    if task == Some(one_task::OneTask::Check) {
        // Its answer has the standard output for itself, and it leaves no log file behind.
        init_tracing_to_stderr();
        return one_task::check(&config).await;
    }
    let logging = logging::install(&logging::LogSettings::from_config(&config))?;
    let served = match task {
        Some(_) => one_task::migrate(&config).await,
        None => serve(config, logging).await,
    };
    if let Err(error) = &served {
        tracing::error!(error = format!("{error:#}"), "server stopped");
    }
    // The file writer is a detached thread that dies with the process, taking unwritten lines.
    tokio::task::spawn_blocking(|| logging.flush()).await?;
    served
}

async fn serve(
    mut config: config::Config,
    logging: &'static logging::Logging,
) -> anyhow::Result<()> {
    log_copy::trace::now("the server begins");
    let left = sleep::begin(&config)?;
    let handed_down = sleep::handed_down(&config)?;
    let control = sleep::handed_down_control(&config)?;
    if handed_down
        .as_ref()
        .is_some_and(serve::Listener::is_without_addresses)
    {
        // Whoever holds that socket names the caller's address, or all would share one limit.
        config.trust_proxy_hops = config.trust_proxy_hops.max(1);
    }
    logging.spawn_drop_report();
    http::panic_guard::install_hook();
    if crash_dumps::allowed() {
        tracing::warn!(
            "SLIMM_CRASH_DUMPS is on: a crash can leave the server's memory on this host"
        );
    }
    // Before the database is touched, so a bad origin list leaves nothing half done.
    let cors = cors::CorsPolicy::new(&config)?;
    for warning in sidecar_url::livekit_warnings(&config) {
        tracing::warn!("{warning}; a later release will refuse to start");
    }
    let fd_limit = fd_limit::raise();
    log_fd_limit(fd_limit);
    let database = db::open_settled(&config).await?;
    log_copy::trace::now("the database is open");

    let store = store::Store::new(database.pool)
        .with_encrypted_modules(database.encrypted)
        .with_modules_off(database.modules_off)
        .with_avatars_dir(std::path::Path::new(&config.attachments_dir).join("avatars"));
    let allow_new_key = std::env::var("SLIMM_DATA_KEY_ALLOW_NEW").is_ok_and(|v| v == "1");
    let inputs = data_key::source::KeyInputs {
        env_key: config.data_key.as_deref(),
        key_file: config.data_key_file.as_deref(),
        database_path: &config.database_path,
        sealed_rows_exist: store.has_sealed_secrets().await?,
        allow_new: allow_new_key,
    };
    let loaded =
        data_key::source::resolve(&inputs, async |key| store.probe_sealed_rows(key).await).await?;
    zeroize::Zeroize::zeroize(&mut config.data_key);
    tracing::info!(source = %loaded.source.describe(), "data key loaded");
    db::snapshot::spawn(&config, loaded.key.clone(), database.encrypted);
    let store = store
        .with_data_key(loaded.key)
        .with_key_origin(store::KeyOrigin::of(
            &config,
            loaded.source,
            loaded.stale_file,
        ));
    let store = match &config.modules_dir {
        Some(dir) => store.with_modules_dir(dir.into()),
        None => store,
    };
    blob_rekey::finish(&store, &config.attachments_dir).await?;
    store.admit_data_key(allow_new_key).await?;
    store.seal_totp_secrets().await?;
    if let Some(identity) = store.reconcile_identity_seed(allow_new_key).await? {
        tracing::warn!(
            fingerprint = %identity.fingerprint_hex(),
            "the data key could not open the sealed server identity, so the server has a new one; \
             members must re-pin this fingerprint"
        );
    }
    logging.set_mode(store.log_mode().await?);
    tracing::info!(mode = logging.mode().as_str(), dir = ?logging.dir(), "server logging");
    log_server_identity(&store).await?;
    store.seal_identity_seed_if_recoverable().await?;
    warn_if_unclaimed(&store, config.claim_token.is_some()).await?;
    name_new_space(&store, config.space_name.as_deref()).await?;
    if let Err(error) = http::rekey_stored_reactions(&store).await {
        tracing::warn!(
            ?error,
            "could not fold reaction keys; reactions with and without U+FE0F stay apart"
        );
    }
    let moving = store.clone();
    sleep::work::spawn("start_up", async move { moving.move_the_rest().await });
    let twins = store.settle_old_discord_numbers().await?;
    if twins > 0 {
        tracing::info!(twins, "places and roles got a Discord number of their own");
    }
    sweeps::spawn_token_sweep(store.clone());
    let (media, state) = blob_sealing::media_for(&config, &store).await?;
    tracing::info!(state = state.as_str(), "blob sealing");
    let sealing = media.sealing().clone();
    blob_sealing::spawn_blob_sealing_gate(store.clone(), sealing, config.blob_sealing);
    blob_seal_sweep::spawn_blob_seal_sweep(
        store.clone(),
        media.clone(),
        blob_seal_sweep::SweepSettings {
            bytes_per_sec: config.blob_sweep_bytes_per_sec,
            backup_status_dir: config.backup_status_dir.clone(),
        },
    );
    if let Some(files) = media.second_files() {
        files.spawn_sweep();
    }
    export::spawn_export_sweep(store.clone(), media.clone());
    forward_backfill::spawn_forward_backfill(store.clone(), media.clone());
    mention_directness_backfill::spawn_mention_directness_backfill(store.clone());
    attachment_text::spawn_attachment_text_sweep(store.clone(), media.clone());
    log_copy::trace::now("keys, media and the first sweeps are there");
    let auth = auth::Auth::new(config.hash_concurrency)?;
    let hub = hub::Hub::new();
    if config.read_only {
        hub.set_read_only();
        tracing::warn!("SLIMM_READ_ONLY is on: everything can be read and nothing changed");
    }
    if !config.discord_api {
        hub.listening_bots().close();
        tracing::info!("bots written for Discord cannot connect, because SLIMM_DISCORD_API is off");
    }
    tracing::info!(
        trust_proxy_hops = config.trust_proxy_hops,
        "rate limits key on the TCP peer unless SLIMM_TRUST_PROXY_HOPS names the proxies in front"
    );
    let proxies = ratelimit::ProxyTrust::from_setting(config.trusted_proxies.as_deref())
        .map_err(anyhow::Error::msg)?;
    let limiter = ratelimit::RateLimiter::with_proxy_trust(config.trust_proxy_hops, proxies);
    let push = push::PushSender::new(&config)?;
    let voice = voice::VoiceService::new(&config)?;
    sweeps::spawn_call_sweep(store.clone(), voice.clone(), hub.clone());
    sweeps::spawn_canvas_viewer_flush(hub.clone());
    store.close_orphaned_call_transcripts().await?;
    let gifs = http::gifs::GifSearch::new(&config)?;
    let link_previews =
        http::link_preview::LinkPreviews::new(&config, store.link_preview_image_key().await?);
    link_previews.set_override(store.link_previews_override().await?);
    let dock = http::dock::Dock::new(&config);
    let code_runner = code_runner::CodeRunner::new(&config)?;
    let call_audio = call_audio::CallAudio::new(config.listener_settings()?);
    let tts = tts::TtsService::of(&call_audio, voice.clone(), hub.clone());
    let discord_imports = discord::import::Imports::new(&config);
    let state = state::AppState {
        store,
        auth,
        hub,
        limiter,
        push,
        voice,
        media,
        gifs,
        link_previews,
        dock,
        code_runner,
        call_audio,
        tts,
        discord_imports,
        client_downloads: http::get_app::ClientDownloads::new(),
    };
    log_copy::trace::now("the state is there");
    sleep::restore(&state, &config, left).await;
    http::module_compat::disable_incompatible(&state).await;
    jobs::spawn_promised_deletions(&state);
    let _module_events = jobs::spawn_unless_read_only(&state, &config);
    private_files::spawn_release(state.clone());
    if let Some(runner) = state.dock.host_run() {
        runner
            .client
            .set_deployment(state.store.connector_deployment_id().await?);
    }
    http::connector_host::spawn_monitor(state.clone());
    voice_session_sweeps::reconcile_on_startup(&state.store, &state.voice, &state.hub).await;
    let _call_audio = call_audio::runtime::spawn(state.clone());
    http::spawn_voice_access_watch(state.clone());
    let steam = http::steam_link::SteamLinks::new(&config)?;
    if let Some(steam) = &steam {
        http::steam_presence::spawn(state.clone(), steam.clone());
    }
    log_copy::trace::now("everything else runs");
    let push = state.push.clone();
    let listener = sleep::listener(&config, handed_down).await?;
    let router = http::router(state.clone());
    let router = match state.media.second_files() {
        Some(files) => router.layer(axum::middleware::from_fn_with_state(
            files.clone(),
            http::load_limits::files_kept,
        )),
        None => router,
    };
    log_copy::trace::now("the router is made");
    tokio::spawn(http::learn_capabilities(state.clone(), router.clone()));
    let mut router = router
        .layer(axum::Extension(http::BackupStatusDir(
            config.backup_status_dir.clone(),
        )))
        .layer(axum::Extension(http::ServerLogsDir(
            logging.dir().map(std::path::Path::to_path_buf),
        )));
    let discord = http::linked_accounts::DiscordLinks::new(&config)?;
    let links = http::LinkedServices {
        discord: discord.is_some(),
        steam: steam.is_some(),
        managed: config.managed,
        claim: config.claim_token.is_some(),
    };
    if let Some(discord) = discord {
        router = router.layer(axum::Extension(discord));
    }
    if let Some(steam) = steam {
        router = router.layer(axum::Extension(steam));
    }
    if let Some(token) = &config.claim_token {
        router = router.layer(axum::Extension(http::ClaimToken::new(token)));
    }
    if config.managed {
        router = router.layer(axum::Extension(http::Managed));
    }
    let app = cors.apply(router);
    tracing::info!(addr = %listener, version = env!("CARGO_PKG_VERSION"), "slim-m server listening");

    let max_connections = fd_limit.map_or(serve::MAX_CONNECTIONS, |limit| {
        limit.connection_cap(serve::MAX_CONNECTIONS)
    });
    // Last, because a supervisor takes an answer there for a server that is ready.
    let (door, sleeper) = sleep::listen(&state, &config, (control, links))?;
    log_copy::trace::now("ready");
    let ends = (door, shutdown_signal(), push.finish_up());
    let ended = serve::serve(listener, app, ends, max_connections).await?;
    if ended == serve::Ended::Asleep {
        sleeper.finished().await;
    }
    Ok(())
}

fn log_fd_limit(limit: Option<fd_limit::FdLimit>) {
    let Some(limit) = limit else {
        return;
    };
    tracing::info!(
        inherited = limit.inherited,
        soft = limit.soft,
        hard = limit.hard,
        "open file limit"
    );
    if limit.connection_cap(hub::MAX_CONNECTIONS) < hub::MAX_CONNECTIONS {
        tracing::warn!(
            soft = limit.soft,
            "the open file limit is too low for the live connection cap; raise the container's nofile ulimit"
        );
    }
}

/// Imports a directory of images as custom emoji, printing a line per file.
///
/// Reads the same `SLIMM_`-prefixed configuration [`run`] does and opens the
/// same database, data key and blob directory through the same wiring, so an
/// operator points it at a deployment by running it where the server runs, and
/// what it writes is sealed and recorded exactly as an upload would be. It is
/// safe to run against a live server: SQLite in WAL mode takes concurrent
/// writers from separate processes, and every emoji is its own transaction.
///
/// Errors if any file did not end up as an emoji, so a script sees a non-zero
/// exit rather than having to parse the report.
pub async fn import_emoji(dir: &std::path::Path) -> anyhow::Result<()> {
    init_tracing_to_stderr();
    let config = config::Config::from_env_with_key()?;
    let (store, media) = blob_sealing::open_for_tool(&config).await?;

    let report = emoji::import::import_directory(&store, &media, dir).await?;
    print!("{report}");

    if !report.is_clean() {
        anyhow::bail!(
            "{} of {} files are not emoji",
            report.unimported(),
            report.files.len()
        );
    }
    Ok(())
}

/// Clears a member's second factor straight in the database, for an operator
/// who has file access and no administrator able to sign in.
///
/// Does what `DELETE /admin/users/{id}/totp` does: removes the factor and its
/// recovery codes, revokes every session, and writes a `totp_cleared` audit row
/// with no actor, since nobody was signed in. Safe beside a running server for
/// the same reason [`import_emoji`] is.
pub async fn clear_totp(username: &str) -> anyhow::Result<()> {
    init_tracing_to_stderr();
    let config = config::Config::from_env_with_key()?;
    let pool = db::open(&config).await?;
    let store = store::Store::new(pool);

    let Some(user_id) = store.live_user_id_by_username(username).await? else {
        anyhow::bail!("no account is named {username:?}");
    };
    match store.clear_totp_factor(None, user_id).await {
        Ok(revoked) => {
            println!(
                "cleared two-factor for {username}; signed out {} session(s)",
                revoked.len()
            );
            Ok(())
        }
        Err(store::TotpError::NotEnrolled) => {
            anyhow::bail!("{username:?} has no two-factor authentication to clear")
        }
        Err(other) => anyhow::bail!("could not clear two-factor for {username:?}: {other:?}"),
    }
}

/// Connects to the local server and confirms `/healthz` returns 200. Used by the
/// container image's healthcheck, since distroless has no shell.
pub async fn healthcheck() -> anyhow::Result<()> {
    // Through Config, so the probe cannot disagree with what the server bound.
    let port = config::Config::from_env()?.port;

    let mut stream = TcpStream::connect(("127.0.0.1", port)).await?;
    stream
        .write_all(b"GET /healthz HTTP/1.0\r\nHost: localhost\r\n\r\n")
        .await?;

    let mut response = Vec::new();
    stream.read_to_end(&mut response).await?;
    let response = String::from_utf8_lossy(&response);

    if response.starts_with("HTTP/1.0 200") || response.starts_with("HTTP/1.1 200") {
        Ok(())
    } else {
        anyhow::bail!("health check failed: unexpected response")
    }
}

/// Sends logs to stderr instead of stdout.
///
/// The import subcommand prints a machine-readable report on stdout, and at a
/// non-default `SLIMM_LOG` the query logs interleave with it, so anything
/// parsing that report reads corrupted input. Serving keeps stdout, which is
/// what a container's log collector expects.
fn init_tracing_to_stderr() {
    use tracing_subscriber::EnvFilter;
    let filter = EnvFilter::try_from_env("SLIMM_LOG").unwrap_or_else(|_| EnvFilter::new("info"));
    tracing_subscriber::fmt()
        .with_env_filter(filter)
        .with_writer(std::io::stderr)
        .init();
}

/// Resolves on Ctrl-C or SIGTERM so the container stops cleanly.
async fn shutdown_signal() {
    let ctrl_c = async {
        tokio::signal::ctrl_c()
            .await
            .expect("install Ctrl-C handler");
    };

    #[cfg(unix)]
    let terminate = async {
        tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
            .expect("install SIGTERM handler")
            .recv()
            .await;
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }

    tracing::info!("shutdown signal received, stopping");
    http::log_what_is_left();
}
