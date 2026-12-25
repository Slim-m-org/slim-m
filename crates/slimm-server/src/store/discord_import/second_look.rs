// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How far the second reading of a channel is, page by page: the largest take hours, and a
//! server that is restarted meanwhile goes on where it was.

use slimm_discord::ids::Snowflake;
use sqlx::QueryBuilder;

use super::{from_column, to_column};
use crate::ids::MessageId;
use crate::store::Store;

/// Where the reading of a channel from its newest message to its oldest stands.
#[derive(Debug, Clone)]
pub(crate) struct SecondLook {
    /// Read down to this message; none when the oldest was reached.
    pub before: Option<Snowflake>,
    pub above: i64,
    pub roof: i64,
    pub is_shown: bool,
    /// As JSON; only the copy knows what is in it.
    pub repairs: String,
}

/// What an earlier run of the same copy left behind.
#[derive(Debug, Clone)]
pub(crate) struct Resumed {
    pub look: SecondLook,
    pub gone: Vec<MessageId>,
    /// Those of them that were deleted before it was interrupted.
    pub deleted: usize,
}

impl Store {
    pub(crate) async fn discord_second_look(
        &self,
        channel: Snowflake,
    ) -> anyhow::Result<Option<Resumed>> {
        let row: Option<(Option<i64>, i64, i64, bool, String)> = sqlx::query_as(
            "SELECT before, above, roof, is_shown, repairs FROM discord_second_looks WHERE channel = ?",
        )
        .bind(to_column(channel))
        .fetch_optional(&self.pool)
        .await?;
        let Some((before, above, roof, is_shown, repairs)) = row else {
            return Ok(None);
        };
        let rows: Vec<(MessageId, bool)> = sqlx::query_as(
            "SELECT g.message, m.deleted_at IS NOT NULL FROM discord_second_look_gone g
               JOIN messages m ON m.id = g.message WHERE g.channel = ?",
        )
        .bind(to_column(channel))
        .fetch_all(&self.pool)
        .await?;
        let all = rows.len();
        let open = rows.into_iter().filter(|(_, is_deleted)| !is_deleted);
        let gone: Vec<_> = open.map(|(id, _)| id).collect();
        let deleted = all - gone.len();
        let look = SecondLook {
            before: before.map(from_column),
            above,
            roof,
            is_shown,
            repairs,
        };
        Ok(Some(Resumed {
            look,
            gone,
            deleted,
        }))
    }

    /// Whether this copy is through with the second reading of a channel.
    pub(crate) async fn is_discord_look_settled(&self, channel: Snowflake) -> anyhow::Result<bool> {
        let sql = "SELECT EXISTS (SELECT 1 FROM discord_second_looks WHERE channel = ? AND is_settled = 1)";
        Ok(sqlx::query_scalar(sql)
            .bind(to_column(channel))
            .fetch_one(&self.pool)
            .await?)
    }

    /// Everything above `look` is as Discord has it. `gone` is what this page added.
    pub(crate) async fn save_discord_second_look(
        &self,
        channel: Snowflake,
        look: &SecondLook,
        (read, gone): (i64, &[MessageId]),
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query(
            "INSERT INTO discord_second_looks (channel, before, above, roof, is_shown, repairs) VALUES (?, ?, ?, ?, ?, ?)
             ON CONFLICT DO UPDATE SET before = excluded.before, above = excluded.above, roof = excluded.roof,
                    is_shown = excluded.is_shown, repairs = excluded.repairs",
        )
        .bind(to_column(channel))
        .bind(look.before.map(to_column))
        .bind(look.above)
        .bind(look.roof)
        .bind(look.is_shown)
        .bind(&look.repairs)
        .execute(&mut *tx)
        .await?;
        for some in gone.chunks(500) {
            let mut query =
                QueryBuilder::new("INSERT INTO discord_second_look_gone (channel, message) ");
            query.push_values(some, |mut row, id| {
                row.push_bind(to_column(channel)).push_bind(id);
            });
            query.push(" ON CONFLICT DO NOTHING");
            query.build().execute(&mut *tx).await?;
        }
        sqlx::query("UPDATE discord_channels SET again = again + ? WHERE snowflake = ?")
            .bind(read)
            .bind(to_column(channel))
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(())
    }

    pub(crate) async fn settle_discord_second_look(
        &self,
        channel: Snowflake,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_second_looks SET is_settled = 1 WHERE channel = ?")
            .bind(to_column(channel))
            .execute(&self.writer)
            .await?;
        Ok(())
    }
}
