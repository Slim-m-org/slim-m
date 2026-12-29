// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moving every value in the database sealed under one data key to another, for `slimm-server change-data-key`.

use super::Store;
use super::data_key_gate::{ALLOWED_META, mark_of};
use super::data_key_state::IDENTITY_ROWS;
use super::modules::module_settings::{SEALED_SETTING, setting_context};
use crate::data_key::DataKey;
use crate::data_key::source::Probe;
use crate::identity::seed;
use crate::ids::UserId;

const SEALED: &str = "enc1:";

/// One sealed value: the row it is in, what it is bound to, and the value.
type Sealed = (i64, String, String);

impl Store {
    /// Seals every value again under `new`, and keeps the store's own key, sealed too, for the media
    /// files. Values the own key does not open stop it, or are left and named if the operator says so.
    pub async fn reseal_under(
        &self,
        new: &DataKey,
        leave_unreadable: bool,
    ) -> anyhow::Result<Vec<String>> {
        let users: Vec<(i64, UserId, String)> = sqlx::query_as(
            "SELECT rowid, user_id, secret FROM user_totp_factors WHERE secret LIKE 'enc1:%'",
        )
        .fetch_all(&self.pool)
        .await?;
        let settings: Vec<(i64, String, String, String)> = sqlx::query_as(
            "SELECT rowid, module_id, key, value FROM module_settings WHERE value LIKE 'msec1:%'",
        )
        .fetch_all(&self.pool)
        .await?;
        let tokens: Vec<(i64, String)> =
            sqlx::query_as("SELECT rowid, token FROM discord_imports WHERE token LIKE 'enc1:%'")
                .fetch_all(&self.pool)
                .await?;

        let mut unreadable = self.unreadable_values().await?;
        let own = &self.data_key;
        let lost = |(_, token): &&(i64, String)| {
            own.open_prefixed(SEALED, super::discord_import::TOKEN, token)
                .is_err()
        };
        unreadable.extend(
            tokens
                .iter()
                .filter(lost)
                .map(|(row, _)| format!("the Discord token of import {row}")),
        );
        anyhow::ensure!(
            unreadable.is_empty() || leave_unreadable,
            "the present key does not open {}. {}",
            unreadable.join(", "),
            crate::db::key_change::GO_ON
        );

        let has_lost_identity = seed::probe(&self.pool, own).await? == Probe::Fails;
        let users = users
            .into_iter()
            .map(|(row, user, value)| (row, user.to_string(), value))
            .collect();
        let settings = settings
            .into_iter()
            .map(|(row, module, key, value)| (row, setting_context(&module, &key), value))
            .collect();
        let tokens = tokens
            .into_iter()
            .map(|(row, value)| (row, super::discord_import::TOKEN.to_owned(), value))
            .collect();
        let work: [(&'static str, &str, Vec<Sealed>); 3] = [
            (
                "UPDATE user_totp_factors SET secret = ? WHERE rowid = ?",
                SEALED,
                users,
            ),
            (
                "UPDATE module_settings SET value = ? WHERE rowid = ?",
                SEALED_SETTING,
                settings,
            ),
            (
                "UPDATE discord_imports SET token = ? WHERE rowid = ?",
                SEALED,
                tokens,
            ),
        ];
        let mut tx = self.begin_write().await?;
        for (update, prefix, rows) in work {
            for (row, context, value) in rows {
                // Named above.
                let Ok(plain) = own.open_prefixed(prefix, &context, &value) else {
                    continue;
                };
                sqlx::query(update)
                    .bind(new.seal_prefixed(prefix, &context, &plain)?)
                    .bind(row)
                    .execute(&mut *tx)
                    .await?;
            }
        }
        super::push::reseal_relay_keys(&mut tx, own, new).await?;
        super::join_checks::reseal_marks_key(&mut tx, own, new).await?;
        if !has_lost_identity {
            seed::reseal(&mut tx, own, new).await?;
        }
        tx.commit().await?;
        if !unreadable.is_empty() {
            // The operator has accepted them, so the next start need not be told again.
            self.meta_set(ALLOWED_META, &mark_of(new)).await?;
        }
        self.note_key_before(new).await?;
        Ok(unreadable)
    }

    /// The values the start gate and the alerts look at that the store's own key does not open.
    async fn unreadable_values(&self) -> anyhow::Result<Vec<String>> {
        let totp = self.totp_secrets_against(&self.data_key).await?.unopened;
        let modules = self.module_secrets_against(&self.data_key).await?.unopened;
        let totp = totp
            .iter()
            .map(|name| format!("the two-factor secret of {name}"));
        let modules = modules
            .iter()
            .map(|name| format!("the module secret {name}"));
        let mut all: Vec<_> = totp.chain(modules).collect();
        if seed::probe(&self.pool, &self.data_key).await? == Probe::Fails {
            all.push(format!("the {IDENTITY_ROWS}"));
        }
        Ok(all)
    }
}
