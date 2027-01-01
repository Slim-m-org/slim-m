// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The background watcher: every [`TICK`] it looks at LiveKit, the disk, the sweeps, the backup
//! status, the push relay and the module breaker, and opens or closes the matching alerts.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::time::{Duration, Instant};

use super::backup_status::BackupReport;
use super::watch::{self, LivekitWatch, SweepStanding};
use super::{AlertKind, Notifier};
use crate::http::FAILURE_LIMIT;
use crate::push::PushSender;
use crate::state::AppState;
use crate::store::{DATA_KEY_ALERT_SUBJECTS, SealOutcome, Store, now_ms};
use crate::sweeps::RECORDED_SWEEPS;
use crate::voice::VoiceService;

/// How often conditions are re-checked; the LiveKit grace period is measured in these.
const TICK: Duration = Duration::from_secs(30);
/// With nobody connected nobody watches the alerts, so only every this many ticks looks.
const QUIET_TICKS: u64 = 10;

/// The backup alert subjects beside the run itself (subject "").
const SEALING_PAUSED: &str = "sealing_paused";
const PROFILE_PICTURES: &str = "profile_pictures";
const PRE_UPDATE: &str = "pre_update";

/// The push relay alert subject for the key, beside the one for sends it never answered.
const RELAY_KEY: &str = "key";

/// The data key problems that are fixed on the machine itself, not in the app.
const HOST_DATA_KEY_SUBJECTS: [&str; 4] = ["volume", "stale_file", "stray_copies", "plain_copies"];

/// What the monitor needs from the process config.
#[derive(Debug, Clone)]
pub struct MonitorSettings {
    pub data_dir: PathBuf,
    pub backup_status_dir: Option<String>,
    pub min_disk_free_mb: u64,
    /// Somebody else runs the machine, so alerts only its operator can act on stay closed.
    pub managed: bool,
}

impl MonitorSettings {
    pub fn from_config(config: &crate::config::Config) -> Self {
        let data_dir = std::path::Path::new(&config.database_path)
            .parent()
            .filter(|dir| !dir.as_os_str().is_empty())
            .map_or_else(|| PathBuf::from("."), PathBuf::from);
        Self {
            data_dir,
            backup_status_dir: config.backup_status_dir.clone(),
            min_disk_free_mb: config.alert_min_disk_free_mb,
            managed: config.managed,
        }
    }
}

/// Watches for the conditions and keeps the alerts in step with them.
pub struct Monitor {
    notifier: Notifier,
    store: Store,
    voice: VoiceService,
    push: PushSender,
    media: crate::media::Media,
    dock: crate::http::dock::Dock,
    settings: MonitorSettings,
    livekit: LivekitWatch,
    /// The sentence each open alert carries, so a changed one is written again.
    open: HashMap<(AlertKind, String), String>,
    /// Conditions this process has confirmed closed, so only the first look writes a resolve.
    closed: HashSet<(AlertKind, String)>,
}

impl Monitor {
    pub fn new(state: &AppState, settings: MonitorSettings) -> Self {
        Self {
            notifier: Notifier::from_state(state),
            store: state.store.clone(),
            voice: state.voice.clone(),
            push: state.push.clone(),
            media: state.media.clone(),
            dock: state.dock.clone(),
            settings,
            livekit: LivekitWatch::default(),
            open: HashMap::new(),
            closed: HashSet::new(),
        }
    }

    /// One look at everything. `uptime` is how long this process has run.
    pub async fn tick(&mut self, now: i64, uptime: Duration) {
        let reachable = self.voice.probe_reachable().await;
        let livekit = self.livekit.observe(now, reachable);
        self.settle(AlertKind::Livekit, "", livekit).await;

        let disk = watch::disk_bytes(&self.settings.data_dir)
            .filter(|_| !self.settings.managed)
            .and_then(|(free, total)| {
                watch::disk_problem(free, total, self.settings.min_disk_free_mb)
            });
        self.settle(AlertKind::DiskLow, "", disk).await;

        self.settle_sweeps(now, uptime).await;

        let report = BackupReport::read(self.settings.backup_status_dir.as_deref());
        let backup = report.problem(now).filter(|_| !self.settings.managed);
        self.settle(AlertKind::Backup, "", backup).await;
        if let Some(paused) = self.sealing_paused(&report, now).await {
            self.settle(AlertKind::Backup, SEALING_PAUSED, paused).await;
        }
        let pictures = watch::unproven_pictures_problem(&self.media.unproven_profile_files());
        self.settle(AlertKind::Backup, PROFILE_PICTURES, pictures)
            .await;
        let uncopied = crate::db::pre_update::skipped_problem(&self.settings.data_dir)
            .filter(|_| !self.settings.managed);
        self.settle(AlertKind::Backup, PRE_UPDATE, uncopied).await;

        let relay = watch::relay_problem(self.push.relay_consecutive_failures());
        self.settle(AlertKind::PushRelay, "", relay).await;
        let key =
            watch::relay_key_problem(self.push.relay_standing()).filter(|_| !self.settings.managed);
        self.settle(AlertKind::PushRelay, RELAY_KEY, key).await;

        self.settle(
            AlertKind::PlainHttp,
            "",
            super::plain_http::SIGHTING.problem(now),
        )
        .await;

        self.settle_modules().await;
        self.settle_stalled().await;
        self.settle_failing().await;
        self.settle_data_key().await;
        super::settle_claim_requests(&self.notifier).await;
    }

