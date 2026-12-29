// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where this Space was copied from, as one member is told it.

use crate::ids::UserId;
use crate::store::Store;

/// A Discord server or Slack workspace that was copied here and is still here.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct OldPlace {
    /// `discord` or `slack`.
    pub service: String,
    pub name: String,
    /// Set when the member is somebody from there.
    pub claimed: Option<Claimed>,
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Claimed {
    /// What became theirs when they claimed it; `None` when nobody counted.
    pub messages: Option<i64>,
}

impl Store {
    /// One place for each service at most, the last one copied. None while a copy is taken out.
    pub(crate) async fn old_places(&self, member: UserId) -> anyhow::Result<Vec<OldPlace>> {
        let copied: Vec<(String, String, i64)> = sqlx::query_as(
            "SELECT i.origin, i.guild_name, MAX(i.created_at) FROM discord_imports i
              WHERE i.guild_id IS NOT NULL
                AND EXISTS (SELECT 1 FROM discord_channels d WHERE d.guild_id = i.guild_id)
                AND NOT EXISTS (SELECT 1 FROM discord_removals WHERE finished_at IS NULL)
              GROUP BY i.origin ORDER BY i.origin",
        )
        .fetch_all(&self.pool)
        .await?;
        let mut places = Vec::with_capacity(copied.len());
        for (service, name, _) in copied {
            let claimed = self.claimed_from(member, &service).await?;
            places.push(OldPlace {
                service,
                name,
                claimed,
            });
        }
        Ok(places)
    }

    async fn claimed_from(&self, member: UserId, service: &str) -> anyhow::Result<Option<Claimed>> {
        // The copied account stays behind a claim, under a name that ends in where it is from.
        let (claims, messages): (i64, Option<i64>) = sqlx::query_as(
            "SELECT COUNT(*), SUM(c.messages) FROM imported_people_claims c
               JOIN users u ON u.id = c.imported_id
              WHERE c.user_id = ? AND u.username LIKE '%@' || ?",
        )
        .bind(member)
        .bind(service)
        .fetch_one(&self.pool)
        .await?;
        if claims > 0 {
            return Ok(Some(Claimed { messages }));
        }
        // Who had linked before the copy came was that person from its start, with nothing to claim.
        let is_known: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM linked_accounts l JOIN discord_members m ON m.user_id = l.user_id
              WHERE l.user_id = ?1 AND l.provider = ?2
                AND m.snowflake = CAST(CASE ?2 WHEN 'slack' THEN l.person ELSE l.external_id END AS INTEGER))",
        )
        .bind(member)
        .bind(service)
        .fetch_one(&self.pool)
        .await?;
        Ok(is_known.then_some(Claimed { messages: None }))
    }
}
