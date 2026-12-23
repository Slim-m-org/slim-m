// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Everything a message has beside its text, written for a whole page with one
//! statement per table: hundreds of small ones took longer than the messages themselves.

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::query_builder::Separated;
use sqlx::{QueryBuilder, Sqlite, SqliteConnection};

use super::pages::{PlacedMessage, Target};
use super::to_column;
use crate::store::now_ms;

type Row<'a> = Separated<'a, Sqlite, &'static str>;

/// Keeps the number of bound values far under what SQLite takes.
const ROWS_AT_ONCE: usize = 500;

async fn insert<T: Sync>(
    conn: &mut SqliteConnection,
    (head, tail): (&'static str, &'static str),
    rows: &[T],
    bind: impl Fn(&mut Row<'_>, &T) + Send + Sync,
) -> anyhow::Result<()> {
    for some in rows.chunks(ROWS_AT_ONCE) {
        let mut query = QueryBuilder::new(head);
        query.push_values(some, |mut row, item| bind(&mut row, item));
        query.push(tail);
        query.build().execute(&mut *conn).await?;
    }
    Ok(())
}

pub(super) async fn insert_parts(
    conn: &mut SqliteConnection,
    target: &Target<'_>,
    messages: &[&PlacedMessage],
) -> anyhow::Result<()> {
    insert_texts(conn, messages).await?;
    insert_reactions(conn, messages).await?;
    insert_cards(conn, messages).await?;
    insert_polls(conn, target, messages).await?;
    insert_forwards(conn, target, messages).await?;
    insert_files(conn, to_column(target.channel), messages).await
}

pub(super) async fn insert_texts(
    conn: &mut SqliteConnection,
    messages: &[&PlacedMessage],
) -> anyhow::Result<()> {
    type Text = fn(&PlacedMessage) -> Option<&String>;
    let tables: [(&'static str, Text); 4] = [
        (
            "INSERT INTO webhook_message_usernames (message_id, username) ",
            |m| m.shown_as.as_ref(),
        ),
        (
            "INSERT INTO webhook_message_pictures (message_id, url) ",
            |m| m.shown_with.as_ref(),
        ),
        (
            "INSERT INTO message_components (message_id, components) ",
            |m| m.components.as_ref(),
        ),
        (
            "INSERT INTO imported_message_extras (message_id, body) ",
            |m| m.extras.as_ref(),
        ),
    ];
    for (head, text) in tables {
        let rows: Vec<_> = messages
            .iter()
            .filter_map(|m| Some((m.id, text(m)?)))
            .collect();
        insert(conn, (head, ""), &rows, |row, (id, text)| {
            row.push_bind(*id).push_bind(*text);
        })
        .await?;
    }
    let rows: Vec<_> = messages.iter().filter(|m| m.without_previews).collect();
    let head = "INSERT INTO message_link_preview_suppressions (message_id, suppressed_at) ";
    insert(conn, (head, ""), &rows, |row, m| {
        row.push_bind(m.id).push_bind(m.created_at);
    })
    .await
}

pub(super) async fn insert_reactions(
    conn: &mut SqliteConnection,
    messages: &[&PlacedMessage],
) -> anyhow::Result<()> {
    let rows: Vec<_> = messages
        .iter()
        .flat_map(|m| m.reactions.iter().enumerate().map(|(n, r)| (m.id, n, r)))
        .collect();
    let sql = (
        "INSERT INTO imported_reactions (message_id, emoji, count, position) ",
        " ON CONFLICT DO UPDATE SET count = count + excluded.count",
    );
    insert(conn, sql, &rows, |row, (id, position, (emoji, count))| {
        row.push_bind(*id)
            .push_bind(emoji)
            .push_bind(*count)
            .push_bind(*position as i64);
    })
    .await
}

pub(super) async fn insert_cards(
    conn: &mut SqliteConnection,
    messages: &[&PlacedMessage],
) -> anyhow::Result<()> {
    let cards: Vec<_> = messages
        .iter()
        .flat_map(|m| m.cards.iter().enumerate().map(|(n, card)| (m.id, n, card)))
        .collect();
    let head = "INSERT INTO message_embeds (message_id, position, title, description, url, color, author_name,
                                            author_url, footer_text, embed_timestamp, image_url, thumbnail_url) ";
    insert(conn, (head, ""), &cards, |row, (id, position, card)| {
        row.push_bind(*id)
            .push_bind(*position as i64)
            .push_bind(&card.title)
            .push_bind(&card.description)
            .push_bind(&card.url)
            .push_bind(card.color)
            .push_bind(&card.author_name)
            .push_bind(&card.author_url)
            .push_bind(&card.footer)
            .push_bind(card.timestamp_ms)
            .push_bind(&card.image)
            .push_bind(&card.thumbnail);
    })
    .await?;
    let fields: Vec<_> = cards
        .iter()
        .flat_map(|(id, position, card)| {
            let fields = card.fields.iter().enumerate();
            fields.map(move |(n, field)| (*id, *position, n, field))
        })
        .collect();
    let head = "INSERT INTO message_embed_fields (message_id, position, field_index, name, value, inline) ";
    insert(
        conn,
        (head, ""),
        &fields,
        |row, (id, position, n, field)| {
            row.push_bind(*id)
                .push_bind(*position as i64)
                .push_bind(*n as i64)
                .push_bind(&field.name)
                .push_bind(&field.value)
                .push_bind(field.inline);
        },
    )
    .await
}

async fn insert_polls(
    conn: &mut SqliteConnection,
    target: &Target<'_>,
    messages: &[&PlacedMessage],
) -> anyhow::Result<()> {
    let polls: Vec<_> = messages
        .iter()
        .filter_map(|m| Some((*m, m.poll.as_ref()?)))
        .collect();
    let head = "INSERT INTO polls (message_id, channel_id, question, close_at, created_at, multiple, end_told) ";
    let now = now_ms();
    insert(conn, (head, ""), &polls, |row, (message, poll)| {
        row.push_bind(message.id)
            .push_bind(target.channel_id)
            .push_bind(&poll.question)
            .push_bind(poll.closes_ms)
            .push_bind(message.created_at)
            .push_bind(poll.multiple)
            .push_bind(poll.closes_ms.is_some_and(|at| at <= now));
    })
    .await?;
    let options: Vec<_> = polls
        .iter()
        .flat_map(|(message, poll)| {
            let options = poll.options.iter().enumerate();
            options.map(move |(n, (label, _))| (message.id, n as i64, label))
        })
        .collect();
    let head = "INSERT INTO poll_options (message_id, position, label) ";
    insert(conn, (head, ""), &options, |row, (id, position, label)| {
        row.push_bind(*id).push_bind(*position).push_bind(*label);
    })
    .await?;
    insert_votes(conn, messages).await
}

pub(super) async fn insert_votes(
    conn: &mut SqliteConnection,
    messages: &[&PlacedMessage],
) -> anyhow::Result<()> {
    let polls = messages
        .iter()
        .filter_map(|m| Some((m.id, m.poll.as_ref()?)));
    let votes: Vec<_> = polls
        .flat_map(|(id, poll)| {
            let options = poll.options.iter().enumerate();
            options.map(move |(n, (_, votes))| (id, n as i64, *votes))
        })
        .filter(|(.., votes)| *votes > 0)
        .collect();
    let head = "INSERT INTO imported_poll_votes (message_id, position, count) ";
    insert(conn, (head, ""), &votes, |row, (id, position, votes)| {
        row.push_bind(*id).push_bind(*position).push_bind(*votes);
    })
    .await
}

async fn insert_forwards(
    conn: &mut SqliteConnection,
    target: &Target<'_>,
    messages: &[&PlacedMessage],
) -> anyhow::Result<()> {
    let rows: Vec<_> = messages
        .iter()
        .filter_map(|m| Some((m.id, m.forward.as_ref()?)))
        .collect();
    let named = |id: Snowflake, kind| id.imported_uuid(kind, target.key);
    let head = "INSERT INTO message_forwards (message_id, origin_message_id, origin_channel_id, origin_created_at, origin_content) ";
    insert(conn, (head, ""), &rows, |row, (id, forward)| {
        row.push_bind(*id)
            .push_bind(named(forward.message, Kind::Message))
            .push_bind(named(forward.channel, Kind::Channel))
            .push_bind(forward.written_ms)
            .push_bind(&forward.content);
    })
    .await
}

pub(super) async fn insert_files(
    conn: &mut SqliteConnection,
    channel: i64,
    messages: &[&PlacedMessage],
) -> anyhow::Result<()> {
    let rows: Vec<_> = messages
        .iter()
        .flat_map(|m| m.files.iter().enumerate().map(|(n, file)| (m.id, n, file)))
        .collect();
    let sql = (
        "INSERT INTO discord_import_files
             (message_id, channel, position, snowflake, address, filename, size, spoiler, duration_ms, waveform) ",
        " ON CONFLICT DO NOTHING",
    );
    insert(conn, sql, &rows, |row, (id, position, file)| {
        row.push_bind(*id)
            .push_bind(channel)
            .push_bind(*position as i64)
            .push_bind(to_column(file.snowflake))
            .push_bind(&file.address)
            .push_bind(&file.filename)
            .push_bind(file.size)
            .push_bind(file.spoiler)
            .push_bind(file.voice.as_ref().map(|v| v.0))
            .push_bind(file.voice.as_ref().map(|v| v.1.as_slice()));
    })
    .await
}
