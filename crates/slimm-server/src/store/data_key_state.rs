// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where the data key lives and whether the operator could get it back: the one gate that decides
//! when secrets that need it may be sealed (the identity seed now, blobs in phase 3).

use std::path::PathBuf;

use anyhow::Context;

use super::sealed_secrets::SealedRows;
use super::{Store, now_ms};
use crate::arrange::Arrange as _;
use crate::data_key::DataKey;
use crate::data_key::source::{KeySource, Probe};
use crate::identity::seed;

const CONFIRMED_META: &str = "data_key_export_confirmed";
const REMINTED_AT_META: &str = "identity_reminted_at";
const REMINTED_FINGERPRINT_META: &str = "identity_reminted_fingerprint";

/// How long the alerts a new key raises stay up: a re-minted identity, attachments set aside.
const NEW_KEY_ALERT_MS: i64 = 7 * 24 * 60 * 60 * 1000;

/// The alert subjects the data key can raise, one condition each.
pub const DATA_KEY_ALERT_SUBJECTS: [&str; 9] = [
    "volume",
    "stale_file",
    "stray_copies",
    "identity_reminted",
    "blobs_lost",
    "totp_unreadable",
    "module_secrets_unreadable",
    "module_data_unreadable",
    "plain_copies",
];

/// How many names an alert lists before it only counts the rest.
const NAMED_IN_ALERT: usize = 5;

/// The sealed row only a start with `SLIMM_DATA_KEY_ALLOW_NEW` replaces, as the probes name it.
pub(super) const IDENTITY_ROWS: &str = "server identity";

/// What the process learned about its key at startup.
#[derive(Debug, Clone)]
pub struct KeyOrigin {
    pub source: KeySource,
    pub stale_file: Option<PathBuf>,
    pub database_path: PathBuf,
    /// `SLIMM_KEEP_DB_COPIES=1`: the operator keeps old database copies and accepts what they hold.
    pub keep_db_copies: bool,
}

impl KeyOrigin {
    /// The origin of a key loaded from `source` by a process running with `config`.
    pub fn of(
        config: &crate::config::Config,
        source: KeySource,
        stale_file: Option<PathBuf>,
    ) -> Self {
        Self {
            source,
            stale_file,
            database_path: config.database_path.clone().into(),
            keep_db_copies: std::env::var("SLIMM_KEEP_DB_COPIES").is_ok_and(|v| v == "1"),
        }
    }
}

/// What [`Store::seal_identity_seed_if_recoverable`] did.
#[derive(Debug, PartialEq, Eq)]
pub enum SealOutcome {
    Sealed,
    NothingToSeal,
    KeyNotRecoverable,
    /// Old database copies that may hold the raw seed; sealing waits until they are gone.
    StrayCopies(Vec<String>),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DataKeyStatus {
    /// `environment`, `file` or `volume`; `unknown` for a store with no recorded origin.
    pub source: &'static str,
    pub recoverable: bool,
    pub confirmed: bool,
    pub identity_sealed: bool,
    pub stale_file: bool,
}

impl Store {
    /// The same store knowing where its key came from.
    pub fn with_key_origin(mut self, origin: KeyOrigin) -> Self {
        self.key_origin = Some(std::sync::Arc::new(origin));
        self
    }

    /// Whether losing the data volume would leave the operator able to restore the key: it is
    /// held outside the volume, or the operator exported it and typed its checksum back.
    pub async fn data_key_recoverable(&self) -> anyhow::Result<bool> {
        let Some(origin) = &self.key_origin else {
            return Ok(false);
        };
        Ok(origin.source.outside_volume() || self.data_key_export_confirmed().await?)
    }

    async fn data_key_export_confirmed(&self) -> anyhow::Result<bool> {
        let recorded = self.meta_get(CONFIRMED_META).await?;
        Ok(recorded.is_some_and(|recorded| self.data_key.checksum_matches(&recorded)))
    }

