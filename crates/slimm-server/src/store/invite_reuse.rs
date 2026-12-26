// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reusing a member's live invite, so the invite button hands out one code until it is spent.

use super::invites::{Invite, InviteTerms};
use super::{Store, Turn, now_ms};
use crate::ids::UserId;

/// Two presses in a row ask for ends a moment apart.
const CLOCK_SLACK_MS: i64 = 60 * 1000;

impl Store {
    /// The caller's live invite with these limits for this channel, minted only when there is
    /// none, so a repeated click shares one code. `None` when none is live and the creator is at
    /// `cap`. The flag says whether it is a new one.
    pub async fn live_or_new_invite(
        &self,
        created_by: UserId,
        terms: InviteTerms,
        cap: i64,
    ) -> anyhow::Result<Option<(Invite, bool)>> {
        let turn = self.turn().await?;
        self.live_or_new_invite_in(turn, created_by, terms, cap)
            .await
    }

    /// [`Self::live_or_new_invite`] in a turn the caller judged under.
    pub async fn live_or_new_invite_in(
        &self,
        turn: Turn,
        created_by: UserId,
        terms: InviteTerms,
        cap: i64,
    ) -> anyhow::Result<Option<(Invite, bool)>> {
        let found = turn.store().live_invite_matching(created_by, terms);
        if let Some(found) = found.await? {
            return Ok(Some((found, false)));
        }
        let made = self.create_invite_capped_in(turn, created_by, terms, cap);
        Ok(made.await?.map(|made| (made, true)))
    }

    /// One that is about as long as asked for: a link said to last a week is not one that ends
    /// tonight, and a shorter one asked for is not answered with a longer one.
    async fn live_invite_matching(
        &self,
        created_by: UserId,
        terms: InviteTerms,
    ) -> anyhow::Result<Option<Invite>> {
        let now = now_ms();
        let least = terms.expires_at.map(|at| now + (at - now) / 2);
        let most = terms.expires_at.map(|at| at.saturating_add(CLOCK_SLACK_MS));
        let code = sqlx::query_scalar!(
            r#"SELECT code AS "code!"
               FROM invites
               WHERE created_by = ?1 AND role_grant IS NULL AND allow_trial = 0 AND revoked_at IS NULL
                 AND max_uses IS ?2 AND (expires_at IS NULL) = (?3 IS NULL)
                 AND (expires_at IS NULL OR (expires_at > ?4 AND expires_at >= ?3 AND expires_at <= ?6))
                 AND (max_uses IS NULL OR uses < max_uses)
                 AND channel_id IS ?5
               ORDER BY created_at DESC LIMIT 1"#,
            created_by,
            terms.max_uses,
            least,
            now,
            terms.channel_id,
            most
        )
        .fetch_optional(&self.pool)
        .await?;
        match code {
            Some(code) => self.invite(&code).await,
            None => Ok(None),
        }
    }
}
