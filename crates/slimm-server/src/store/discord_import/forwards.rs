// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What copied forwards came from. Mostly that is in another channel, which may be copied later or never.

use slimm_discord::ids::Kind;
use sqlx::{QueryBuilder, SqliteConnection};
use uuid::Uuid;

use super::pages::{PlacedMessage, Target, written_at};
use super::{parts, to_column};

/// The forwarded words. Which message they are from is told by [`link`].
pub(super) async fn insert(
    conn: &mut SqliteConnection,
    target: &Target<'_>,
    messages: &[&PlacedMessage],
) -> anyhow::Result<()> {
    let rows: Vec<_> = messages
        .iter()
        .filter_map(|m| Some((m.id, m.forward.as_ref()?)))
        .collect();
    let head = "INSERT INTO message_forwards (message_id, origin_message_id, origin_channel_id, origin_created_at, origin_content) ";
    parts::insert(conn, (head, ""), &rows, |row, (id, forward)| {
        row.push_bind(*id)
            .push_bind(Uuid::nil())
            .push_bind(forward.channel.imported_uuid(Kind::Channel, target.key))
            .push_bind(forward.written_ms)
            .push_bind(&forward.content);
    })
    .await?;
    let head = "INSERT OR REPLACE INTO discord_forward_origins (message_id, origin, snowflake, channel, written_at) ";
    parts::insert(conn, (head, ""), &rows, |row, (id, forward)| {
        row.push_bind(*id)
            .push_bind(forward.message.imported_uuid(Kind::Message, target.key))
            .push_bind(to_column(forward.message))
            .push_bind(to_column(forward.channel))
            .push_bind(written_at(forward.message));
    })
    .await
}

/// Leads the forwards among `added`, and those of `added`, to their originals and who wrote them.
/// The id of one may be in use by a message of somebody here, so it has to be in the channel Discord
/// names and as old as its number says. One that is deleted here would take its forwards along.
pub(super) async fn link(
    conn: &mut SqliteConnection,
    added: &[&PlacedMessage],
) -> anyhow::Result<()> {
    if added.is_empty() {
        return Ok(());
    }
    let mut query = QueryBuilder::new(
        "UPDATE message_forwards SET origin_message_id = found.origin, origin_author_id = found.author_id
           FROM (SELECT f.message_id, f.origin, original.author_id FROM discord_forward_origins f
                  CROSS JOIN messages original ON original.id = f.origin
                  CROSS JOIN discord_channels c ON c.channel_id = original.channel_id
                  WHERE c.snowflake = f.channel AND original.created_at = f.written_at
                    AND original.deleted_at IS NULL AND (f.message_id IN (",
    );
    for (n, between) in [") OR f.origin IN (", "))) found"].iter().enumerate() {
        let mut ids = query.separated(", ");
        let some = added.iter().filter(|m| n == 1 || m.forward.is_some());
        for message in some {
            ids.push_bind(message.id);
        }
        query.push(between);
    }
    query.push(" WHERE message_forwards.message_id = found.message_id");
    query.build().execute(conn).await?;
    Ok(())
}