    /// Records that the operator exported the key, when `typed` is its checksum. Whether it matched.
    pub async fn confirm_data_key_export(&self, typed: &str) -> anyhow::Result<bool> {
        if !self.data_key.checksum_matches(typed) {
            return Ok(false);
        }
        self.meta_set(CONFIRMED_META, &self.data_key.checksum())
            .await?;
        Ok(true)
    }

    pub async fn data_key_status(&self) -> anyhow::Result<DataKeyStatus> {
        let source = match self.key_origin.as_deref().map(|origin| &origin.source) {
            Some(KeySource::Environment) => "environment",
            Some(KeySource::File(_)) => "file",
            Some(KeySource::VolumeFile(_)) => "volume",
            None => "unknown",
        };
        Ok(DataKeyStatus {
            source,
            recoverable: self.data_key_recoverable().await?,
            confirmed: self.data_key_export_confirmed().await?,
            identity_sealed: seed::is_sealed(&self.pool).await?,
            stale_file: self
                .key_origin
                .as_deref()
                .is_some_and(|origin| origin.stale_file.is_some()),
        })
    }

    /// Seals the identity seed once the key is recoverable and no old database copy could still
    /// hold the raw seed. Safe to call whenever the answer may have changed.
    pub async fn seal_identity_seed_if_recoverable(&self) -> anyhow::Result<SealOutcome> {
        if seed::is_sealed(&self.pool).await? {
            seed::settle_owed_truncation(&self.writer).await?;
            return Ok(SealOutcome::NothingToSeal);
        }
        if !self.data_key_recoverable().await? {
            return Ok(SealOutcome::KeyNotRecoverable);
        }
        let strays = self.stray_database_copies();
        if !strays.is_empty() && !self.key_origin.as_deref().is_some_and(|o| o.keep_db_copies) {
            return Ok(SealOutcome::StrayCopies(strays));
        }
        Ok(if seed::seal(&self.writer, &self.data_key).await? {
            SealOutcome::Sealed
        } else {
            SealOutcome::NothingToSeal
        })
    }

    /// `slimm.db*` files beside the live database other than it, its WAL and its shared memory, and
    /// the copies made before an update.
    fn stray_database_copies(&self) -> Vec<String> {
        let Some(origin) = &self.key_origin else {
            return Vec::new();
        };
        let (Some(dir), Some(name)) = (
            origin.database_path.parent(),
            origin.database_path.file_name().and_then(|n| n.to_str()),
        ) else {
            return Vec::new();
        };
        let live = [
            name.to_owned(),
            format!("{name}-wal"),
            format!("{name}-shm"),
        ];
        let Ok(entries) = std::fs::read_dir(dir) else {
            return Vec::new();
        };
        let mut found: Vec<String> = entries
            .filter_map(|entry| entry.ok()?.file_name().into_string().ok())
            .filter(|file| file.starts_with(name) && !live.contains(file))
            .collect();
        found.extend(crate::db::pre_update::copies_beside(&origin.database_path));
        found.arrange();
        found
    }

    /// Whether the key opens every sealed row: two-factor and module secrets, the identity seed,
    /// the sealed blobs and the profile pictures.
    pub async fn probe_sealed_rows(&self, key: &DataKey) -> anyhow::Result<Probe> {
        let probes = self.sealed_row_probes(key).await?.map(|(_, probe)| probe);
        Ok(if probes.contains(&Probe::Fails) {
            Probe::Fails
        } else if probes.contains(&Probe::Opens) {
            Probe::Opens
        } else {
            Probe::NoRows
        })
    }

    /// Whether `key` opens any one sealed value, whatever it makes of the others.
    pub(crate) async fn opens_any_sealed_value(&self, key: &DataKey) -> anyhow::Result<bool> {
        let totp = self.totp_secrets_against(key).await?;
        let modules = self.module_secrets_against(key).await?;
        let some = |rows: &SealedRows| rows.sealed > rows.unopened.len();
        let probes = self.sealed_row_probes(key).await?;
        let whole = probes.iter().any(|(_, probe)| *probe == Probe::Opens);
        Ok(some(&totp) || some(&modules) || whole)
    }

