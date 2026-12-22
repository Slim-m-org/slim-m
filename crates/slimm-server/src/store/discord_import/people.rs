// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who wrote on Discord: accounts that cannot sign in, until somebody claims one.

use std::collections::HashMap;

use hmac::{Hmac, Mac};
use sha2::Sha256;
use slimm_discord::ids::{Kind, Snowflake};
use sqlx::{Row, SqliteConnection};
use uuid::Uuid;

use super::{from_column, to_column};
use crate::ids::UserId;
use crate::limits::MAX_NAME_CHARS;
use crate::store::{Store, now_ms};

/// Shown for everybody while the Space hides the names of people who are not here.
pub(crate) const HIDDEN_NAME: &str = "Discord member";
const RULE: &str = "imported_people_shown";

#[derive(Debug, Clone, Default)]
pub(crate) struct PersonRow {
    pub snowflake: u64,
    pub username: String,
    pub display_name: String,
    pub nickname: Option<String>,
    pub is_bot: bool,
    pub is_webhook: bool,
    pub joined_at: Option<i64>,
    pub roles: Vec<u64>,
    pub banned: Option<String>,
    pub avatar: Option<String>,
    pub keep: Option<String>,
}

/// `@` can never be part of a name somebody signs up with, so this one is never taken away.
pub(crate) fn imported_name(username: &str, discriminator: Option<&str>) -> String {
    match discriminator {
        Some(number) => format!("{username}#{number}@discord"),
        None => format!("{username}@discord"),
    }
}

fn shown(name: &str) -> String {
    let name: String = name.trim().chars().take(MAX_NAME_CHARS).collect();
    if name.is_empty() || crate::hidden_chars::draws_nothing(&name) {
        return "Unnamed".to_owned();
    }
    name
}

/// Recognises an id again without keeping it.
fn tag(key: &[u8; 32], id: Snowflake) -> Vec<u8> {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(b"blocked-person");
    mac.update(&id.0.to_be_bytes());
    mac.finalize().into_bytes().to_vec()
}

/// Writes one person, or refreshes what is known about them, and returns their account.
pub(super) async fn save_person(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    person: &PersonRow,
    names_shown: bool,
) -> anyhow::Result<UserId> {
    let id = Snowflake(person.snowflake);
    // A linked account is that person, whether or not anything of theirs was copied before.
    let known: Option<UserId> = sqlx::query_scalar(
        "SELECT user_id FROM linked_accounts WHERE provider = 'discord' AND external_id = CAST(?1 AS TEXT)
         UNION ALL SELECT user_id FROM imported_people WHERE snowflake = ?1 LIMIT 1",
    )
    .bind(to_column(id))
    .fetch_optional(&mut *conn)
    .await?;
    let user = known.unwrap_or(UserId(id.imported_uuid(Kind::User, key)));
    let display = if names_shown || person.is_webhook || person.is_bot {
        shown(&person.display_name)
    } else {
        HIDDEN_NAME.to_owned()
    };
    if known.is_none() {
        insert_account(conn, user, person, &display).await?;
    } else {
        // A claimed account is its owner's; only the ones that stand for somebody follow Discord.
        sqlx::query(
            "UPDATE OR IGNORE users SET display_name = ?1, username = ?2 WHERE id = ?3 AND is_webhook = 1
                AND (display_name != ?1 OR username != ?2)",
        )
        .bind(&display)
        .bind(&person.username)
        .bind(user)
            .execute(&mut *conn)
            .await?;
    }
    sqlx::query(
        "INSERT INTO imported_people (user_id, snowflake, display_name, nickname, is_bot, is_webhook, joined_at,
                                      roles, banned_reason, is_banned, avatar, keep)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT (user_id) DO UPDATE SET
             display_name = excluded.display_name, nickname = COALESCE(excluded.nickname, nickname), joined_at = COALESCE(excluded.joined_at, joined_at),
             roles = CASE WHEN excluded.roles = '[]' THEN roles ELSE excluded.roles END,
             banned_reason = COALESCE(excluded.banned_reason, banned_reason),
             is_banned = MAX(excluded.is_banned, is_banned),
             avatar = COALESCE(excluded.avatar, avatar), keep = COALESCE(excluded.keep, keep)",
    )
    .bind(user)
    .bind(to_column(id))
    // The name it had, so hiding and showing again loses nothing.
    .bind(&person.display_name)
    .bind(&person.nickname)
    .bind(person.is_bot)
    .bind(person.is_webhook)
    .bind(person.joined_at)
    .bind(serde_json::to_string(&person.roles)?)
    .bind(person.banned.as_deref().filter(|reason| !reason.is_empty()))
    .bind(person.banned.is_some())
    .bind(&person.avatar)
    .bind(&person.keep)
    .execute(&mut *conn)
    .await?;
    Ok(user)
}

async fn insert_account(
    conn: &mut SqliteConnection,
    user: UserId,
    person: &PersonRow,
    display: &str,
) -> anyhow::Result<()> {
    let created = Snowflake(person.snowflake).unix_ms() as i64;
    // A name can be somebody else's by now: Discord gives names of deleted accounts away.
    let second = format!(
        "{}-{}@discord",
        person.username.trim_end_matches("@discord"),
        person.snowflake
    );
    for username in [&person.username, &second] {
        let made = sqlx::query(
            "INSERT INTO users (id, username, display_name, created_at, is_webhook) VALUES (?, ?, ?, ?, 1)
             ON CONFLICT DO NOTHING",
        )
        .bind(user)
        .bind(username)
        .bind(display)
        .bind(created)
        .execute(&mut *conn)
        .await?;
        if made.rows_affected() == 1 {
            break;
        }
    }
    Ok(())
}