    /// The problem while the seal sweep waits for room on the backup disk, or `None` when the
    /// media still to seal could not be sized, which leaves the alert as it is.
    async fn sealing_paused(&self, report: &BackupReport, now: i64) -> Option<Option<String>> {
        if !self.media.sealing().enabled() {
            return Some(None);
        }
        match crate::blob_seal_sweep::backup_room_shortfall(&self.store, report, now).await {
            Ok(shortfall) => {
                Some(shortfall.map(|(free, needed)| watch::sealing_paused_problem(free, needed)))
            }
            Err(err) => {
                tracing::warn!(error = %err, "could not size the media still to seal");
                None
            }
        }
    }

    /// Opens the data key alerts while their conditions last, and seals what the key now allows.
    async fn settle_data_key(&mut self) {
        match self.store.seal_identity_seed_if_recoverable().await {
            Ok(SealOutcome::Sealed) => tracing::info!("the server identity is now sealed"),
            Ok(_) => {}
            Err(err) => tracing::warn!(error = %err, "could not seal the server identity"),
        }
        let Ok(problems) = self.store.data_key_problems().await else {
            return;
        };
        for subject in DATA_KEY_ALERT_SUBJECTS {
            let problem = problems
                .iter()
                .find(|(open, _)| *open == subject)
                .filter(|_| !(self.settings.managed && HOST_DATA_KEY_SUBJECTS.contains(&subject)))
                .map(|(_, detail)| self.with_sealing_note(subject, detail));
            self.settle(AlertKind::DataKey, subject, problem).await;
        }
    }

    /// The volume alert says why blobs stay plain while sealing is asked for.
    fn with_sealing_note(&self, subject: &str, detail: &str) -> String {
        if subject == "volume" && self.media.sealing().wanted() {
            format!("{detail} {}", crate::blob_sealing::WAITING_NOTE)
        } else {
            detail.to_owned()
        }
    }

    async fn settle_sweeps(&mut self, now: i64, uptime: Duration) {
        let Ok(recorded) = self.store.sweep_statuses().await else {
            return;
        };
        let recorded = crate::sleep::excuse_the_sleep(recorded);
        for (name, interval) in RECORDED_SWEEPS {
            let last = recorded.iter().find(|sweep| sweep.name == name);
            let last = last.map(|sweep| sweep.last_run_at);
            let problem = match watch::sweep_standing(interval, last, now, uptime) {
                SweepStanding::Waiting => continue,
                SweepStanding::Fine => None,
                SweepStanding::Failing => {
                    Some(format!("The {name} sweep has not completed on schedule."))
                }
            };
            self.settle(AlertKind::SweepFailing, name, problem).await;
        }
    }

    /// A tripped breaker is raised where it trips; here it closes once the module runs again, not while a kept-on hook still fails.
    async fn settle_modules(&mut self) {
        let kind = AlertKind::ModuleBreaker.as_str();
        let Ok(subjects) = self.store.open_admin_alert_subjects(kind).await else {
            return;
        };
        let health = self.store.module_health().await.unwrap_or_default();
        for module_id in subjects {
            let streak = health
                .get(&module_id)
                .map_or(0, |h| h.consecutive_failures.max(h.hook_failures));
            if streak >= FAILURE_LIMIT {
                continue;
            }
            let running = match self.store.installed_module(&module_id).await {
                Ok(Some(module)) => module.enabled,
                Ok(None) => true,
                Err(_) => continue,
            };
            if running {
                self.notifier
                    .resolve(AlertKind::ModuleBreaker, &module_id)
                    .await;
            }
        }
    }