    /// What `key` makes of each kind of sealed row, named as an operator knows it.
    pub(super) async fn sealed_row_probes(
        &self,
        key: &DataKey,
    ) -> anyhow::Result<[(&'static str, Probe); 5]> {
        let totp = self.totp_secrets_against(key).await?.probe();
        let modules = self.module_secrets_against(key).await?.probe();
        let identity = seed::probe(&self.pool, key).await?;
        let blobs = match self.probe_key_before(key).await? {
            Probe::NoRows => self.probe_sealed_blobs(key).await?,
            proven => proven,
        };
        let others = [totp, modules, identity, blobs];
        let others_prove = if others.contains(&Probe::Opens) {
            Probe::Opens
        } else {
            Probe::NoRows
        };
        let pictures = self.probe_sealed_pictures(key, others_prove).await?;
        Ok([
            ("two-factor secrets", totp),
            ("module secrets", modules),
            (IDENTITY_ROWS, identity),
            ("sealed attachments", blobs),
            ("profile pictures", pictures),
        ])
    }

    pub async fn has_sealed_identity_seed(&self) -> anyhow::Result<bool> {
        seed::is_sealed(&self.pool).await
    }

    /// Stops the start when the key cannot open the sealed identity, unless `allow_new`, which
    /// gives the server a new identity. The new identity when that happened.
    pub async fn reconcile_identity_seed(
        &self,
        allow_new: bool,
    ) -> anyhow::Result<Option<crate::identity::ServerIdentity>> {
        if seed::probe(&self.pool, &self.data_key).await? != Probe::Fails {
            return Ok(None);
        }
        anyhow::ensure!(
            allow_new,
            "the data key does not open the sealed server identity in this database. Restore the \
             key that was in use when it was sealed. If it is gone, start once with \
             SLIMM_DATA_KEY_ALLOW_NEW=1: the server then gets a new identity and every member \
             must re-pin it"
        );
        let identity = seed::remint(&self.writer).await?;
        self.meta_set(REMINTED_AT_META, &now_ms().to_string())
            .await?;
        self.meta_set(REMINTED_FINGERPRINT_META, &identity.fingerprint_hex())
            .await?;
        Ok(Some(identity))
    }

    /// The text of each data key alert that is open now, by subject.
    pub async fn data_key_problems(&self) -> anyhow::Result<Vec<(&'static str, String)>> {
        let store = self.clone();
        let mut found = crate::blocking::blocking(move || store.database_file_problems()).await?;
        let Some(origin) = self.key_origin.clone() else {
            return Ok(found);
        };
        if !origin.source.outside_volume() && !self.data_key_export_confirmed().await? {
            found.push((
                "volume",
                format!(
                    "The data key is stored only in {}, so losing the volume loses every secret \
                     sealed with it. Keep a copy outside the volume and point \
                     SLIMM_DATA_KEY_FILE at it (docs/OPERATING.md, The data key).",
                    origin.source.describe()
                ),
            ));
        }
        if let Some(stale) = &origin.stale_file {
            found.push((
                "stale_file",
                format!(
                    "{} is a copy of the data key inside the data volume, beside the key from {}. \
                     Delete it once you are sure the other copy is safe.",
                    stale.display(),
                    origin.source.describe()
                ),
            ));
        }
        if let SealOutcome::StrayCopies(copies) = self.pending_seal_outcome().await? {
            found.push((
                "stray_copies",
                format!(
                    "The server identity is not sealed yet because these database copies in the \
                     data directory may hold it: {}. Delete them, or set SLIMM_KEEP_DB_COPIES=1 \
                     to keep them.",
                    copies.join(", ")
                ),
            ));
        }
        if let Some(detail) = self.reminted_alert().await? {
            found.push(("identity_reminted", detail));
        }
        if let Some(detail) = self.lost_blobs_alert().await? {
            found.push(("blobs_lost", detail));
        }
        let totp = self.totp_secrets_against(&self.data_key).await?;
        if !totp.unopened.is_empty() {
            found.push((
                "totp_unreadable",
                format!(
                    "Two-factor secrets this server's data key cannot open: {}. Those members can \
                     sign in only with a recovery code until an administrator clears their \
                     two-factor sign-in (or runs slimm-server clear-totp <username>) and they \
                     enrol again, or until the server starts with the key that sealed them.",
                    counted(&totp.unopened)
                ),
            ));
        }
        let modules = self.module_secrets_against(&self.data_key).await?;
        if !modules.unopened.is_empty() {
            found.push((
                "module_secrets_unreadable",
                format!(
                    "Module secrets this server's data key cannot open: {}. Those modules run as \
                     if they were not set until an administrator enters them again, or until the \
                     server starts with the key that sealed them.",
                    counted(&modules.unopened)
                ),
            ));
        }
        Ok(found)
    }

    async fn pending_seal_outcome(&self) -> anyhow::Result<SealOutcome> {
        if seed::is_sealed(&self.pool).await? || !self.data_key_recoverable().await? {
            return Ok(SealOutcome::NothingToSeal);
        }
        let strays = self.stray_database_copies();
        let kept = self.key_origin.as_deref().is_some_and(|o| o.keep_db_copies);
        Ok(if strays.is_empty() || kept {
            SealOutcome::NothingToSeal
        } else {
            SealOutcome::StrayCopies(strays)
        })
    }

    async fn reminted_alert(&self) -> anyhow::Result<Option<String>> {
        let Some(at) = self.meta_get(REMINTED_AT_META).await? else {
            return Ok(None);
        };
        let at: i64 = at.parse().context("identity_reminted_at")?;
        if now_ms() - at > NEW_KEY_ALERT_MS {
            return Ok(None);
        }
        let fingerprint = self
            .meta_get(REMINTED_FINGERPRINT_META)
            .await?
            .unwrap_or_default();
        Ok(Some(format!(
            "This server has a new identity because the data key could not open the old one. \
             Members must re-pin it: the new fingerprint is {fingerprint}."
        )))
    }

    async fn lost_blobs_alert(&self) -> anyhow::Result<Option<String>> {
        let (count, latest) = self.lost_sealed_blobs().await?;
        if count == 0 || latest.is_none_or(|at| now_ms() - at > NEW_KEY_ALERT_MS) {
            return Ok(None);
        }
        Ok(Some(format!(
            "Sealed attachments this server's data key cannot open: {count}. Their files are kept, \
             and starting the server with the key that sealed them brings them back."
        )))
    }

    pub(super) async fn meta_get(&self, key: &str) -> anyhow::Result<Option<String>> {
        Ok(sqlx::query_scalar!(
            r#"SELECT value AS "value!" FROM server_meta WHERE key = ?"#,
            key
        )
        .fetch_optional(&self.pool)
        .await?)
    }

    pub(super) async fn meta_set(&self, key: &str, value: &str) -> anyhow::Result<()> {
        sqlx::query!(
            "INSERT INTO server_meta (key, value) VALUES (?, ?)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            key,
            value
        )
        .execute(&self.writer)
        .await?;
        Ok(())
    }
}

/// `names` counted, with the first few listed.
fn counted(names: &[String]) -> String {
    let listed = names[..names.len().min(NAMED_IN_ALERT)].join(", ");
    match names.len().saturating_sub(NAMED_IN_ALERT) {
        0 => format!("{} ({listed})", names.len()),
        more => format!("{} ({listed} and {more} more)", names.len()),
    }
}

#[cfg(test)]
mod tests {
    use super::counted;

    #[test]
    fn an_alert_lists_the_first_few_names_and_counts_the_rest() {
        let names = |n: usize| (1..=n).map(|i| format!("m{i}")).collect::<Vec<_>>();
        assert_eq!(counted(&names(2)), "2 (m1, m2)");
        assert_eq!(counted(&names(5)), "5 (m1, m2, m3, m4, m5)");
        assert_eq!(counted(&names(7)), "7 (m1, m2, m3, m4, m5 and 2 more)");
    }
}
