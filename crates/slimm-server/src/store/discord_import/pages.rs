// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One page of history in one transaction, together with the place the walk goes on from.

use std::collections::HashMap;

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound::Poll;
use slimm_discord::inbound_cards::Card;
use sqlx::{QueryBuilder, Row, SqliteConnection};
use uuid::Uuid;

use super::blocks::{LeftOut, blocked_among};
use super::counts::{Uneven, write_uneven};
use super::jobs::{Note, write_notes};
use super::numbers::settle_numbers;
use super::parts::insert_parts;
use super::people::save_person;
use super::{PersonRow, SEQ_STEP, forwards, to_column};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{Store, now_ms};

/// A file that is fetched after its message is in place.
#[derive(Debug, Clone)]
pub(crate) struct WantedFile {
    pub snowflake: Snowflake,
    pub address: String,
    pub filename: String,
    pub size: i64,
    pub spoiler: bool,
    pub voice: Option<(i64, Vec<u8>)>,
    pub gif: Option<WantedGif>,
    /// The message only links to it.
    pub is_link: bool,
}

/// What a file that is the gif of a link has beside the rest.
#[derive(Debug, Clone)]
pub(crate) struct WantedGif {
    pub link: String,
    /// Another address of the same video.
    pub elsewhere: Option<String>,
    pub size: Option<(i64, i64)>,
}

#[derive(Debug, Clone)]
pub(crate) struct WantedForward {
    pub message: Snowflake,
    pub channel: Snowflake,
    pub content: String,
    pub written_ms: i64,
}

/// A reaction whose emoji had no name here when its message was read.
#[derive(Debug, Clone)]
pub(crate) struct Nameless {
    /// So many of the message's other reactions stand before it.
    pub before: usize,
    pub emoji: Snowflake,
    pub count: i64,
}

/// A message in slim-m's terms, ready to be written.
#[derive(Debug, Clone, Default)]
pub(crate) struct PlacedMessage {
    pub id: Uuid,
    pub snowflake: Snowflake,
    pub author: Option<Snowflake>,
    /// A webhook's name on this one message.
    pub shown_as: Option<String>,
    /// The address of a webhook's picture on this one message.
    pub shown_with: Option<String>,
    pub content: String,
    pub created_at: i64,
    pub edited_at: Option<i64>,
    pub reply_to: Option<Snowflake>,
    pub thread: Option<Snowflake>,
    pub files: Vec<WantedFile>,
    pub cards: Vec<Card>,
    pub components: Option<String>,
    pub reactions: Vec<(String, i64)>,
    pub nameless: Vec<Nameless>,
    pub poll: Option<Poll>,
    pub forward: Option<WantedForward>,
    pub without_previews: bool,
    pub extras: Option<String>,
}

impl PlacedMessage {
    /// A line written here so that a thread has something to hang off.
    pub(super) fn is_made_up(&self) -> bool {
        self.snowflake.0 == 0
    }

    /// Whether anything of it could be missing here.
    pub fn has_content(&self) -> bool {
        let is_empty = self.content.is_empty() && self.files.is_empty() && self.cards.is_empty();
        !is_empty || self.components.is_some()
    }
}

pub(crate) struct Page<'a> {
    pub import: Uuid,
    pub key: &'a [u8; 32],
    pub guild: Snowflake,
    pub channel: Snowflake,
    pub channel_id: ChannelId,
    /// Newest first, as Discord sends them.
    pub messages: &'a [PlacedMessage],
    /// Everybody in it that is not known yet.
    pub people: &'a [PersonRow],
    /// What the next page is older than; the same as before when this is the last.
    pub before: Option<Snowflake>,
    pub notes: &'a [Note],
    /// The end of the channel's history, so the check comes next.
    pub is_last: bool,
    /// Messages of the page that were not placed, and why.
    pub uneven: &'a [(Snowflake, Uneven)],
}

#[derive(Debug, Default)]
pub(crate) struct Written {
    pub people: Vec<(Snowflake, UserId)>,
}

/// What a batch of inserts needs to know about where it goes.
pub(in crate::store) struct Target<'a> {
    pub key: &'a [u8; 32],
    pub channel: Snowflake,
    pub channel_id: ChannelId,
}

