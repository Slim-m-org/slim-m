// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The background sweeps [`crate::run`] spawns: expired tokens, orphaned
//! attachments, canvas op compaction, stale voice calls and rings, and
//! message and call transcript retention. Split out of `lib.rs` to keep that file under the
//! review budget; every sweep here follows the same detached, best-effort,
//! wait-first model [`spawn_token_sweep`] documents once.
//!
//! Every sweep that touches storage records its own run in `sweep_status`
//! via [`record_sweep_run`], best-effort, so `GET /space/storage` can show an
//! operator when each last ran and roughly what it reclaimed.

#[cfg(test)]
mod asleep_tests;
mod canvas_viewers;
mod poll_ends;
#[cfg(test)]
mod tests;
mod voice;
mod voice_afk;
mod when_due;
pub use canvas_viewers::{
    flush_canvas_viewers, flush_canvas_viewers_at, spawn_canvas_viewer_flush,
};
pub use poll_ends::run_poll_end_sweep_pass;
pub(crate) use poll_ends::{spawn_poll_end_sweep, tell_poll_end};
pub use voice::run_call_history_sweep_pass;
pub(crate) use voice::{
    resume_running_calls, spawn_call_history_sweep, spawn_call_sweep, spawn_ring_sweep,
    spawn_room_sweep,
};
pub use voice::{
    sweep_stale_call_rings, sweep_stale_call_rings_at, sweep_stale_voice_calls,
    sweep_stale_voice_calls_at, sweep_voice_calls,
};
pub(crate) use voice_afk::spawn_afk_sweep;
pub use voice_afk::{afk_pass_at, afk_pass_for};
pub(crate) use when_due::{Ticks, due_at, spawn_when_due, spawn_while_busy};

use crate::sleep::work;
use crate::state::AppState;
use crate::{hub, media, store};

/// A cutoff for [`run_audit_log_sweep_pass`]; no background sweep runs it until the owner decides a retention.
pub const AUDIT_LOG_RETENTION_MS: i64 = 730 * 24 * 60 * 60 * 1000;

/// Deletes audit rows past [`AUDIT_LOG_RETENTION_MS`]; answers how many went.
pub async fn run_audit_log_sweep_pass(store: &store::Store) -> anyhow::Result<u64> {
    store
        .prune_audit_logs(store::now_ms() - AUDIT_LOG_RETENTION_MS)
        .await
}

/// The sweeps that record a run in `sweep_status`, with how often each one ticks.
///
/// Lives beside the intervals so the admin alerts, which read a missed run as a failing sweep,
/// cannot drift from the schedule.
pub(crate) const RECORDED_SWEEPS: [(&str, std::time::Duration); 9] = [
    ("token", TOKEN_SWEEP_INTERVAL),
    ("attachments", ATTACHMENT_SWEEP_INTERVAL),
    ("screen_stamps", ATTACHMENT_SWEEP_INTERVAL),
    ("canvas_ops", CANVAS_OP_SWEEP_INTERVAL),
    ("message_retention", MESSAGE_RETENTION_SWEEP_INTERVAL),
    ("call_transcripts", MESSAGE_RETENTION_SWEEP_INTERVAL),
    ("trial_accounts", TRIAL_SWEEP_INTERVAL),
    ("call_history", voice::CALL_HISTORY_SWEEP_INTERVAL),
    (
        "voice_sessions",
        crate::voice_session_sweeps::SWEEP_INTERVAL,
    ),
];

/// How often the sweep that is recorded under `name` looks for what is too old to keep.
pub(crate) fn retention_interval(name: &str) -> std::time::Duration {
    let recorded = RECORDED_SWEEPS.iter().find(|(sweep, _)| *sweep == name);
    // Only what is retried until it works is not on that list.
    recorded.map_or(UNLISTED_SWEEP_INTERVAL, |(_, interval)| *interval)
}

/// The least time between two starts for a sweep that is not in [`RECORDED_SWEEPS`].
const UNLISTED_SWEEP_INTERVAL: std::time::Duration = TOKEN_SWEEP_INTERVAL;

/// How often idle trial accounts are looked for; they go after a week, so hourly is plenty.
pub(crate) const TRIAL_SWEEP_INTERVAL: std::time::Duration =
    std::time::Duration::from_secs(60 * 60);

/// Records that a sweep just ran, for the operator-visible storage view at
/// `GET /space/storage`. Best-effort: a failure here is only ever logged,
/// never allowed to affect the sweep it is called from, since the sweep's
/// own work already committed before this runs.
pub(crate) async fn record_sweep_run(store: &store::Store, name: &str, reclaimed: i64) {
    if let Err(err) = store.record_sweep_run(name, reclaimed).await {
        tracing::warn!(error = %err, sweep = name, "failed to record sweep run status");
    }
}

