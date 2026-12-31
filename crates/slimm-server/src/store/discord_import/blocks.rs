// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! People who do not want to be here: a mark that recognises them without naming them.

use std::borrow::Cow;
use std::collections::{HashMap, HashSet};

use hmac::{Hmac, Mac};
use sha2::Sha256;
use slimm_discord::ids::Snowflake;
use sqlx::{QueryBuilder, SqliteConnection};

use super::claim_codes::forget_codes;
use super::from_column;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::slack_link::SlackIdentity;
use crate::store::{Store, Turn, now_ms};

/// Numbers of people are as long as this at least: Discord began in 2015.
const SHORTEST_ID: usize = 15;

/// Recognises an id again without keeping it.
pub(crate) fn person_tag(key: &[u8; 32], id: Snowflake) -> Vec<u8> {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(b"blocked-person");
    mac.update(&id.0.to_be_bytes());
    mac.finalize().into_bytes().to_vec()
}

/// Recognises somebody of Slack who left before a copy had them. Their id alone could be somebody
/// else's of another workspace; `None` stands for an export that does not say which it is.
fn slack_tag(key: &[u8; 32], workspace: Option<u64>, id: u64) -> Vec<u8> {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(b"blocked-at-slack");
    mac.update(&workspace.unwrap_or(0).to_be_bytes());
    mac.update(&id.to_be_bytes());
    mac.finalize().into_bytes().to_vec()
}

/// Leaves out whoever of these people left with a Slack account linked, now that an export says
/// or does not say which workspace they are of.
pub(super) async fn recognise_slack_people(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    people: impl Iterator<Item = (Option<u64>, u64)>,
) -> anyhow::Result<()> {
    for (workspace, id) in people {
        let is_theirs: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_people_blocked WHERE tag = ?)",
        )
        .bind(slack_tag(key, workspace, id))
        .fetch_one(&mut *conn)
        .await?;
        if is_theirs {
            block(conn, person_tag(key, Snowflake(id))).await?;
        }
    }
    Ok(())
}

/// Which of these people asked to be left out.
pub(in crate::store) async fn blocked_among(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    ids: impl Iterator<Item = Snowflake>,
) -> anyhow::Result<HashSet<Snowflake>> {
    let mut by_tag: HashMap<Vec<u8>, Snowflake> = ids.map(|id| (person_tag(key, id), id)).collect();
    if by_tag.is_empty() {
        return Ok(HashSet::new());
    }
    let mut query = QueryBuilder::new("SELECT tag FROM imported_people_blocked WHERE tag IN (");
    let mut list = query.separated(", ");
    for tag in by_tag.keys() {
        list.push_bind(tag.clone());
    }
    query.push(")");
    let found: Vec<Vec<u8>> = query.build_query_scalar().fetch_all(&mut *conn).await?;
    Ok(found.iter().filter_map(|tag| by_tag.remove(tag)).collect())
}

/// `text` with the numbers of these people made zero wherever they stand.
pub(super) fn numbers_out(text: &str, is_them: impl Fn(Snowflake) -> bool) -> Cow<'_, str> {
    let mut out = String::new();
    let (mut copied, mut at) = (0, 0);
    for run in text.split(|c: char| !c.is_ascii_digit()) {
        // What begins with a zero is no number of a person but, say, part of an escaped character.
        let id = Some(run).filter(|run| run.len() >= SHORTEST_ID && !run.starts_with('0'));
        if id.and_then(Snowflake::parse).is_some_and(&is_them) {
            out.push_str(&text[copied..at]);
            out.push('0');
            copied = at + run.len();
        }
        at += run.len();
        at += text[at..].chars().next().map_or(0, char::len_utf8);
    }
    match copied {
        0 => Cow::Borrowed(text),
        _ => Cow::Owned(out + &text[copied..]),
    }
}

/// Everybody who asked to be left out, known by a keyed hash alone.
pub(super) struct LeftOut<'a> {
    pub(super) key: &'a [u8; 32],
    pub(super) tags: HashSet<Vec<u8>>,
}

impl<'a> LeftOut<'a> {
    pub async fn read(conn: &mut SqliteConnection, key: &'a [u8; 32]) -> anyhow::Result<Self> {
        let tags: Vec<Vec<u8>> = sqlx::query_scalar("SELECT tag FROM imported_people_blocked")
            .fetch_all(conn)
            .await?;
        let tags = tags.into_iter().collect();
        Ok(Self { key, tags })
    }

