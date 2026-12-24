// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making invites.

use rand_core::{OsRng, RngCore};

use super::Invite;
use crate::ids::{ChannelId, RoleId, UserId};
use crate::store::removals::must_be_here;
use crate::store::{Store, Turn, now_ms};

/// What an invite is good for.
#[derive(Debug, Clone, Copy, Default)]
pub struct InviteTerms {
    /// `None` for any number.
    pub max_uses: Option<i64>,
    /// `None` for ever.
    pub expires_at: Option<i64>,
    /// A role every account redeeming the code receives.
    pub role_grant: Option<RoleId>,
    /// Whether the code may also create a passwordless trial account.
    pub allow_trial: bool,
    /// The channel it is made for.
    pub channel_id: Option<ChannelId>,
}

/// Generates a short, unambiguous code. Avoids characters people misread when
/// reading a code aloud or copying it off a screen.
fn generate_code() -> String {
    const ALPHABET: &[u8] = b"abcdefghjkmnpqrstuvwxyz23456789";
    let mut bytes = [0u8; 10];
    OsRng.fill_bytes(&mut bytes);
    bytes
        .iter()
        .map(|b| ALPHABET[*b as usize % ALPHABET.len()] as char)
        .collect()
}

impl Store {
    /// Creates an invite that names no channel and makes no trial account.
    pub async fn create_invite(
        &self,
        created_by: UserId,
        role_grant: Option<RoleId>,
        max_uses: Option<i64>,
        expires_at: Option<i64>,
    ) -> anyhow::Result<Invite> {
        let terms = InviteTerms {
            max_uses,
            expires_at,
            role_grant,
            ..InviteTerms::default()
        };
        let made = self.create_invite_capped(created_by, terms, i64::MAX);
        made.await?
            .ok_or_else(|| anyhow::anyhow!("no invite was made"))
    }

    /// Creates an invite unless `created_by` already holds `cap` live ones; `None` means the cap
    /// was reached. In one transaction, so two racing requests cannot both slip under the cap.
    pub async fn create_invite_capped(
        &self,
        created_by: UserId,
        terms: InviteTerms,
        cap: i64,
    ) -> anyhow::Result<Option<Invite>> {
        let turn = self.turn().await?;
        self.create_invite_capped_in(turn, created_by, terms, cap)
            .await
    }

    /// [`Self::create_invite_capped`] in a turn the caller judged under.
    pub async fn create_invite_capped_in(
        &self,
        Turn { mut tx, .. }: Turn,
        created_by: UserId,
        terms: InviteTerms,
        cap: i64,
    ) -> anyhow::Result<Option<Invite>> {
        let code = generate_code();
        let now = now_ms();
        must_be_here(&mut tx, created_by).await?;
        let inserted = sqlx::query!(
            "INSERT INTO invites (code, created_by, role_grant, max_uses, expires_at, created_at,
                                  allow_trial, channel_id)
             SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8
             WHERE (SELECT COUNT(*) FROM invites
                    WHERE created_by = ?2 AND revoked_at IS NULL
                      AND (expires_at IS NULL OR expires_at > ?6)
                      AND (max_uses IS NULL OR uses < max_uses)) < ?9",
            code,
            created_by,
            terms.role_grant,
            terms.max_uses,
            terms.expires_at,
            now,
            terms.allow_trial,
            terms.channel_id,
            cap
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok((inserted.rows_affected() > 0).then_some(Invite {
            code,
            max_uses: terms.max_uses,
            uses: 0,
            expires_at: terms.expires_at,
            created_at: now,
            revoked: false,
            role_grant: terms.role_grant,
            created_by: Some(created_by),
            created_by_name: None,
            channel_id: terms.channel_id,
            allow_trial: terms.allow_trial,
        }))
    }
}