/// Spawns one background sweep on the model every sweep in this file follows.
///
/// Detached and best-effort: a failed pass is logged where it failed and
/// retried on the next tick, never propagated, because nothing a request does
/// depends on it.
///
/// Wait-first: the leading `tick` waits out the interval rather than firing at
/// startup, so a container that crash-loops does not hammer the same delete on
/// every boot.
///
/// A combinator rather than six copies of the same five lines, because the
/// part worth not getting wrong is the shape and not the bodies. A sweep that
/// forgot the leading `tick` would run on every boot and nothing would say so;
/// written this way it cannot be forgotten. Each caller hands over a closure
/// rather than a future, since the pass runs again on every tick - the handles
/// these capture (`Store`, `Hub`, `VoiceService`, `Media`, `PushSender`) are
/// `Arc` clones, bar `Media`'s two owned `PathBuf`s - and that one is captured
/// only by the hourly and six-hourly sweeps, never the two-second ring.
pub(crate) fn spawn_sweep<F, Fut>(interval: std::time::Duration, pass: F)
where
    F: Fn() -> Fut + Send + 'static,
    Fut: std::future::Future<Output = ()> + Send + 'static,
{
    spawn_sweep_after(std::future::ready(interval), interval, pass);
}

/// How long a sweep that is already overdue at boot waits before its first pass.
///
/// Short rather than zero so a crash loop still gets its work done between crashes without
/// every boot starting a delete at once.
const OVERDUE_START_DELAY: std::time::Duration = std::time::Duration::from_secs(30);

/// [`spawn_sweep`] for a sweep that records its runs under `name`: the first pass is timed from
/// the recorded `last_run_at`, so a server that restarts more often than `interval` still
/// sweeps. A recent run or started pass keeps the crash-loop protection, so a pass that crashes
/// the process still waits its interval; an overdue or unrecorded one runs after [`OVERDUE_START_DELAY`].
pub(crate) fn spawn_recorded_sweep<F, Fut>(
    store: store::Store,
    name: &'static str,
    interval: std::time::Duration,
    pass: F,
) where
    F: Fn() -> Fut + Send + 'static,
    Fut: std::future::Future<Output = ()> + Send + 'static,
{
    let attempts = store.clone();
    let first = async move {
        let last_run_at = match store.last_sweep_activity(name).await {
            Ok(last) => last,
            Err(err) => {
                tracing::warn!(error = %err, sweep = name, "could not read the last sweep run");
                return interval;
            }
        };
        first_delay(last_run_at, store::now_ms(), interval)
    };
    spawn_sweep_after(first, interval, move || {
        let stamped = stamp_attempt(attempts.clone(), name);
        let running = pass();
        async move {
            stamped.await;
            running.await;
        }
    });
}

/// Stamps a pass as started, so a pass that crashes the process still waits its interval after the next boot.
async fn stamp_attempt(store: store::Store, name: &'static str) {
    if let Err(err) = store.record_sweep_attempt(name).await {
        tracing::warn!(error = %err, sweep = name, "could not stamp a sweep attempt");
    }
}

/// When the first pass is due given the last recorded run, if any.
fn first_delay(
    last_run_at: Option<i64>,
    now_ms: i64,
    interval: std::time::Duration,
) -> std::time::Duration {
    let at_least = crate::sleep::unless_woken(OVERDUE_START_DELAY);
    let Some(last) = last_run_at else {
        return at_least;
    };
    let elapsed = std::time::Duration::from_millis(now_ms.saturating_sub(last).max(0) as u64);
    interval.saturating_sub(elapsed).max(at_least).min(interval)
}

pub(crate) fn spawn_sweep_after<F, Fut>(
    first_delay: impl std::future::Future<Output = std::time::Duration> + Send + 'static,
    interval: std::time::Duration,
    pass: F,
) where
    F: Fn() -> Fut + Send + 'static,
    Fut: std::future::Future<Output = ()> + Send + 'static,
{
    let pass = move || -> Boxed<()> { Box::pin(pass()) };
    tokio::spawn(sweep_forever(
        Box::pin(first_delay),
        interval,
        Box::new(pass),
    ));
}

type Boxed<T> = std::pin::Pin<Box<dyn std::future::Future<Output = T> + Send>>;

