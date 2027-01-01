// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Answers that somebody here sends to Discord, and which messages can be answered there.
//!
//! None of it is a column of the message: a Space without a sync looks at one flag in memory.

use std::collections::hash_map::Entry;
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicU8, Ordering};

use slimm_discord::ids::Kind;
use sqlx::{QueryBuilder, Sqlite, Transaction};

use super::people::number_of;
use crate::ids::{ChannelId, MessageId, Seq, UserId};
use crate::store::discord_import::words;
use crate::store::message_ops::insert_message_op;
use crate::store::{Message, Store, now_ms};

words!(ReplyState {
    Waiting = "waiting",
    Sent = "sent",
    Refused = "refused"
});

/// What the sync knows of one message, for whoever reads it.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct OnDiscord {
    /// It came from there through the sync, and an answer can go there.
    pub is_answerable: bool,
    /// Somebody here sends it there: `waiting`, `sent` or `refused`.
    pub sent: Option<&'static str>,
}

/// What a channel is to the sync, for every member.
pub(crate) const SYNC_WITH_ANSWERS: &str = "replies";
pub(crate) const SYNC_ONLY_IN: &str = "in";

/// Whether there ever was a sync. Only [`Store::create_discord_link`] makes one.
#[derive(Default)]
pub(in crate::store) struct SeenLink(AtomicU8);

const NEVER: u8 = 1;
const ONCE: u8 = 2;

impl SeenLink {
    pub(super) fn is_there(&self) {
        self.0.store(ONCE, Ordering::Relaxed);
    }
}

/// The channels in which an answer can go to Discord now. A thread is as open as its channel.
const ANSWERABLE: &str = "c.snowflake IS NOT NULL AND c.mode IN ('replies', 'both')
    AND c.closed_in IS NULL AND h.closed_in IS NULL AND c.closed_out IS NULL AND h.closed_out IS NULL
    AND EXISTS (SELECT 1 FROM discord_links WHERE state = 'running' AND may_write = 1 AND is_ending = 0)";

/// Queued once per message, in the step that asks for it. False where nothing is synced any more.
async fn queue(
    tx: &mut Transaction<'_, Sqlite>,
    message: MessageId,
    channel: ChannelId,
) -> sqlx::Result<bool> {
    let queued = sqlx::query(
        "INSERT INTO discord_link_outbox (message_id, line, channel_id)
         SELECT ?1, 'words', channel_id FROM discord_link_channels WHERE channel_id = ?2
         ON CONFLICT DO UPDATE SET version = version + 1, tries = 0, not_before = 0, why = NULL",
    )
    .bind(message)
    .bind(channel)
    .execute(&mut **tx)
    .await?;
    Ok(queued.rows_affected() > 0)
}

/// How an answer goes to Discord.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ToDiscord {
    /// Whether it calls whom it answers there, by the switch its author has for every reply.
    pub pings: bool,
}