impl Store {
    /// Everybody the importer knows: their account here, claimed or not.
    pub(crate) async fn imported_people_by_id(&self) -> anyhow::Result<HashMap<Snowflake, UserId>> {
        let mut people = HashMap::new();
        let rows = sqlx::query("SELECT snowflake, user_id FROM imported_people")
            .fetch_all(&self.pool)
            .await?;
        for row in rows {
            people.insert(
                from_column(row.try_get("snowflake")?),
                row.try_get("user_id")?,
            );
        }
        // A linked account is that person, whether or not anything of theirs was copied before.
        let linked: Vec<(String, UserId)> = sqlx::query_as(
            "SELECT external_id, user_id FROM linked_accounts WHERE provider = 'discord'",
        )
        .fetch_all(&self.pool)
        .await?;
        for (id, user) in linked {
            if let Some(id) = Snowflake::parse(&id) {
                people.insert(id, user);
            }
        }
        Ok(people)
    }

    /// Everybody's Discord name, and the username of those who have an account of their own here.
    pub(crate) async fn discord_people_names(
        &self,
    ) -> anyhow::Result<Vec<(Snowflake, String, Option<String>)>> {
        let rows: Vec<(i64, String, Option<String>)> = sqlx::query_as(
            "SELECT p.snowflake, p.display_name, CASE WHEN u.is_webhook = 0 THEN u.username END
               FROM imported_people p JOIN users u ON u.id = p.user_id
             UNION
             SELECT CAST(l.external_id AS INTEGER), l.username, u.username
               FROM linked_accounts l JOIN users u ON u.id = l.user_id WHERE l.provider = 'discord'",
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|(id, name, member)| (from_column(id), name, member))
            .collect())
    }

    /// Which of these people asked to be left out.
    pub(crate) async fn blocked_people(
        &self,
    ) -> anyhow::Result<std::collections::HashSet<Vec<u8>>> {
        let tags: Vec<Vec<u8>> = sqlx::query_scalar("SELECT tag FROM imported_people_blocked")
            .fetch_all(&self.pool)
            .await?;
        Ok(tags.into_iter().collect())
    }

    pub(crate) fn person_tag(key: &[u8; 32], id: Snowflake) -> Vec<u8> {
        tag(key, id)
    }

    pub(crate) async fn save_imported_people(
        &self,
        key: &[u8; 32],
        people: &[PersonRow],
    ) -> anyhow::Result<Vec<(Snowflake, UserId)>> {
        let shown = self.imported_names_shown().await?;
        let mut tx = self.begin_write().await?;
        let mut saved = Vec::with_capacity(people.len());
        for person in people {
            let user = save_person(&mut tx, key, person, shown).await?;
            saved.push((Snowflake(person.snowflake), user));
        }
        tx.commit().await?;
        Ok(saved)
    }

    /// Whether people who are not here appear with their Discord name and picture.
    pub(crate) async fn imported_names_shown(&self) -> anyhow::Result<bool> {
        let value: Option<String> =
            sqlx::query_scalar("SELECT value FROM server_meta WHERE key = ?")
                .bind(RULE)
                .fetch_optional(&self.pool)
                .await?;
        Ok(value.as_deref() != Some("0"))
    }

    /// Shows or hides every unclaimed person at once; nothing is copied again for it.
    pub(crate) async fn show_imported_names(&self, shown: bool) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query(
            "INSERT INTO server_meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        )
        .bind(RULE)
        .bind(if shown { "1" } else { "0" })
        .execute(&mut *tx)
        .await?;
        sqlx::query(
            "UPDATE users SET
                 display_name = CASE WHEN ?1 THEN COALESCE(NULLIF(substr(trim(p.display_name), 1, 64), ''), 'Unnamed') ELSE ?2 END,
                 avatar_updated_at = CASE WHEN ?1 AND p.avatar_stored IS NOT NULL THEN ?3 ELSE NULL END
               FROM imported_people p
              WHERE p.user_id = users.id AND users.is_webhook = 1 AND p.is_bot = 0 AND p.is_webhook = 0",
        )
        .bind(shown)
        .bind(HIDDEN_NAME)
        .bind(now_ms())
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// People whose picture is not stored yet, newest accounts last.
    pub(crate) async fn imported_people_without_picture(
        &self,
        after: Option<UserId>,
        limit: i64,
    ) -> anyhow::Result<Vec<(UserId, Snowflake, String)>> {
        let after = after.map_or(Uuid::nil(), |id| id.0);
        let rows: Vec<(UserId, i64, String)> = sqlx::query_as(
            "SELECT user_id, snowflake, avatar FROM imported_people
              WHERE avatar IS NOT NULL AND avatar IS NOT avatar_stored AND user_id > ? ORDER BY user_id LIMIT ?",
        )
        .bind(after)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|(user, id, avatar)| (user, from_column(id), avatar))
            .collect())
    }

    pub(crate) async fn imported_picture_stored(
        &self,
        user: UserId,
        avatar: &str,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query("UPDATE imported_people SET avatar_stored = ? WHERE user_id = ?")
            .bind(avatar)
            .bind(user)
            .execute(&mut *tx)
            .await?;
        sqlx::query(
            "UPDATE users SET avatar_updated_at = ? WHERE id = ?
                AND NOT EXISTS (SELECT 1 FROM server_meta WHERE key = ? AND value = '0')",
        )
        .bind(now_ms())
        .bind(user)
        .bind(RULE)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }
}