/// Boxed, so that the binary holds this loop once and not once for every sweep.
async fn sweep_forever(
    first_delay: Boxed<std::time::Duration>,
    interval: std::time::Duration,
    pass: Box<dyn Fn() -> Boxed<()> + Send>,
) {
    let start = tokio::time::Instant::now() + first_delay.await;
    let mut ticker = tokio::time::interval_at(start, interval);
    loop {
        ticker.tick().await;
        let _pass = work::pass().await;
        let running = pass();
        running.await;
    }
}

/// Folds the write-ahead log back into the database file so it can shrink to its size limit.
async fn checkpoint_wal(store: &store::Store) {
    if let Err(err) = store.checkpoint_wal().await {
        tracing::warn!(error = %err, "WAL checkpoint failed");
    }
}

/// How often expired token rows are swept. Long, because nothing depends on
/// the rows going promptly: they are already refused by their own `expires_at`
/// checks, and this only reclaims the space and keeps the indexes over them
/// from growing without bound for the life of a deployment.
const TOKEN_SWEEP_INTERVAL: std::time::Duration = std::time::Duration::from_secs(6 * 60 * 60);

/// Long past any deletion still running in this process, so the sweep never races one.
pub(crate) const INTERRUPTED_PURGE_AFTER_MS: i64 = 10 * 60 * 1000;

/// Runs the token sweep in the background for the life of the process; see
/// [`spawn_sweep`] for the model all six follow.
pub(crate) fn spawn_token_sweep(state: AppState) {
    let store = state.store.clone();
    spawn_recorded_sweep(store, "token", TOKEN_SWEEP_INTERVAL, move || {
        let state = state.clone();
        async move {
            for cleared in run_token_sweep_pass(&state.store).await {
                crate::http::announce_cleared_account(&state, cleared).await;
            }
        }
    });
}

/// One pass of the token sweep, callable without the timer. The run is recorded only when every
/// deletion with a promised date worked, so that admins hear of one that keeps failing.
pub async fn run_token_sweep_pass(store: &store::Store) -> Vec<store::Cleared> {
    let mut promises_kept = true;
    let mut cleared = Vec::new();
    match store
        .finish_interrupted_account_purges(INTERRUPTED_PURGE_AFTER_MS)
        .await
    {
        Ok(purges) => {
            if purges.failed > 0 {
                promises_kept = false;
            }
            cleared = purges.cleared;
            if !cleared.is_empty() {
                tracing::info!(
                    finished = cleared.len(),
                    "finished interrupted account deletions"
                );
            }
        }
        Err(err) => {
            promises_kept = false;
            tracing::warn!(error = %err, "finishing interrupted account deletions failed");
        }
    }
    // A deleted account's Discord number is gone from the tables, and so from memory by now.
    store.forget_discord_numbers();
    // Same schedule and reasoning as the token sweep: a spent challenge grants nothing.
    match store.sweep_expired_totp_challenges().await {
        Ok(0) => {}
        Ok(swept) => tracing::info!(swept, "swept expired TOTP challenge rows"),
        Err(err) => tracing::warn!(error = %err, "TOTP challenge sweep failed"),
    }
    match store.sweep_debug_logs().await {
        Ok(0) => {}
        Ok(swept) => tracing::info!(swept, "swept expired debug logs"),
        Err(err) => {
            promises_kept = false;
            tracing::warn!(error = %err, "debug log sweep failed");
        }
    }
    match store.sweep_dead_invites().await {
        Ok(0) => {}
        Ok(swept) => tracing::info!(swept, "swept spent, expired and revoked invites"),
        Err(err) => tracing::warn!(error = %err, "invite sweep failed"),
    }
    if let Err(err) = store.sweep_portal_proofs().await {
        tracing::warn!(error = %err, "portal proof sweep failed");
    }
    match store.sweep_join_marks(store::now_ms()).await {
        Ok(0) => {}
        Ok(swept) => tracing::info!(swept, "swept what the join checks keep for a while"),
        Err(err) => {
            promises_kept = false;
            tracing::warn!(error = %err, "join check sweep failed");
        }
    }
    match store.sweep_login_throttle().await {
        Ok(0) => {}
        Ok(swept) => tracing::info!(swept, "swept stale login throttle rows"),
        Err(err) => tracing::warn!(error = %err, "login throttle sweep failed"),
    }
    match store.sweep_expired_tokens().await {
        Ok(swept) => {
            if swept.total() > 0 {
                tracing::info!(
                    access_tokens = swept.access_tokens,
                    refresh_tokens = swept.refresh_tokens,
                    dropped_refresh_tokens = swept.dropped_refresh_tokens,
                    ws_tickets = swept.ws_tickets,
                    "swept expired token rows"
                );
            }
            if promises_kept {
                record_sweep_run(store, "token", swept.total() as i64).await;
            }
        }
        Err(err) => tracing::warn!(error = %err, "token sweep failed"),
    }
    if let Err(err) = store.sweep_interactions().await {
        tracing::warn!(error = %err, "interaction sweep failed");
    }
    if let Err(err) = store.sweep_discord_extras().await {
        tracing::warn!(error = %err, "sweep of unsent Discord extras failed");
    }
    if let Err(err) = store.sweep_discord_channel_extras().await {
        tracing::warn!(error = %err, "sweep of extras without a channel failed");
    }
    if let Err(err) = store.refresh_query_statistics().await {
        tracing::warn!(error = %err, "refreshing the query statistics failed");
    }
    checkpoint_wal(store).await;
    cleared
}