    /// Raised where the checks are stopped; here it closes once one of the module's checks finished again.
    async fn settle_stalled(&mut self) {
        let kind = AlertKind::ModuleStalled;
        let Ok(subjects) = self.store.open_admin_alert_subjects(kind.as_str()).await else {
            return;
        };
        for module_id in subjects {
            if matches!(self.store.installed_module(&module_id).await, Ok(None)) {
                self.dock.hooks().forget_stalls(&module_id);
            }
            if !self.dock.hooks().is_stalled(&module_id) {
                self.notifier.resolve(kind, &module_id).await;
            }
        }
    }

    /// Raised where the sender's failures are counted; closes once their run of them has ended,
    /// which it also has when it is old, the sender has left or the module changed.
    async fn settle_failing(&mut self) {
        let kind = AlertKind::ModuleFailing;
        self.store.module_senders().expire();
        let Ok(subjects) = self.store.open_admin_alert_subjects(kind.as_str()).await else {
            return;
        };
        let senders = self.store.module_senders();
        for module_id in subjects {
            for sender in senders.of(&module_id) {
                // The nil id stands for webhooks nobody holds, which is no member who could leave.
                if !sender.0.is_nil() && matches!(self.store.is_member(sender).await, Ok(false)) {
                    senders.drop_sender(&module_id, sender);
                }
            }
            if !senders.keeps_failing(&module_id) {
                self.notifier.resolve(kind, &module_id).await;
            }
        }
    }

    /// Moves the alert to match `problem`; the remembered state follows only a write that landed.
    async fn settle(&mut self, kind: AlertKind, subject: &str, problem: Option<String>) {
        let key = (kind, subject.to_owned());
        match problem {
            Some(detail) => match self.open.get(&key) {
                None => match self.notifier.try_raise(kind, subject, &detail).await {
                    Ok(()) => {
                        self.closed.remove(&key);
                        self.open.insert(key, detail);
                    }
                    Err(err) => warn_unsettled(kind, "raise", &err),
                },
                Some(written) if *written != detail && rewrites_changed_detail(kind, subject) => {
                    match self.notifier.try_refresh(kind, subject, &detail).await {
                        Ok(()) => {
                            self.open.insert(key, detail);
                        }
                        Err(err) => warn_unsettled(kind, "refresh", &err),
                    }
                }
                Some(_) => {}
            },
            None if !self.closed.contains(&key) => {
                match self.notifier.try_resolve(kind, subject).await {
                    Ok(()) => {
                        self.open.remove(&key);
                        self.closed.insert(key);
                    }
                    Err(err) => warn_unsettled(kind, "resolve", &err),
                }
            }
            _ => {}
        }
    }
}

/// Whether a new sentence for an open alert is worth a write: not for the ones that carry a number that moves every tick.
fn rewrites_changed_detail(kind: AlertKind, subject: &str) -> bool {
    matches!(kind, AlertKind::Backup | AlertKind::DataKey) || subject == RELAY_KEY
}

fn warn_unsettled(kind: AlertKind, action: &str, err: &anyhow::Error) {
    tracing::warn!(error = %err, kind = kind.as_str(), action, "admin alert write failed; retrying next tick");
}

fn is_look_due(connections: usize, ticks: u64) -> bool {
    connections > 0 || ticks.is_multiple_of(QUIET_TICKS)
}

/// Runs the monitor for the life of the process, first look after one [`TICK`].
pub fn spawn_monitor(state: AppState, settings: MonitorSettings) {
    let started = Instant::now();
    let mut monitor = Monitor::new(&state, settings);
    crate::blocking::detached(async move {
        let mut ticker = tokio::time::interval(TICK);
        ticker.tick().await;
        let mut ticks = 0_u64;
        loop {
            ticker.tick().await;
            ticks += 1;
            if !is_look_due(state.hub.connection_count(), ticks) {
                continue;
            }
            let _pass = crate::sleep::work::pass().await;
            monitor.tick(now_ms(), started.elapsed()).await;
        }
    });
}

#[cfg(test)]
mod tests {
    use super::{QUIET_TICKS, is_look_due};

    #[test]
    fn a_space_somebody_is_in_is_looked_at_every_tick_and_a_quiet_one_now_and_then() {
        assert!((1..=QUIET_TICKS).all(|tick| is_look_due(1, tick)));
        let quiet = (1..=2 * QUIET_TICKS).filter(|tick| is_look_due(0, *tick));
        assert_eq!(quiet.collect::<Vec<_>>(), [QUIET_TICKS, 2 * QUIET_TICKS]);
    }
}
