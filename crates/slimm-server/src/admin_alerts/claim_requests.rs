// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The alert that members ask for their old accounts. It names nobody: the push and the list
//! reach more places than the page where the requests are answered.

use super::{AlertKind, Notifier};

const KIND: AlertKind = AlertKind::ClaimRequests;

/// Moves the alert to what waits now. A failure is logged; the next look tries again.
pub(crate) async fn settle(notifier: &Notifier) {
    if let Err(err) = try_settle(notifier).await {
        tracing::warn!(error = %err, "could not tell administrators about claim requests");
    }
}

async fn try_settle(notifier: &Notifier) -> anyhow::Result<()> {
    let waiting = notifier.store.count_waiting_claim_requests().await?;
    let open = notifier.store.list_admin_alerts(i64::MAX).await?;
    let open = open.into_iter().find(|alert| alert.kind == KIND.as_str());
    match (waiting, open) {
        (0, None) => Ok(()),
        (0, Some(_)) => notifier.try_resolve(KIND, "").await,
        (_, Some(alert)) if alert.detail == words(waiting) => Ok(()),
        (_, Some(_)) => notifier.try_refresh(KIND, "", &words(waiting)).await,
        (_, None) => notifier.try_raise(KIND, "", &words(waiting)).await,
    }
}

fn words(waiting: i64) -> String {
    let who = match waiting {
        1 => "1 member asks".to_owned(),
        many => format!("{many} members ask"),
    };
    format!(
        "{who} for old messages that were copied here. Answer in Space settings, Joining and invites."
    )
}