/// How often an uploaded-but-never-attached attachment is swept. Uploading is
/// two-phase (bytes first, a message reference second), so an interrupted
/// compose leaves a real, if bounded, class of orphan this reclaims; see
/// `store::attachments` for the grace window and per-pass batch size.
const ATTACHMENT_SWEEP_INTERVAL: std::time::Duration = std::time::Duration::from_secs(60 * 60);

/// Runs the orphaned-attachment sweep in the background; see [`spawn_sweep`].
///
/// The database rows are removed first (inside the store call); this only
/// cleans up the backing files that removal freed, which is why it needs
/// `media` and not just `store`.
pub(crate) fn spawn_attachment_sweep(store: store::Store, media: media::Media) {
    spawn_profile_reconcile(store.clone(), media.clone());
    let sealing = media.clone();
    work::spawn("start_up", async move {
        sealing.uploads().seal_plain_sessions_at_startup().await
    });
    let sweep_store = store.clone();
    spawn_recorded_sweep(
        sweep_store,
        "attachments",
        ATTACHMENT_SWEEP_INTERVAL,
        move || {
            let store = store.clone();
            let media = media.clone();
            async move { run_attachment_sweep_pass(&store, &media).await }
        },
    );
}

/// Brings the profile pictures' rows in line with their files once at startup, since the next
/// attachment sweep can be an hour away and a crash that left a row behind always restarts here.
fn spawn_profile_reconcile(store: store::Store, media: media::Media) {
    work::spawn("start_up", async move {
        if let Err(err) = crate::profile_sweep::reconcile_profile_files(&store, &media).await {
            tracing::warn!(error = %err, "could not check the profile pictures at startup");
        }
    });
}

/// One pass of the orphaned-attachment sweep, callable without the timer.
///
/// Expired screen stamps go first, so the orphan sweep in the same pass reclaims their pictures.
pub async fn run_attachment_sweep_pass(store: &store::Store, media: &media::Media) {
    let stamp_cutoff = store::now_ms() - store::SCREEN_STAMP_TTL_MS;
    match store.sweep_screen_stamps(stamp_cutoff).await {
        Ok(swept) => {
            if swept > 0 {
                tracing::info!(count = swept, "swept expired screen stamps");
            }
            record_sweep_run(store, "screen_stamps", swept as i64).await;
        }
        Err(err) => tracing::warn!(error = %err, "screen stamp sweep failed"),
    }
    match store.sweep_orphaned_attachments().await {
        Ok(freed) => {
            if !freed.is_empty() {
                tracing::info!(count = freed.len(), "swept orphaned attachment rows");
            }
            record_sweep_run(store, "attachments", freed.len() as i64).await;
            for hex in freed {
                crate::blobs::release(store, media, &hex).await;
            }
        }
        Err(err) => tracing::warn!(error = %err, "attachment sweep failed"),
    }
    match crate::blobs::collect_garbage(store, media, std::time::SystemTime::now()).await {
        Ok(0) => {}
        Ok(count) => tracing::info!(count, "removed leaked attachment files"),
        Err(err) => tracing::warn!(error = %err, "attachment file scan failed"),
    }
    match media.uploads().sweep_expired(store::now_ms()).await {
        Ok(0) => {}
        Ok(count) => tracing::info!(count, "swept expired upload sessions"),
        Err(err) => tracing::warn!(error = %err, "upload session sweep failed"),
    }
    checkpoint_wal(store).await;
}