/// In the transaction that stores the message, so that neither is there without the other.
pub(in crate::store) async fn send_to_discord(
    tx: &mut Transaction<'_, Sqlite>,
    (message, answer): (MessageId, ToDiscord),
    channel: ChannelId,
) -> sqlx::Result<()> {
    let state = match queue(tx, message, channel).await? {
        true => ReplyState::Waiting,
        false => ReplyState::Refused,
    };
    sqlx::query("INSERT INTO discord_link_replies (message_id, state, pings) VALUES (?, ?, ?)")
        .bind(message)
        .bind(state.as_str())
        .bind(answer.pings)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

impl Store {
    async fn has_discord_link(&self) -> anyhow::Result<bool> {
        let seen = &self.seen_discord_link.0;
        match seen.load(Ordering::Relaxed) {
            NEVER => return Ok(false),
            ONCE => return Ok(true),
            _ => {}
        }
        let any: bool = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM discord_links)")
            .fetch_one(&self.pool)
            .await?;
        let found = if any { ONCE } else { NEVER };
        // One that began meanwhile has said so itself.
        let _ = seen.compare_exchange(0, found, Ordering::Relaxed, Ordering::Relaxed);
        Ok(any)
    }

    /// What there is to say about these messages. Most have no entry.
    pub(crate) async fn on_discord(
        &self,
        messages: &[(MessageId, ChannelId, Seq)],
    ) -> anyhow::Result<HashMap<MessageId, OnDiscord>> {
        let mut found: HashMap<MessageId, OnDiscord> = HashMap::new();
        if messages.is_empty() || !self.has_discord_link().await? {
            return Ok(found);
        }
        let key = self.discord_key().await?;
        let mut began: HashMap<ChannelId, Option<i64>> = HashMap::new();
        for (id, channel, seq) in messages {
            if number_of(id.0, Kind::Message, &key).is_none() {
                continue;
            }
            let from = match began.entry(*channel) {
                Entry::Occupied(known) => *known.get(),
                Entry::Vacant(new) => *new.insert(self.answerable_from(*channel).await?),
            };
            if from.is_some_and(|from| seq.0 > from) {
                found.entry(*id).or_default().is_answerable = true;
            }
        }
        let mut query = QueryBuilder::new(
            "SELECT message_id, state FROM discord_link_replies WHERE message_id IN (",
        );
        let mut ids = query.separated(", ");
        for (id, ..) in messages {
            ids.push_bind(*id);
        }
        query.push(")");
        let rows: Vec<(MessageId, String)> = query.build_query_as().fetch_all(&self.pool).await?;
        for (id, state) in rows {
            found.entry(id).or_default().sent = Some(ReplyState::parse(&state)?.as_str());
        }
        Ok(found)
    }

    /// [`Self::on_discord`] for one that is not deleted.
    pub(crate) async fn message_on_discord(&self, id: MessageId) -> anyhow::Result<OnDiscord> {
        if !self.has_discord_link().await? {
            return Ok(OnDiscord::default());
        }
        let place: Option<(ChannelId, Seq)> = sqlx::query_as(
            "SELECT channel_id, seq FROM messages WHERE id = ? AND deleted_at IS NULL",
        )
        .bind(id)
        .fetch_optional(&self.pool)
        .await?;
        let Some((channel, seq)) = place else {
            return Ok(OnDiscord::default());
        };
        let found = self.on_discord(&[(id, channel, seq)]).await?;
        Ok(found.get(&id).copied().unwrap_or_default())
    }

    /// Whom a message means that came through the sync: that was decided when it arrived, by the
    /// accounts it names. `None` for every other one.
    pub(crate) async fn meant_through_discord(
        &self,
        id: MessageId,
    ) -> anyhow::Result<Option<HashSet<UserId>>> {
        if !self.has_discord_link().await? {
            return Ok(None);
        }
        let key = self.discord_key().await?;
        let is_synced: bool = number_of(id.0, Kind::Message, &key).is_some()
            && sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM messages m JOIN discord_link_channels c USING (channel_id)
                                 WHERE m.id = ? AND m.seq > c.came_from)",
            )
            .bind(id)
            .fetch_one(&self.pool)
            .await?;
        match is_synced {
            true => Ok(Some(self.mentioned_user_ids(id).await?)),
            false => Ok(None),
        }
    }

    /// What is numbered above this came through the sync and can be answered. `None` where no
    /// answer goes to Discord now.
    async fn answerable_from(&self, channel: ChannelId) -> anyhow::Result<Option<i64>> {
        let sql = format!(
            "SELECT c.came_from FROM discord_link_channels c
               LEFT JOIN discord_link_channels h ON h.channel_id = c.parent
              WHERE c.channel_id = ? AND {ANSWERABLE}"
        );
        Ok(sqlx::query_scalar(sqlx::AssertSqlSafe(sql))
            .bind(channel)
            .fetch_optional(&self.pool)
            .await?)
    }

    /// What every channel, or `only` one, is to the sync now. One it does not carry is not in it.
    pub(crate) async fn discord_syncs(
        &self,
        only: Option<ChannelId>,
    ) -> anyhow::Result<HashMap<ChannelId, &'static str>> {
        if !self.has_discord_link().await? {
            return Ok(HashMap::new());
        }
        let sql = format!(
            "SELECT c.channel_id, {ANSWERABLE} FROM discord_link_channels c
               LEFT JOIN discord_link_channels h ON h.channel_id = c.parent
              WHERE c.snowflake IS NOT NULL AND c.mode IN ('replies', 'both', 'in')
                AND c.closed_in IS NULL AND h.closed_in IS NULL
                AND EXISTS (SELECT 1 FROM discord_links WHERE state = 'running' AND is_ending = 0)
                AND (?1 IS NULL OR c.channel_id = ?1)"
        );
        let rows: Vec<(ChannelId, bool)> = sqlx::query_as(sqlx::AssertSqlSafe(sql))
            .bind(only)
            .fetch_all(&self.pool)
            .await?;
        let word = |takes_answers| match takes_answers {
            true => SYNC_WITH_ANSWERS,
            false => SYNC_ONLY_IN,
        };
        let rows = rows.into_iter();
        Ok(rows.map(|(id, answers)| (id, word(answers))).collect())
    }

    /// [`Self::discord_syncs`] of one channel.
    pub(crate) async fn discord_sync_of(
        &self,
        channel: ChannelId,
    ) -> anyhow::Result<Option<&'static str>> {
        Ok(self.discord_syncs(Some(channel)).await?.remove(&channel))
    }

    /// Whether an answer calls whom it answers on Discord. Its edits keep to that.
    pub(crate) async fn does_answer_ping(&self, message: MessageId) -> anyhow::Result<bool> {
        let pings: Option<bool> =
            sqlx::query_scalar("SELECT pings FROM discord_link_replies WHERE message_id = ?")
                .bind(message)
                .fetch_optional(&self.pool)
                .await?;
        Ok(pings.unwrap_or(false))
    }

    /// What became of an answer that was to go to Discord; `None` for every other message.
    pub(crate) async fn discord_reply(
        &self,
        message: MessageId,
    ) -> anyhow::Result<Option<ReplyState>> {
        let state: Option<String> =
            sqlx::query_scalar("SELECT state FROM discord_link_replies WHERE message_id = ?")
                .bind(message)
                .fetch_optional(&self.pool)
                .await?;
        state.as_deref().map(ReplyState::parse).transpose()
    }

    /// Answers that are still on their way.
    pub(crate) async fn waiting_discord_replies(&self) -> anyhow::Result<Vec<MessageId>> {
        Ok(sqlx::query_scalar(
            "SELECT message_id FROM discord_link_replies WHERE state = 'waiting'",
        )
        .fetch_all(&self.pool)
        .await?)
    }

    /// Writes down what became of an answer, and files it like an edit nobody made, so that a
    /// client that is away hears of it. `None` when that is no news.
    pub(crate) async fn set_discord_reply(
        &self,
        message: MessageId,
        state: ReplyState,
    ) -> anyhow::Result<Option<(Message, i64)>> {
        let Some(known) = self.message(message).await? else {
            return Ok(None);
        };
        let mut tx = self.begin_write().await?;
        let changed = sqlx::query(
            "UPDATE discord_link_replies SET state = ?2 WHERE message_id = ?1 AND state != ?2",
        )
        .bind(message)
        .bind(state.as_str())
        .execute(&mut *tx)
        .await?;
        if changed.rows_affected() == 0 {
            return Ok(None);
        }
        if state == ReplyState::Waiting && !queue(&mut tx, message, known.channel_id).await? {
            return Ok(None);
        }
        if state == ReplyState::Refused {
            // Nothing of it goes later by itself; whoever wrote it may ask again.
            sqlx::query("DELETE FROM discord_link_outbox WHERE message_id = ? AND line = 'words'")
                .bind(message)
                .execute(&mut *tx)
                .await?;
        }
        let op = insert_message_op(&mut tx, known.channel_id, message, "edit", None, now_ms());
        let op_seq = op.await?;
        tx.commit().await?;
        Ok(Some((known, op_seq)))
    }
}
