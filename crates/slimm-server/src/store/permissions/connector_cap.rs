// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The ceiling on a connector's principal (decision 0090): it may hold only
//! what the admin approved at install, whatever roles it is given later, and
//! nothing while its module is disabled.
//!
//! The ceiling is applied where roles are evaluated (`RoleContext::cap`) and,
//! for a direct message, which never reaches the roles, where the DM grant is
//! read. Every permission answer passes through one or the other.

use super::super::Store;
use crate::ids::UserId;
use crate::permissions::Permissions;

/// The ceiling column for a principal, in a query that has `u` as `users`: a connector's
/// principal whose module row is gone holds nothing, never every bit its roles grant.
pub(in crate::store) const CAP_COLUMN: &str = "(CASE WHEN u.connector_principal = 1 \
     THEN COALESCE((SELECT CASE WHEN m.enabled = 1 THEN COALESCE(m.connector_permissions, 0) ELSE 0 END \
     FROM installed_modules m WHERE m.bot_user_id = u.id AND m.provider = 'connector'), 0) \
     ELSE (SELECT CASE WHEN m.enabled = 1 THEN COALESCE(m.connector_permissions, 0) ELSE 0 END \
     FROM installed_modules m WHERE m.bot_user_id = u.id AND m.provider = 'connector') END)";

/// The ceiling a stored value stands for: none for an ordinary principal.
/// An approved ADMINISTRATOR is every bit, as the evaluator reads it.
pub(in crate::store) fn effective(stored: Option<Permissions>) -> Permissions {
    match stored {
        None => Permissions::ALL,
        Some(cap) if cap.contains(Permissions::ADMINISTRATOR) => Permissions::ALL,
        Some(cap) => cap.intersect(Permissions::ALL),
    }
}

/// [`effective`], less what a trial account may never hold.
pub(in crate::store) fn effective_for(stored: Option<Permissions>, trial: bool) -> Permissions {
    let cap = effective(stored);
    match trial {
        true => cap.remove(Permissions::TRIAL_FORBIDDEN),
        false => cap,
    }
}

/// Whether the principal, in a query that has `u` as `users`, is a live trial account.
pub(in crate::store) const TRIAL_COLUMN: &str =
    "EXISTS (SELECT 1 FROM trial_accounts t WHERE t.user_id = u.id)";

impl Store {
    /// What `user_id` may do in a direct message: the DM grant, under the ceiling.
    pub(crate) async fn dm_permissions(
        &self,
        user_id: UserId,
        channel_id: crate::ids::ChannelId,
    ) -> anyhow::Result<Permissions> {
        let granted = self.dm_grant(user_id, channel_id).await?;
        Ok(granted.intersect(self.principal_cap(user_id).await?))
    }

    /// The most `user_id` may hold anywhere; [`Permissions::ALL`] for anyone but a connector.
    pub(in crate::store) async fn principal_cap(
        &self,
        user_id: UserId,
    ) -> anyhow::Result<Permissions> {
        let stored = sqlx::query!(
            r#"SELECT CASE WHEN u.connector_principal = 1
                      THEN COALESCE((SELECT CASE WHEN m.enabled = 1 THEN COALESCE(m.connector_permissions, 0) ELSE 0 END
                                     FROM installed_modules m
                                     WHERE m.bot_user_id = u.id AND m.provider = 'connector'), 0)
                      ELSE (SELECT CASE WHEN m.enabled = 1 THEN COALESCE(m.connector_permissions, 0) ELSE 0 END
                            FROM installed_modules m
                            WHERE m.bot_user_id = u.id AND m.provider = 'connector') END
                      AS "cap: Permissions",
                      EXISTS (SELECT 1 FROM trial_accounts t WHERE t.user_id = u.id) AS "trial!: bool"
               FROM users u WHERE u.id = ?"#,
            user_id
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(stored.map_or(Permissions::ALL, |row| effective_for(row.cap, row.trial)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_connector_is_capped() {
        assert_eq!(effective(None), Permissions::ALL);
        assert_eq!(
            effective(Some(Permissions::SEND_MESSAGES)),
            Permissions::SEND_MESSAGES
        );
        assert_eq!(effective(Some(Permissions::NONE)), Permissions::NONE);
        assert_eq!(
            effective(Some(Permissions::ADMINISTRATOR)),
            Permissions::ALL
        );
    }
}