/// How often the canvas op log is compacted. Long, the same reasoning
/// [`TOKEN_SWEEP_INTERVAL`] gives: nothing depends on a `remove`, `clear` or
/// `restore` row going away promptly, this only bounds how far the log grows
/// for the life of a deployment. A read-triggered sweep (the analytics
/// sampling model) was considered and rejected: this is a real `DELETE` with
/// a cost proportional to what it reclaims, not a cheap read, and a channel
/// drawn in continuously but never read through whatever request would
/// trigger it would never be swept at all - the opposite of what bounding
/// growth needs.
const CANVAS_OP_SWEEP_INTERVAL: std::time::Duration = std::time::Duration::from_secs(6 * 60 * 60);

/// Runs the canvas op compaction sweep in the background; see [`spawn_sweep`].
pub(crate) fn spawn_canvas_op_sweep(store: store::Store) {
    let sweep_store = store.clone();
    spawn_recorded_sweep(
        sweep_store,
        "canvas_ops",
        CANVAS_OP_SWEEP_INTERVAL,
        move || {
            let store = store.clone();
            async move {
                match store.sweep_canvas_ops().await {
                    Ok(swept) => {
                        if swept.total() > 0 {
                            tracing::info!(
                                restores = swept.restores,
                                removes = swept.removes,
                                clears = swept.clears,
                                edits = swept.edits,
                                audit = swept.audit,
                                "compacted canvas op rows"
                            );
                        }
                        record_sweep_run(&store, "canvas_ops", swept.total() as i64).await;
                    }
                    Err(err) => tracing::warn!(error = %err, "canvas op sweep failed"),
                }
            }
        },
    );
}

/// How often the message retention window is applied. Long, the same
/// reasoning [`TOKEN_SWEEP_INTERVAL`] gives: a day-granularity setting has
/// no reason to be checked more often than this. A tick with nothing to prune
/// costs a config read and index probes, plus a read of the live messages of any
/// channel that sets its own window; see `retention_candidates`.
const MESSAGE_RETENTION_SWEEP_INTERVAL: std::time::Duration =
    std::time::Duration::from_secs(6 * 60 * 60);

/// Runs the message retention sweep in the background; see [`spawn_sweep`].
///
/// Unlike the other sweeps here, a pruned message is a state change a live
/// connection needs to see now, not merely reclaimed space, so this publishes
/// [`hub::MessageEvent::Deleted`] for every message the sweep touched before
/// reclaiming its freed attachment files.
pub(crate) fn spawn_message_retention_sweep(
    store: store::Store,
    media: media::Media,
    hub: hub::Hub,
) {
    let sweep_store = store.clone();
    let name = "message_retention";
    spawn_recorded_sweep(
        sweep_store,
        name,
        MESSAGE_RETENTION_SWEEP_INTERVAL,
        move || {
            let store = store.clone();
            let media = media.clone();
            let hub = hub.clone();
            async move { run_message_retention_sweep_pass(&store, &media, &hub).await }
        },
    );
}

/// Runs the call transcript retention sweep in the background; see [`spawn_sweep`].
pub(crate) fn spawn_transcript_retention_sweep(store: store::Store) {
    let sweep_store = store.clone();
    let name = "call_transcripts";
    spawn_recorded_sweep(
        sweep_store,
        name,
        MESSAGE_RETENTION_SWEEP_INTERVAL,
        move || {
            let store = store.clone();
            async move {
                run_transcript_retention_sweep_pass(&store).await;
            }
        },
    );
}

/// One pass of the transcript retention sweep, callable without the timer.
pub async fn run_transcript_retention_sweep_pass(store: &store::Store) -> u64 {
    match store.sweep_call_transcripts(store::now_ms()).await {
        Ok(removed) => {
            if removed > 0 {
                tracing::info!(
                    removed,
                    "deleted call transcripts past the retention window"
                );
            }
            record_sweep_run(store, "call_transcripts", removed as i64).await;
            removed
        }
        Err(err) => {
            tracing::warn!(error = %err, "call transcript retention sweep failed");
            0
        }
    }
}

/// One pass of the message retention sweep, callable without the timer.
pub async fn run_message_retention_sweep_pass(
    store: &store::Store,
    media: &media::Media,
    hub: &hub::Hub,
) {
    match store.sweep_message_retention().await {
        Ok(swept) => {
            let pruned_count = swept.pruned.len();
            if pruned_count > 0 || swept.ops_reclaimed > 0 {
                tracing::info!(
                    pruned = pruned_count,
                    ops_reclaimed = swept.ops_reclaimed,
                    "pruned messages past the retention window"
                );
            }
            record_sweep_run(store, "message_retention", pruned_count as i64).await;
            let removed = crate::message_removed::RemovedMessages::expired(swept);
            removed.announce_paced(store, hub, media).await;
        }
        Err(err) => tracing::warn!(error = %err, "message retention sweep failed"),
    }
}
