// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Operator alerts for holders of `MANAGE_SERVER`: LiveKit down, a full disk, a failing sweep,
//! a stale backup, a tripped module breaker, a module whose checks run out of time or keep failing for one member, a push relay that stopped answering, plain-http callers from
//! outside the local network a data key that is not safely stored and members who ask for their old accounts.
//!
//! Each condition is one row (kind plus subject) that opens, stays one row while it lasts, and
//! recovers. Opening tells the in-app clients over the hub and pushes at most once per kind per
//! [`PUSH_WINDOW_MS`]; recovering pushes a notice only when the opening was pushed. Policy
//! lives in docs/decisions/0108-admin-alerts.md.

pub mod backup_status;
mod claim_requests;
mod monitor;
pub mod plain_http;
pub mod watch;

pub(crate) use claim_requests::settle as settle_claim_requests;
pub use monitor::{Monitor, MonitorSettings, spawn_monitor};

use crate::hub::{Event, Hub};
use crate::permissions::Permissions;
use crate::push::{AdminAlertPush, PushSender};
use crate::store::{AdminAlert, Raised, Store, now_ms};

/// One push per kind in this window, however often the condition flaps.
pub const PUSH_WINDOW_MS: i64 = 6 * 60 * 60 * 1000;

/// How long a recovered alert stays in the list.
pub const RECOVERED_VISIBLE_MS: i64 = 24 * 60 * 60 * 1000;

/// The conditions an operator hears about.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum AlertKind {
    Livekit,
    DiskLow,
    SweepFailing,
    Backup,
    ModuleBreaker,
    ModuleStalled,
    ModuleFailing,
    PushRelay,
    PlainHttp,
    DataKey,
    ClaimRequests,
    DiscordLink,
}

impl AlertKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Livekit => "livekit_unreachable",
            Self::DiskLow => "disk_low",
            Self::SweepFailing => "sweep_failing",
            Self::Backup => "backup",
            Self::ModuleBreaker => "module_breaker",
            Self::ModuleStalled => "module_stalled",
            Self::ModuleFailing => "module_failing",
            Self::PushRelay => "push_relay",
            Self::PlainHttp => "plain_http",
            Self::DataKey => "data_key",
            Self::ClaimRequests => "claim_requests",
            Self::DiscordLink => "discord_link",
        }
    }

    const fn title(self) -> &'static str {
        match self {
            Self::Livekit => "Voice server unreachable",
            Self::DiskLow => "Disk space is low",
            Self::SweepFailing => "A background job is failing",
            Self::Backup => "Backup needs attention",
            Self::ModuleBreaker => "A module was turned off",
            Self::ModuleStalled => "A module's checks run out of time",
            Self::ModuleFailing => "A module keeps failing for one member",
            Self::PushRelay => "Push relay is failing",
            Self::PlainHttp => "Plain http from the internet",
            Self::DataKey => "The data key needs attention",
            Self::ClaimRequests => "Somebody asks for their old messages",
            Self::DiscordLink => "Discord sync needs attention",
        }
    }

    /// Who can do something about it.
    pub(crate) const fn needs(self) -> Permissions {
        match self {
            Self::ClaimRequests => Permissions::ADMINISTRATOR,
            _ => Permissions::MANAGE_SERVER,
        }
    }

    /// Whether its end is news. A question that was answered is only over.
    const fn recovers(self) -> bool {
        !matches!(self, Self::ClaimRequests)
    }

    /// Whether somebody with these rights sees `alert` in the list.
    pub(crate) fn is_shown(alert: &AdminAlert, rights: Permissions) -> bool {
        let asks = Self::ClaimRequests;
        alert.kind != asks.as_str() || alert.resolved_at.is_none() && rights.contains(asks.needs())
    }
}

/// The handles an alert needs, so the module breaker and the monitor share one path.
#[derive(Clone)]
pub struct Notifier {
    store: Store,
    hub: Hub,
    push: PushSender,
}

