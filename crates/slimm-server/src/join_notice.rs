// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The two pushes around letting people in: whoever may decide hears that somebody waits, and
//! whoever was let in hears that. Neither says why anybody waits (docs/join-checks.md).

use std::time::Duration;

use crate::ids::UserId;
use crate::notification_schedule::OffHoursState;
use crate::notifications::NotificationPreference;
use crate::permissions::Permissions;
use crate::presence::Visibility;
use crate::push::{AdminAlertPush, PushSender};
use crate::state::AppState;
use crate::store::{Store, now_ms};
use crate::sweeps::{Ticks, due_at, spawn_when_due};

const LOOK_EVERY: Duration = Duration::from_secs(5);

pub(crate) fn spawn_sweep(state: &AppState) {
    let (store, push) = (state.store.clone(), state.push.clone());
    let alarm = store.alarms.join_notice.clone();
    let looking = store.clone();
    let due = move || {
        let store = looking.clone();
        async move { due_at(store.next_join_notice_at(now_ms()).await) }
    };
    spawn_when_due(
        Ticks::after(LOOK_EVERY, LOOK_EVERY),
        alarm,
        due,
        move || {
            let (store, push) = (store.clone(), push.clone());
            async move {
                if let Err(err) = tell_waiting(&store, &push, now_ms()).await {
                    tracing::warn!(error = %err, "could not tell that somebody waits to be let in");
                }
            }
        },
    );
}

/// Tells those who may decide how many people wait at `now`, if a notice is due. Whoever is left
/// out for their quiet hours sees the count in the app and gets no push afterwards.
pub async fn tell_waiting(store: &Store, push: &PushSender, now: i64) -> anyhow::Result<()> {
    let Some(waiting) = store.claim_join_notice(now).await? else {
        return Ok(());
    };
    let recipients = open_to_a_notice(store, now).await?;
    if recipients.is_empty() {
        return Ok(());
    }
    let body = match waiting {
        1 => "Somebody waits to be let in.".to_owned(),
        n => format!("{n} people wait to be let in."),
    };
    let title = store.deployment_name().await?;
    push.notify_admin_alert(store.clone(), recipients, AdminAlertPush { title, body });
    Ok(())
}

/// Everybody who may let people in and wants to be disturbed at `now`.
async fn open_to_a_notice(store: &Store, now: i64) -> anyhow::Result<Vec<UserId>> {
    let deciding = store
        .admin_alert_recipients(Permissions::KICK_MEMBERS)
        .await?;
    let visibility = store.presence_visibility_many(&deciding).await?;
    let schedules = store.notification_schedules_for_users(&deciding).await?;
    let mut open = Vec::with_capacity(deciding.len());
    for user in deciding {
        let is_off_hours = schedules
            .get(&user)
            .is_some_and(|schedule| schedule.evaluate(now) != OffHoursState::OnHours);
        if is_off_hours || visibility.get(&user) == Some(&Visibility::Dnd) {
            continue;
        }
        if store.notification_preference(user).await? != Some(NotificationPreference::Nothing) {
            open.push(user);
        }
    }
    Ok(open)
}

/// Tells `users` that somebody let them in while they were most likely not looking.
pub(crate) async fn tell_let_in(state: &AppState, users: Vec<UserId>) {
    let name = match state.store.deployment_name().await {
        Ok(name) => name,
        Err(err) => {
            tracing::warn!(error = %err, "could not tell somebody that they were let in");
            return;
        }
    };
    let alert = AdminAlertPush {
        title: "You're in".to_owned(),
        body: format!("You can open {name} now."),
    };
    state
        .push
        .notify_admin_alert(state.store.clone(), users, alert);
}
