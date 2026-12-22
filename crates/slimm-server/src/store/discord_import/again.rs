// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a later copy finds: channels that were deleted here and come back, threads that
//! still have no message, and rules that changed on Discord.

use std::collections::HashMap;

use slimm_discord::ids::Snowflake;
use slimm_discord::inbound_space::Rule;
use uuid::Uuid;

use super::blocks::blocked_among;
use super::from_column;
use super::pages::{PlacedMessage, Target, attach_thread, link_replies};
use super::parts::insert_parts;
use super::structure::target;
use crate::ids::{ChannelId, RoleId, UserId};
use crate::permissions::{Overwrite, Permissions, evaluate};
use crate::store::{Store, now_ms};

/// Everything of a message that comes from Discord alone and outlives its deletion.
const KEPT_PARTS: [&str; 5] = [
    "imported_message_extras",
    "imported_reactions",
    "message_link_preview_suppressions",
    "message_forwards",
    "discord_import_files",
];

impl Store {
    /// Messages that went with their channel come back in their old places.
    pub(crate) async fn restore_discord_messages(
        &self,
        key: &[u8; 32],
        (channel, channel_id): (Snowflake, ChannelId),
        messages: &[(PlacedMessage, Option<UserId>)],
    ) -> anyhow::Result<usize> {
        let mut tx = self.begin_write().await?;
        let authors = messages.iter().filter_map(|(message, _)| message.author);
        let blocked = blocked_among(&mut tx, key, authors).await?;
        let mut back = Vec::new();
        for (message, author) in messages {
            if message
                .author
                .is_some_and(|author| blocked.contains(&author))
            {
                continue;
            }
            let done = sqlx::query(
                "UPDATE messages SET deleted_at = NULL, content = ?, edited_at = ?, author_id = COALESCE(?, author_id)
                  WHERE id = ? AND channel_id = ? AND deleted_at IS NOT NULL",
            )
            .bind(&message.content)
            .bind(message.edited_at)
            .bind(author)
            .bind(message.id)
            .bind(channel_id)
            .execute(&mut *tx)
            .await?;
            if done.rows_affected() == 0 {
                continue;
            }
            for table in KEPT_PARTS {
                let sql = format!("DELETE FROM {table} WHERE message_id = ?");
                sqlx::query(sqlx::AssertSqlSafe(sql))
                    .bind(message.id)
                    .execute(&mut *tx)
                    .await?;
            }
            // A poll keeps the votes of members, so the one that is here stays.
            let has_poll: bool =
                sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM polls WHERE message_id = ?)")
                    .bind(message.id)
                    .fetch_one(&mut *tx)
                    .await?;
            let poll = message.poll.clone().filter(|_| !has_poll);
            let votes = message.poll.iter().filter(|_| has_poll);
            for (n, (_, votes)) in votes.flat_map(|poll| poll.options.iter().enumerate()) {
                sqlx::query(
                    "INSERT INTO imported_poll_votes (message_id, position, count)
                     SELECT message_id, position, ?3 FROM poll_options
                      WHERE message_id = ?1 AND position = ?2 AND ?3 > 0 ON CONFLICT DO NOTHING",
                )
                .bind(message.id)
                .bind(n as i64)
                .bind(*votes)
                .execute(&mut *tx)
                .await?;
            }
            back.push(PlacedMessage {
                poll,
                ..message.clone()
            });
            crate::store::message_ops::insert_message_op(
                &mut tx,
                channel_id,
                crate::ids::MessageId(message.id),
                "edit",
                None,
                now_ms(),
            )
            .await?;
        }
        if back.is_empty() {
            tx.commit().await?;
            return Ok(0);
        }
        let target = Target {
            key,
            channel,
            channel_id,
        };
        let back: Vec<&PlacedMessage> = back.iter().collect();
        insert_parts(&mut tx, &target, &back).await?;
        link_replies(&mut tx, key, &back).await?;
        tx.commit().await?;
        Ok(back.len())
    }

    /// Hangs a thread off the message it was opened on, when that is here.
    pub(crate) async fn attach_discord_thread(
        &self,
        parent: ChannelId,
        thread: Snowflake,
        message: Uuid,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let is_here: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM messages WHERE id = ? AND channel_id = ? AND deleted_at IS NULL)",
        )
        .bind(message)
        .bind(parent)
        .fetch_one(&mut *tx)
        .await?;
        let done = is_here && attach_thread(&mut tx, thread, message).await?;
        tx.commit().await?;
        Ok(done)
    }

    /// Channels with threads nobody sees yet, and how many of them each has.
    pub(crate) async fn discord_channels_with_hidden_threads(
        &self,
        guild: i64,
    ) -> anyhow::Result<Vec<(Snowflake, i64)>> {
        let rows: Vec<(i64, i64)> = sqlx::query_as(
            "SELECT d.parent, COUNT(*) FROM discord_channels d JOIN channels c ON c.id = d.channel_id
              WHERE d.guild_id = ? AND d.kind IN (10, 11) AND d.parent IS NOT NULL
                AND c.parent_message_id IS NULL GROUP BY d.parent",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows
            .map(|(parent, count)| (from_column(parent), count))
            .collect())
    }

    /// The rules every channel had on Discord when it was made here.
    pub(crate) async fn discord_rules_when_placed(
        &self,
        guild: i64,
    ) -> anyhow::Result<HashMap<Snowflake, (ChannelId, serde_json::Value)>> {
        let rows: Vec<(i64, ChannelId, String)> = sqlx::query_as(
            "SELECT snowflake, channel_id, rules FROM discord_channels
              WHERE guild_id = ? AND channel_id IS NOT NULL AND kind NOT IN (4, 10, 11, 12)",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        rows.into_iter()
            .map(|(id, channel, rules)| {
                Ok((from_column(id), (channel, serde_json::from_str(&rules)?)))
            })
            .collect()
    }

    /// Whether somebody with only this role, or this person, sees a channel here. A copied
    /// person sees nothing: nobody can sign in as one.
    pub(crate) async fn is_discord_channel_open_to(
        &self,
        channel: ChannelId,
        (is_role, id): (bool, Snowflake),
        (everyone, key): ((Snowflake, RoleId), &[u8; 32]),
    ) -> anyhow::Result<bool> {
        let rule = Rule {
            is_role,
            target: id,
            allow: 0,
            deny: 0,
        };
        let mut conn = self.pool.acquire().await?;
        let (_, target) = target(&mut conn, &rule, everyone, key).await?;
        if !is_role {
            let signs_in: bool = sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM users WHERE id = ? AND is_webhook = 0 AND deleted_at IS NULL)",
            )
            .bind(target)
            .fetch_one(&mut *conn)
            .await?;
            drop(conn);
            let view = Permissions::VIEW_CHANNEL;
            return Ok(signs_in && self.has_permission(UserId(target), channel, view).await?);
        }
        let mut rights = Vec::new();
        for role in [everyone.1.0, target] {
            let bits: Option<i64> =
                sqlx::query_scalar("SELECT permissions FROM roles WHERE id = ?")
                    .bind(role)
                    .fetch_optional(&mut *conn)
                    .await?;
            // A role that was deleted here lets nobody in.
            let Some(bits) = bits else { return Ok(false) };
            let rule: Option<(i64, i64)> = sqlx::query_as(
                "SELECT allow, deny FROM channel_overwrites
                  WHERE channel_id = ? AND target_type = 'role' AND target_id = ?",
            )
            .bind(channel)
            .bind(role)
            .fetch_optional(&mut *conn)
            .await?;
            let rule = rule.map(|(allow, deny)| Overwrite {
                allow: Permissions::from_bits(allow),
                deny: Permissions::from_bits(deny),
            });
            rights.push((Permissions::from_bits(bits), rule));
        }
        let own: Vec<Overwrite> = match target == everyone.1.0 {
            true => Vec::new(),
            false => rights[1].1.into_iter().collect(),
        };
        let seen = evaluate(rights[0].0, &[rights[1].0], rights[0].1, &own, None);
        Ok(seen.contains(Permissions::VIEW_CHANNEL))
    }
}
