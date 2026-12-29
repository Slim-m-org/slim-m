// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The welcome post is the one message the server writes with a member's name in it.

use sqlx::{Sqlite, Transaction};

use super::DELETED_PERSON;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::DetachedForward;
use crate::store::messages::message_ops::insert_message_op;
use crate::store::{SpaceWelcome, now_ms, render_welcome, welcome_message_id};

/// Rewrites the joiner's name in their own welcome post and the server's copies of it,
/// while the username is still on the account. Returns the messages to announce as edited,
/// the post last. After an error `tx` must be dropped: SQLite may already have ended it.
pub(super) async fn rewrite_welcome(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: UserId,
) -> Result<Vec<DetachedForward>, sqlx::Error> {
    let id = welcome_message_id(user_id);
    // Both marks must hold: the id derived from the joiner, and the author only the server posts as.
    let post = sqlx::query!(
        r#"SELECT m.content AS "content!: String", m.channel_id AS "channel_id!: ChannelId",
                  u.username AS "username!: String",
                  (SELECT welcome_message FROM space_settings WHERE id = 1) AS "template!: String",
                  (SELECT value FROM server_meta WHERE key = 'deployment_name') AS "space?: String"
           FROM messages m
           JOIN users u ON u.id = ?2
           WHERE m.id = ?1
             AND m.author_id = (SELECT welcome_author_id FROM space_settings WHERE id = 1)"#,
        id,
        user_id
    )
    .fetch_optional(&mut **tx)
    .await?;
    let Some(post) = post else {
        return Ok(Vec::new());
    };
    let template = SpaceWelcome {
        message: post.template,
        ..SpaceWelcome::default()
    };
    let space = post.space.unwrap_or_else(|| "slim-m".to_owned());
    let rename = Rename::new(post.username, template.template(), &space);
    let now = now_ms();
    let mut rewritten = Vec::new();

    let versions = sqlx::query!(
        r#"SELECT id AS "id!: i64", content AS "content!: String"
           FROM message_edits WHERE message_id = ?"#,
        id
    )
    .fetch_all(&mut **tx)
    .await?;
    for version in versions {
        if let Some(content) = rename.apply(&version.content) {
            sqlx::query!(
                "UPDATE message_edits SET content = ? WHERE id = ?",
                content,
                version.id
            )
            .execute(&mut **tx)
            .await?;
        }
    }

    let copies = sqlx::query!(
        r#"SELECT f.message_id AS "message_id!: MessageId", f.origin_content AS "content!: String",
                  m.channel_id AS "channel_id!: ChannelId"
           FROM message_forwards f JOIN messages m ON m.id = f.message_id
           WHERE f.origin_message_id = ? AND f.origin_removed_at IS NULL
           ORDER BY f.message_id"#,
        id
    )
    .fetch_all(&mut **tx)
    .await?;
    for copy in copies {
        if let Some(content) = rename.apply(&copy.content) {
            rewritten
                .push(rewrite_copy(tx, copy.channel_id, copy.message_id, &content, now).await?);
        }
    }

    let reports = sqlx::query!(
        r#"SELECT id AS "id!: uuid::Uuid", snapshot AS "snapshot!: String"
           FROM reports
           WHERE subject_kind = 'message' AND snapshot IS NOT NULL
             AND (subject_id = ?1 OR subject_id IN
                   (SELECT message_id FROM message_forwards WHERE origin_message_id = ?1))"#,
        id
    )
    .fetch_all(&mut **tx)
    .await?;
    for report in reports {
        if let Some(snapshot) = rename.apply(&report.snapshot) {
            sqlx::query!(
                "UPDATE reports SET snapshot = ? WHERE id = ?",
                snapshot,
                report.id
            )
            .execute(&mut **tx)
            .await?;
        }
    }
    if let Some(content) = rename.apply(&post.content) {
        rewritten.push(rewrite_post(tx, post.channel_id, id, &content, now).await?);
    }
    Ok(rewritten)
}

// Each write files its own edit op, which tests/it_infra/message_writes_file_an_op.rs checks per function.
async fn rewrite_post(
    tx: &mut Transaction<'_, Sqlite>,
    channel_id: ChannelId,
    message_id: MessageId,
    content: &str,
    now: i64,
) -> Result<DetachedForward, sqlx::Error> {
    sqlx::query!(
        "UPDATE messages SET content = ? WHERE id = ?",
        content,
        message_id
    )
    .execute(&mut **tx)
    .await?;
    let op_seq = insert_message_op(tx, channel_id, message_id, "edit", None, now).await?;
    Ok(DetachedForward {
        channel_id,
        message_id,
        op_seq,
    })
}

async fn rewrite_copy(
    tx: &mut Transaction<'_, Sqlite>,
    channel_id: ChannelId,
    message_id: MessageId,
    snapshot: &str,
    now: i64,
) -> Result<DetachedForward, sqlx::Error> {
    sqlx::query!(
        "UPDATE message_forwards SET origin_content = ? WHERE message_id = ?",
        snapshot,
        message_id
    )
    .execute(&mut **tx)
    .await?;
    let op_seq = insert_message_op(tx, channel_id, message_id, "edit", None, now).await?;
    Ok(DetachedForward {
        channel_id,
        message_id,
        op_seq,
    })
}

/// What a joiner's name is replaced by, in the post and every copy of it.
struct Rename {
    name: String,
    /// The post as today's template writes it, and as it writes it for a deleted person.
    exact: [(String, String); 2],
}

impl Rename {
    fn new(name: String, template: &str, space: &str) -> Self {
        let deleted = render_welcome(template, DELETED_PERSON, space);
        // The second sign is what a username ending in "." or "-" is written with.
        let exact = ['@', '\u{FF20}'].map(|sign| {
            let written = render_welcome(template, &format!("{sign}{name}"), space);
            (written, deleted.clone())
        });
        Self { name, exact }
    }

    /// `text` without the name, or `None` when it holds none.
    fn apply(&self, text: &str) -> Option<String> {
        // Only the exact post says where the name ends when the template joins words to it.
        match self.exact.iter().find(|(written, _)| written == text) {
            Some((_, renamed)) => (renamed != text).then(|| renamed.clone()),
            None => without_name(text, &self.name),
        }
    }
}

/// `text` with every mention of exactly `name` replaced, or `None` when it holds none.
fn without_name(text: &str, name: &str) -> Option<String> {
    let mut out = text.to_owned();
    for sign in ['@', '\u{FF20}'] {
        out = replace_whole(&out, &format!("{sign}{name}"));
    }
    (out != text).then_some(out)
}

/// Replaces `mention` where the name ends there; a sentence's "." or "-" may follow it.
fn replace_whole(text: &str, mention: &str) -> String {
    let mut pieces = text.split(mention);
    let mut out = pieces.next().unwrap_or_default().to_owned();
    for piece in pieces {
        let longer = piece
            .split(|c: char| !(c.is_ascii_alphanumeric() || "_.-".contains(c)))
            .next()
            .is_some_and(|rest| !rest.trim_matches(['.', '-']).is_empty());
        out.push_str(if longer { mention } else { DELETED_PERSON });
        out.push_str(piece);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::without_name;

    #[test]
    fn replaces_only_the_whole_name() {
        assert_eq!(
            without_name("@sam, hi @sam. Not @samwise or @sam.lee", "sam").as_deref(),
            Some("Deleted user, hi Deleted user. Not @samwise or @sam.lee")
        );
        assert_eq!(
            without_name("\u{FF20}sam. joined", "sam.").as_deref(),
            Some("Deleted user joined")
        );
        assert_eq!(without_name("@samwise", "sam"), None);
    }
}
