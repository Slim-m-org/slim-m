// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A moderator's mute or deafening of somebody in every call, until it is lifted.

use std::collections::HashMap;

use super::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use super::{Store, now_ms};
use crate::ids::UserId;

/// What is withheld from somebody in calls; the default is nothing.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct VoiceSilence {
    pub muted: bool,
    pub deafened: bool,
}

impl VoiceSilence {
    /// How the moderation log names it, before the moderator's own reason.
    fn in_words(self, reason: Option<&str>) -> String {
        let state = match (self.muted, self.deafened) {
            (true, true) => "muted and deafened",
            (true, false) => "muted",
            (false, true) => "deafened",
            (false, false) => "neither muted nor deafened",
        };
        match reason {
            Some(reason) => format!("{state}: {reason}"),
            None => state.to_owned(),
        }
    }
}

impl Store {
    pub async fn voice_silence(&self, user_id: UserId) -> anyhow::Result<VoiceSilence> {
        let row = sqlx::query!(
            r#"SELECT muted AS "muted!: bool", deafened AS "deafened!: bool"
               FROM voice_silences WHERE user_id = ?"#,
            user_id
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map_or_else(VoiceSilence::default, |row| VoiceSilence {
            muted: row.muted,
            deafened: row.deafened,
        }))
    }

    /// Everybody something is withheld from.
    pub async fn voice_silences(&self) -> anyhow::Result<HashMap<UserId, VoiceSilence>> {
        let rows = sqlx::query!(
            r#"SELECT user_id AS "user_id!: UserId", muted AS "muted!: bool",
                      deafened AS "deafened!: bool" FROM voice_silences"#
        )
        .fetch_all(&self.pool)
        .await?;
        let silence = |muted, deafened| VoiceSilence { muted, deafened };
        Ok(rows
            .into_iter()
            .map(|row| (row.user_id, silence(row.muted, row.deafened)))
            .collect())
    }

    /// Sets what is withheld from `user_id`; whether that changed anything.
    pub async fn set_voice_silence(
        &self,
        user_id: UserId,
        silence: VoiceSilence,
        (set_by, reason): (UserId, Option<&str>),
    ) -> anyhow::Result<bool> {
        let now = now_ms();
        let mut tx = self.begin_write().await?;
        let before = sqlx::query!(
            r#"DELETE FROM voice_silences WHERE user_id = ?
               RETURNING muted AS "muted!: bool", deafened AS "deafened!: bool""#,
            user_id
        )
        .fetch_optional(&mut *tx)
        .await?;
        let before = before.map_or_else(VoiceSilence::default, |row| VoiceSilence {
            muted: row.muted,
            deafened: row.deafened,
        });
        if before == silence {
            return Ok(false);
        }
        if silence != VoiceSilence::default() {
            sqlx::query!(
                "INSERT INTO voice_silences (user_id, muted, deafened, set_by, set_at)
                 VALUES (?, ?, ?, ?, ?)",
                user_id,
                silence.muted,
                silence.deafened,
                set_by,
                now
            )
            .execute(&mut *tx)
            .await?;
        }
        let words = silence.in_words(reason);
        let entry = ModerationAudit {
            actor_id: set_by,
            subject_id: user_id,
            action: ModerationAction::VoiceSilence,
            reason: Some(&words),
            until: None,
            created_at: now,
        };
        record_moderation_audit(&mut tx, entry).await?;
        tx.commit().await?;
        Ok(true)
    }
}