impl Store {
    /// All of a page or nothing of it, so a stop at any moment neither loses nor doubles a message.
    pub(crate) async fn write_discord_page(
        &self,
        page: &Page<'_>,
        authors: &HashMap<Snowflake, UserId>,
    ) -> anyhow::Result<Written> {
        self.write_discord_pages(&[(page, authors)]).await
    }

    /// Pages of several channels in one go, which waits for the disk once.
    pub(crate) async fn write_discord_pages(
        &self,
        pages: &[(&Page<'_>, &HashMap<Snowflake, UserId>)],
    ) -> anyhow::Result<Written> {
        let names_shown = self.imported_names_shown().await?;
        let mut tx = self.begin_write().await?;
        let mut people = Vec::new();
        for (page, authors) in pages {
            people.extend(write_page(&mut tx, page, authors, names_shown).await?);
        }
        tx.commit().await?;
        // A copied poll may still be open.
        self.alarms.poll_end.ring();
        Ok(Written { people })
    }
}

async fn write_page(
    tx: &mut SqliteConnection,
    page: &Page<'_>,
    authors: &HashMap<Snowflake, UserId>,
    names_shown: bool,
) -> anyhow::Result<Vec<(Snowflake, UserId)>> {
    let mut people = Vec::with_capacity(page.people.len());
    let ids = page.people.iter().map(|person| Snowflake(person.snowflake));
    let blocked = blocked_among(tx, page.key, ids).await?;
    let welcome = |person: &&PersonRow| !blocked.contains(&Snowflake(person.snowflake));
    for person in page.people.iter().filter(welcome) {
        let user = save_person(tx, (page.guild, page.key), person, names_shown).await?;
        people.push((Snowflake(person.snowflake), user));
    }
    let next: i64 = sqlx::query_scalar("SELECT next_seq FROM discord_channels WHERE snowflake = ?")
        .bind(to_column(page.channel))
        .fetch_one(&mut *tx)
        .await?;
    let fresh: HashMap<_, _> = people.iter().copied().collect();
    let author = |id: &Snowflake| fresh.get(id).or_else(|| authors.get(id)).copied();
    let placed: Vec<_> = page
        .messages
        .iter()
        .enumerate()
        .rev()
        .map(|(n, m)| {
            (
                next - n as i64 * SEQ_STEP,
                m,
                m.author.as_ref().and_then(author),
            )
        })
        .collect();
    let target = Target {
        key: page.key,
        channel: page.channel,
        channel_id: page.channel_id,
    };
    let added = insert_messages(tx, &target, &placed).await?;
    sqlx::query(
            "UPDATE discord_channels SET before = COALESCE(?, before), next_seq = ?, copied = copied + ?,
                    state = ? WHERE snowflake = ?",
        )
        .bind(page.before.map(to_column))
        .bind(next - page.messages.len() as i64 * SEQ_STEP)
        .bind(added as i64)
        .bind(if page.is_last { "checking" } else { "reading" })
        .bind(to_column(page.channel))
        .execute(&mut *tx)
        .await?;
    write_uneven(tx, page.key, page.channel, page.uneven).await?;
    write_notes(tx, page.import, page.notes).await?;
    Ok(people)
}

/// Oldest first, so that a reply finds its original when both are in one batch.
pub(in crate::store) async fn insert_messages(
    conn: &mut SqliteConnection,
    target: &Target<'_>,
    placed: &[(i64, &PlacedMessage, Option<UserId>)],
) -> anyhow::Result<usize> {
    // Asked where it is written: somebody may ask to be left out while their page is on its way.
    let authors = placed.iter().filter_map(|(_, message, _)| message.author);
    let blocked = blocked_among(conn, target.key, authors).await?;
    let is_theirs = |message: &PlacedMessage| message.author.is_some_and(|a| blocked.contains(&a));
    let (theirs, placed): (Vec<_>, Vec<_>) = placed
        .iter()
        .copied()
        .partition(|(_, message, _)| is_theirs(message) && !message.is_made_up());
    let left_out: Vec<_> = theirs
        .iter()
        .map(|(_, message, _)| (message.snowflake, Uneven::LeftOut))
        .collect();
    write_uneven(conn, target.key, target.channel, &left_out).await?;
    if placed.is_empty() {
        return Ok(0);
    }
    let left_out = LeftOut::read(conn, target.key).await?;
    let cleaned = placed.iter().map(|(_, m, _)| left_out.out_of_message(m));
    let cleaned: Vec<_> = cleaned.collect::<anyhow::Result<_>>()?;
    let placed: Vec<_> = placed
        .iter()
        .zip(&cleaned)
        .map(|((seq, _, author), message)| (*seq, message.as_ref(), *author))
        .collect();
    let mut query = QueryBuilder::new(
        "INSERT INTO messages (id, channel_id, author_id, seq, content, created_at, edited_at) ",
    );
    query.push_values(&placed, |mut row, (seq, message, author)| {
        row.push_bind(message.id)
            .push_bind(target.channel_id)
            .push_bind(author.filter(|_| !is_theirs(message)))
            .push_bind(*seq)
            .push_bind(&message.content)
            .push_bind(message.created_at)
            .push_bind(message.edited_at);
    });
    query.push(" ON CONFLICT DO NOTHING RETURNING id");
    let rows = query.build().fetch_all(&mut *conn).await?;
    let added: std::collections::HashSet<Uuid> = rows
        .iter()
        .map(|row| row.try_get("id"))
        .collect::<Result<_, _>>()?;
    let skipped = placed.iter().map(|(_, message, _)| *message);
    let skipped: Vec<_> = skipped.filter(|m| !added.contains(&m.id)).collect();
    let taken = must_be_here(conn, target.channel_id, &skipped).await?;
    write_uneven(conn, target.key, target.channel, &taken).await?;
    let kept: Vec<&PlacedMessage> = placed
        .iter()
        .map(|(_, message, _)| *message)
        .filter(|message| added.contains(&message.id))
        .collect();
    let ids: Vec<Uuid> = kept.iter().map(|message| message.id).collect();
    settle_numbers(conn, target.key, Kind::Message, &ids).await?;
    insert_parts(conn, target, &kept).await?;
    for message in &kept {
        if let Some(thread) = message.thread {
            attach_thread(conn, thread, message.id).await?;
        }
    }
    link_replies(conn, target, &kept).await?;
    forwards::link(conn, &kept).await?;
    Ok(added.len())
}

/// A message is passed over only because it is here already. One whose place was taken would be lost without a word,
/// so its page is given back and tried again. Returned are those whose id a message in another channel has.
async fn must_be_here(
    conn: &mut SqliteConnection,
    channel: ChannelId,
    messages: &[&PlacedMessage],
) -> anyhow::Result<Vec<(Snowflake, Uneven)>> {
    if messages.is_empty() {
        return Ok(Vec::new());
    }
    let mut query = QueryBuilder::new("SELECT id, channel_id FROM messages WHERE id IN (");
    let mut list = query.separated(", ");
    for message in messages {
        list.push_bind(message.id);
    }
    query.push(")");
    let here: HashMap<Uuid, ChannelId> = query
        .build_query_as()
        .fetch_all(conn)
        .await?
        .into_iter()
        .collect();
    let lost = messages.len() - here.len();
    anyhow::ensure!(lost == 0, "the places of {lost} copied messages are taken");
    let elsewhere = messages
        .iter()
        .filter(|m| !m.is_made_up() && here.get(&m.id).is_some_and(|at| *at != channel));
    Ok(elsewhere.map(|m| (m.snowflake, Uneven::Taken)).collect())
}

/// Hangs a thread off its message and brings it into sight; a private one has no message.
pub(super) async fn attach_thread(
    conn: &mut SqliteConnection,
    thread: Snowflake,
    message: Uuid,
) -> anyhow::Result<bool> {
    let done = sqlx::query(
        "UPDATE channels SET parent_message_id = ?, deleted_at = NULL
          WHERE parent_message_id IS NULL
            AND id = (SELECT channel_id FROM discord_channels WHERE snowflake = ? AND kind IN (10, 11))",
    )
    .bind(message)
    .bind(to_column(thread))
    .execute(conn)
    .await?;
    Ok(done.rows_affected() == 1)
}

/// History comes newest first, so most replies wait here for the original to arrive. Its id may be
/// in use by a message in another channel, which is not what was answered.
pub(super) async fn link_replies(
    conn: &mut SqliteConnection,
    target: &Target<'_>,
    added: &[&PlacedMessage],
) -> anyhow::Result<()> {
    let answers: Vec<(Snowflake, Uuid)> = added
        .iter()
        .filter_map(|message| Some((message.reply_to?, message.id)))
        .collect();
    if !answers.is_empty() {
        let mut query = QueryBuilder::new(
            "INSERT INTO discord_import_replies (parent, child) SELECT column1, column3 FROM (",
        );
        query.push_values(&answers, |mut row, (parent, child)| {
            row.push_bind(to_column(*parent))
                .push_bind(parent.imported_uuid(Kind::Message, target.key))
                .push_bind(*child);
        });
        query.push(
            ") WHERE NOT EXISTS (SELECT 1 FROM messages WHERE id = column2 AND channel_id = ",
        );
        query.push_bind(target.channel_id);
        query.push(") ON CONFLICT DO NOTHING");
        query.build().execute(&mut *conn).await?;
    }
    let mut query = QueryBuilder::new("DELETE FROM discord_import_replies WHERE parent IN (");
    let mut ids = query.separated(", ");
    for message in added {
        ids.push_bind(to_column(message.snowflake));
    }
    query.push(") RETURNING parent, child");
    let waited = query.build().fetch_all(&mut *conn).await?;
    let mut pairs = answers;
    for row in waited {
        pairs.push((
            super::from_column(row.try_get("parent")?),
            row.try_get("child")?,
        ));
    }
    for some in pairs.chunks(500) {
        let mut query = QueryBuilder::new("UPDATE messages SET reply_to_id = pair.column1 FROM (");
        query.push_values(some, |mut row, (parent, child)| {
            row.push_bind(parent.imported_uuid(Kind::Message, target.key))
                .push_bind(*child);
        });
        query.push(
            ") pair WHERE messages.id = pair.column2 AND EXISTS (SELECT 1 FROM messages original
                WHERE original.id = pair.column1 AND original.channel_id = messages.channel_id)",
        );
        query.build().execute(&mut *conn).await?;
    }
    Ok(())
}

impl Store {
    /// Pins of one channel; those of messages that were not copied are left out.
    pub(crate) async fn pin_discord_messages(
        &self,
        channel: ChannelId,
        pins: &[(MessageId, i64)],
    ) -> anyhow::Result<usize> {
        let mut tx = self.begin_write().await?;
        let mut added = 0;
        for (message, at) in pins {
            let done = sqlx::query(
                "INSERT INTO pinned_messages (channel_id, message_id, pinned_at)
                 SELECT channel_id, id, ? FROM messages WHERE id = ? AND channel_id = ? AND deleted_at IS NULL
                 ON CONFLICT DO NOTHING",
            )
            .bind(at)
            .bind(message)
            .bind(channel)
            .execute(&mut *tx)
            .await?;
            added += done.rows_affected() as usize;
        }
        tx.commit().await?;
        Ok(added)
    }

    /// Replies whose original was deleted on Discord: the number stays with the message.
    pub(crate) async fn settle_discord_replies(&self) -> anyhow::Result<i64> {
        let mut all = 0;
        loop {
            let mut tx = self.begin_write().await?;
            sqlx::query(
                "INSERT INTO imported_message_extras (message_id, body)
                 SELECT child, json_object('reply_to', CAST(parent AS TEXT))
                   FROM (SELECT child, parent FROM discord_import_replies ORDER BY child LIMIT 500) WHERE true
                 ON CONFLICT DO UPDATE SET body = json_patch(body, excluded.body)",
            )
            .execute(&mut *tx)
            .await?;
            let settled = sqlx::query(
                "DELETE FROM discord_import_replies WHERE child IN
                   (SELECT child FROM discord_import_replies ORDER BY child LIMIT 500)",
            )
            .execute(&mut *tx)
            .await?
            .rows_affected();
            tx.commit().await?;
            all += settled as i64;
            if settled < 500 {
                return Ok(all);
            }
        }
    }
}

/// When a message was written, from its number alone.
pub(crate) fn written_at(id: Snowflake) -> i64 {
    i64::try_from(id.unix_ms()).unwrap_or_else(|_| now_ms())
}