impl Notifier {
    pub fn new(store: Store, hub: Hub, push: PushSender) -> Self {
        Self { store, hub, push }
    }

    pub fn from_state(state: &crate::state::AppState) -> Self {
        Self::new(state.store.clone(), state.hub.clone(), state.push.clone())
    }

    /// Opens the condition, logging a failed write. See [`Self::try_raise`].
    pub async fn raise(&self, kind: AlertKind, subject: &str, detail: &str) {
        if let Err(err) = self.try_raise(kind, subject, detail).await {
            tracing::warn!(error = %err, kind = kind.as_str(), "could not raise an admin alert");
        }
    }

    /// Closes the condition, logging a failed write. See [`Self::try_resolve`].
    pub async fn resolve(&self, kind: AlertKind, subject: &str) {
        if let Err(err) = self.try_resolve(kind, subject).await {
            tracing::warn!(error = %err, kind = kind.as_str(), "could not resolve an admin alert");
        }
    }

    /// Opens the condition. A condition that is already open changes nothing visible.
    pub async fn try_raise(
        &self,
        kind: AlertKind,
        subject: &str,
        detail: &str,
    ) -> anyhow::Result<()> {
        let now = now_ms();
        let raised = self
            .store
            .raise_admin_alert(kind.as_str(), subject, detail, now)
            .await?;
        if matches!(raised, Raised::Opened) {
            self.hub.publish(Event::AdminAlertsChanged);
            self.push_if_allowed(kind, subject, kind.title(), detail, now)
                .await;
        }
        Ok(())
    }

    /// Rewrites the text of an alert that stays open and tells open apps to refetch it, with no new push.
    pub async fn try_refresh(
        &self,
        kind: AlertKind,
        subject: &str,
        detail: &str,
    ) -> anyhow::Result<()> {
        let now = now_ms();
        let raised = self
            .store
            .raise_admin_alert(kind.as_str(), subject, detail, now)
            .await?;
        self.hub.publish(Event::AdminAlertsChanged);
        if matches!(raised, Raised::Opened) {
            self.push_if_allowed(kind, subject, kind.title(), detail, now)
                .await;
        }
        Ok(())
    }

    /// Closes the condition and, when its opening was pushed, says it recovered.
    pub async fn try_resolve(&self, kind: AlertKind, subject: &str) -> anyhow::Result<()> {
        let now = now_ms();
        let resolved = self
            .store
            .resolve_admin_alert(kind.as_str(), subject, now)
            .await?;
        if let Some(resolved) = resolved {
            self.hub.publish(Event::AdminAlertsChanged);
            if resolved.notified && kind.recovers() {
                let title = format!("Recovered: {}", kind.title());
                self.push_to_recipients(kind, &title, &resolved.alert.detail)
                    .await;
            }
        }
        Ok(())
    }

    async fn push_if_allowed(
        &self,
        kind: AlertKind,
        subject: &str,
        title: &str,
        body: &str,
        now: i64,
    ) {
        match self
            .store
            .claim_admin_alert_push(kind.as_str(), subject, now, PUSH_WINDOW_MS)
            .await
        {
            Ok(true) => self.push_to_recipients(kind, title, body).await,
            Ok(false) => {}
            Err(err) => tracing::warn!(error = %err, "could not claim an admin alert push"),
        }
    }

    async fn push_to_recipients(&self, kind: AlertKind, title: &str, body: &str) {
        if !self.push.is_enabled() {
            return;
        }
        match self.store.admin_alert_recipients(kind.needs()).await {
            Ok(recipients) if !recipients.is_empty() => self.push.notify_admin_alert(
                self.store.clone(),
                recipients,
                AdminAlertPush {
                    title: title.to_owned(),
                    body: body.to_owned(),
                },
            ),
            Ok(_) => {}
            Err(err) => tracing::warn!(error = %err, "could not list admin alert recipients"),
        }
    }
}
