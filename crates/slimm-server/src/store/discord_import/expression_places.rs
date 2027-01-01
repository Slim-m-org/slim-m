// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is asked and changed around an emoji or sound of a copied server that is about to be placed.

use slimm_discord::ids::Snowflake;
use sqlx::SqliteConnection;
use uuid::Uuid;

use super::expressions::Expression;
use super::to_column;

/// Whether something of a server came already, or nothing of that server is to come any more.
pub(super) async fn is_settled(
    conn: &mut SqliteConnection,
    (here, guild): (&str, Snowflake),
    (kind, number): (Option<Expression>, Snowflake),
) -> Result<bool, sqlx::Error> {
    // An export from Slack has no list of its emoji here.
    if let Some(kind) = kind
        && is_out(&mut *conn, guild, kind).await?
    {
        return Ok(true);
    }
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM discord_objects WHERE kind = ? AND snowflake = ?)
             OR EXISTS (SELECT 1 FROM discord_removals WHERE guild_id = ? AND finished_at IS NULL)",
    )
    .bind(here)
    .bind(to_column(number))
    .bind(to_column(guild))
    .fetch_one(conn)
    .await
}

/// Whether the list that something was asked for from is gone, as it is once its server was removed.
pub(super) async fn is_out(
    conn: &mut SqliteConnection,
    guild: Snowflake,
    kind: Expression,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT NOT EXISTS (SELECT 1 FROM discord_objects WHERE kind = ? AND guild_id = ?)",
    )
    .bind(kind.list())
    .bind(to_column(guild))
    .fetch_one(conn)
    .await
}

/// The Space's emoji of this name and picture, unless it was copied itself.
pub(super) async fn added_by_hand(
    conn: &mut SqliteConnection,
    name: &str,
    sha256: &[u8],
) -> Result<Option<Uuid>, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT id FROM custom_emoji e WHERE name = ? AND sha256 = ? AND bot_id IS NULL
            AND NOT EXISTS (SELECT 1 FROM discord_objects h WHERE h.kind = 'emoji_here'
                             AND unhex(replace(h.raw ->> '$.id', '-', '')) = e.id)",
    )
    .bind(name)
    .bind(sha256)
    .fetch_optional(conn)
    .await
}

/// [`Store::discord_emoji`] leaves it out for one server, and with that so does the removal.
pub(super) async fn stays_when_the_server_goes(
    conn: &mut SqliteConnection,
    number: Snowflake,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE discord_objects SET raw = json_set(raw, '$.was_here', 1)
          WHERE kind = 'emoji_here' AND snowflake = ?",
    )
    .bind(to_column(number))
    .execute(conn)
    .await?;
    Ok(())
}

/// Makes the administrator's limit as high as the number of emoji, and writes down what it was.
pub(super) async fn raise_limit(
    conn: &mut SqliteConnection,
    guild: Snowflake,
) -> Result<(), sqlx::Error> {
    let raised: Option<(i64, i64)> = sqlx::query_as(
        "SELECT custom_emoji_limit, (SELECT COUNT(*) FROM custom_emoji WHERE bot_id IS NULL) AS n
           FROM space_settings WHERE id = 1 AND custom_emoji_limit > 0 AND n > custom_emoji_limit",
    )
    .fetch_optional(&mut *conn)
    .await?;
    let Some((was, raised)) = raised else {
        return Ok(());
    };
    sqlx::query("UPDATE space_settings SET custom_emoji_limit = ? WHERE id = 1")
        .bind(raised)
        .execute(&mut *conn)
        .await?;
    sqlx::query(
        "INSERT INTO copied_emoji_limits (guild_id, was, raised) VALUES (?, ?, ?)
         ON CONFLICT DO UPDATE SET raised = excluded.raised",
    )
    .bind(to_column(guild))
    .bind(was)
    .bind(raised)
    .execute(conn)
    .await?;
    Ok(())
}