    pub fn has(&self, id: Snowflake) -> bool {
        self.tags.contains(&person_tag(self.key, id))
    }

    /// Something Discord sent, without their numbers.
    pub fn out_of<'t>(&self, text: &'t str) -> Cow<'t, str> {
        match self.tags.is_empty() {
            true => Cow::Borrowed(text),
            false => numbers_out(text, |id| self.has(id)),
        }
    }
}

/// Everybody copied an account stands for: who it was made for, or who linked theirs. A Slack
/// account counts once a copy confirmed its workspace; [`block_slack_link`] sees to the others.
/// Unless it asks itself (`own_request`), a trial or removed account that never became that person
/// does not speak for them, or removing it would erase their history.
pub(crate) async fn discord_ids_of(
    conn: &mut SqliteConnection,
    user: UserId,
    own_request: bool,
) -> anyhow::Result<Vec<Snowflake>> {
    let ids: Vec<i64> = sqlx::query_scalar(
        "SELECT snowflake FROM imported_people WHERE user_id = ?1
         UNION SELECT CAST(external_id AS INTEGER) FROM linked_accounts WHERE user_id = ?1 AND provider = 'discord'
                  AND (?2 OR user_id NOT IN (SELECT user_id FROM barred_members))
         UNION SELECT CAST(person AS INTEGER) FROM linked_accounts WHERE user_id = ?1 AND person IS NOT NULL
                  AND (?2 OR user_id NOT IN (SELECT user_id FROM barred_members))
         UNION SELECT CAST(external_id AS INTEGER) FROM counted_links WHERE user_id = ?1
         UNION SELECT snowflake FROM discord_vouched WHERE user_id = ?1
         UNION SELECT snowflake FROM discord_id_overrides WHERE kind = 4 AND id = ?1",
    )
    .bind(user)
    .bind(own_request)
    .fetch_all(&mut *conn)
    .await?;
    Ok(ids.into_iter().map(from_column).collect())
}

/// Keeps a later copy from bringing somebody back.
pub(crate) async fn block_people(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    ids: &[Snowflake],
) -> anyhow::Result<()> {
    for id in ids {
        block(conn, person_tag(key, *id)).await?;
    }
    Ok(())
}

async fn block(conn: &mut SqliteConnection, tag: Vec<u8>) -> sqlx::Result<()> {
    sqlx::query("INSERT INTO imported_people_blocked (tag, created_at) VALUES (?, ?) ON CONFLICT DO NOTHING")
        .bind(tag)
        .bind(now_ms())
        .execute(conn)
        .await?;
    Ok(())
}

/// Keeps a later copy from bringing back who linked their Slack account here. Somebody copied
/// already with the same id stays, unless nothing says that they are of another workspace.
pub(crate) async fn block_slack_link(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    user: UserId,
    own_request: bool,
) -> anyhow::Result<()> {
    let linked: Option<String> = sqlx::query_scalar(
        "SELECT external_id FROM linked_accounts WHERE user_id = ?1 AND provider = 'slack'
            AND (?2 OR user_id NOT IN (SELECT user_id FROM barred_members))",
    )
    .bind(user)
    .bind(own_request)
    .fetch_optional(&mut *conn)
    .await?;
    let Some(linked) = linked else {
        return Ok(());
    };
    let SlackIdentity { workspace, person } = linked.parse()?;
    for workspace in [Some(workspace), None] {
        block(conn, slack_tag(key, workspace, person)).await?;
    }
    let may_be_them: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM imported_people
                         WHERE snowflake = ?1 AND origin = 'slack'
                           AND (workspace IN (0, ?2)
                                OR workspace IS NULL AND EXISTS (SELECT 1 FROM json_each(guilds) WHERE value = ?2)))",
    )
    .bind(person as i64)
    .bind(workspace as i64)
    .fetch_one(&mut *conn)
    .await?;
    if may_be_them {
        block(conn, person_tag(key, Snowflake(person))).await?;
    }
    Ok(())
}

impl Store {
    pub(crate) async fn blocked_people(&self) -> anyhow::Result<HashSet<Vec<u8>>> {
        let tags: Vec<Vec<u8>> = sqlx::query_scalar("SELECT tag FROM imported_people_blocked")
            .fetch_all(&self.pool)
            .await?;
        Ok(tags.into_iter().collect())
    }

    /// Marks an imported person for removal. False when the account is not one.
    pub(crate) async fn block_imported_person(
        &self,
        Turn { mut tx, .. }: Turn,
        user: UserId,
    ) -> anyhow::Result<bool> {
        let key = self.discord_key().await?;
        let is_imported: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_people p JOIN users u ON u.id = p.user_id
                             WHERE p.user_id = ? AND u.is_webhook = 1 AND u.deleted_at IS NULL)",
        )
        .bind(user)
        .fetch_one(&mut *tx)
        .await?;
        if !is_imported {
            // Asked again after it was done, the answer is the same.
            let is_gone: Option<i64> = sqlx::query_scalar(
                "SELECT 1 FROM users WHERE id = ? AND is_webhook = 1 AND deleted_at IS NOT NULL",
            )
            .bind(user)
            .fetch_optional(&mut *tx)
            .await?;
            return Ok(is_gone.is_some());
        }
        let ids = discord_ids_of(&mut tx, user, false).await?;
        block_people(&mut tx, &key, &ids).await?;
        for id in ids {
            forget_codes(&mut tx, Some(id)).await?;
        }
        tx.commit().await?;
        Ok(true)
    }

    /// Accounts that stand for somebody who asked to be removed.
    pub(crate) async fn blocked_imported_accounts(&self) -> anyhow::Result<Vec<UserId>> {
        let blocked = self.blocked_people().await?;
        if blocked.is_empty() {
            return Ok(Vec::new());
        }
        let key = self.discord_key().await?;
        let people: Vec<(i64, UserId)> = sqlx::query_as(
            "SELECT p.snowflake, p.user_id FROM imported_people p JOIN users u ON u.id = p.user_id
              WHERE u.is_webhook = 1 AND u.deleted_at IS NULL",
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(people
            .into_iter()
            .filter(|(id, _)| blocked.contains(&person_tag(&key, from_column(*id))))
            .map(|(_, user)| user)
            .collect())
    }

    /// A copy that is over needs to know no more who allowed it, when they asked to be left out.
    pub(crate) async fn forget_blocked_owners(&self) -> anyhow::Result<()> {
        let blocked = self.blocked_people().await?;
        if blocked.is_empty() {
            return Ok(());
        }
        let key = self.discord_key().await?;
        let owners: Vec<i64> = sqlx::query_scalar(
            "SELECT DISTINCT owner_id FROM discord_imports WHERE owner_id IS NOT NULL",
        )
        .fetch_all(&self.pool)
        .await?;
        for owner in owners {
            if blocked.contains(&person_tag(&key, from_column(owner))) {
                sqlx::query(
                    "UPDATE discord_imports SET owner_id = NULL
                      WHERE owner_id = ? AND state IN ('done', 'failed', 'cancelled')",
                )
                .bind(owner)
                .execute(&self.writer)
                .await?;
            }
        }
        Ok(())
    }

    pub(crate) async fn some_messages_of(
        &self,
        user: UserId,
    ) -> anyhow::Result<Vec<(ChannelId, MessageId)>> {
        Ok(sqlx::query_as(
            "SELECT channel_id, id FROM messages WHERE author_id = ? AND deleted_at IS NULL LIMIT 200",
        )
        .bind(user)
        .fetch_all(&self.pool)
        .await?)
    }

    /// Whatever a message deleted before still says.
    pub(crate) async fn empty_deleted_messages_of(&self, user: UserId) -> anyhow::Result<()> {
        loop {
            let mut tx = self.begin_write().await?;
            let emptied = sqlx::query(
                "UPDATE messages SET content = '' WHERE id IN
                   (SELECT id FROM messages WHERE author_id = ? AND deleted_at IS NOT NULL AND content != '' LIMIT 500)",
            )
            .bind(user)
            .execute(&mut *tx)
            .await?
            .rows_affected();
            tx.commit().await?;
            if emptied == 0 {
                return Ok(());
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_whole_numbers_go_and_json_stays_json() {
        let out = |text: &str| {
            let is_them = |id: Snowflake| id.0 == 123_456_789_012_345_678;
            numbers_out(text, is_them).into_owned()
        };
        assert_eq!(
            out("a <@123456789012345678>, 123456789012345678"),
            "a <@0>, 0"
        );
        assert_eq!(out("1234567890123456789"), "1234567890123456789");
        let escaped = r#""\u0000123456789012345678""#;
        assert_eq!(out(escaped), escaped);
        serde_json::from_str::<String>(&out(escaped)).unwrap();
    }
}
