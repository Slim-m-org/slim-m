// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who wrote on Discord: accounts that cannot sign in, until somebody claims one.

use std::collections::HashMap;

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::{Row, SqliteConnection};
use uuid::Uuid;

use super::blocks::{blocked_among, recognise_slack_people};
use super::claims::{claim_person, welcome};
use super::rules::keep_out_by_waiting_roles;
use super::{Origin, from_column, to_column};
use crate::ids::UserId;
use crate::limits::MAX_NAME_CHARS;
use crate::store::slack_link::settle_workspace;
use crate::store::{Store, Turn, now_ms};

const RULE: &str = "imported_people_shown";

/// Where somebody's usual picture is at Discord.
const USUAL: &str = "'avatars/' || p.snowflake || '/' || p.avatar || '.png?size=512'";

/// The picture somebody chose for the one server that was copied goes before their usual one.
const OF_THE_SERVER: &str = "CASE WHEN json_array_length(p.guilds) = 1
    THEN 'guilds/' || json_extract(p.guilds, '$[0]') || '/users/' || p.snowflake || '/avatars/'
         || json_extract(p.keep, '$.avatar') || '.png?size=512' END";

#[derive(Debug, Clone, Default)]
pub(crate) struct PersonRow {
    pub origin: Origin,
    pub snowflake: u64,
    pub username: String,
    pub display_name: String,
    pub nickname: Option<String>,
    pub is_bot: bool,
    pub is_webhook: bool,
    pub joined_at: Option<i64>,
    /// None where Discord did not say, which is not the same as none at all.
    pub roles: Option<Vec<u64>>,
    pub banned: Option<String>,
    pub avatar: Option<String>,
    pub keep: Option<String>,
    /// Whose they are at Slack, as the export says: a number, 0 when its list does not say, and
    /// `None` for somebody who is in no list.
    pub workspace: Option<u64>,
}

/// `@` can never be part of a name somebody signs up with, so this one is never taken away.
pub(crate) fn imported_name(origin: Origin, username: &str, discriminator: Option<&str>) -> String {
    let origin = origin.as_str();
    match discriminator {
        Some(number) => format!("{username}#{number}@{origin}"),
        None => format!("{username}@{origin}"),
    }
}

/// Shown for everybody while the Space hides the names of people who are not here.
fn hidden_name(origin: Origin) -> String {
    format!("{} member", origin.name())
}

pub(super) fn shown(name: &str) -> String {
    let name: String = name.trim().chars().take(MAX_NAME_CHARS).collect();
    if name.is_empty() || crate::hidden_chars::draws_nothing(&name) {
        return "Unnamed".to_owned();
    }
    name
}

/// The name of an account that must not say who it stands for.
fn hidden_username(origin: Origin, user: UserId) -> String {
    format!("{}@{}", user.0.simple(), origin.as_str())
}

/// Writes one person, or refreshes what is known about them, and returns their account.
pub(in crate::store) async fn save_person(
    conn: &mut SqliteConnection,
    (guild, key): (Snowflake, &[u8; 32]),
    person: &PersonRow,
    names_shown: bool,
) -> anyhow::Result<UserId> {
    let id = Snowflake(person.snowflake);
    let workspace = settle_workspace(conn, id, person.workspace).await?;
    // A linked account is that person, whether or not anything of theirs was copied before.
    let linked: Option<UserId> = sqlx::query_scalar(
        "SELECT user_id FROM discord_people d WHERE external_id = CAST(?1 AS TEXT)
            AND (NOT ?2 OR EXISTS (SELECT 1 FROM discord_members m
                                    WHERE m.snowflake = ?1 AND m.user_id = d.user_id))",
    )
    .bind(to_column(id))
    .bind(person.banned.is_some())
    .fetch_optional(&mut *conn)
    .await?;
    if let Some(member) = linked {
        // Their link came first and counts only now that this export says whose they are.
        if person.origin == Origin::Slack {
            claim_person(conn, key, (member, id)).await?;
        }
        // Their account is their own: nothing in it follows Discord.
        if let Some(roles) = &person.roles {
            let names = (roles.as_slice(), person.nickname.as_deref());
            let claim = welcome(conn, key, (member, id), names).await?;
            if !claim.held_back.is_empty() {
                keep_out_by_waiting_roles(conn, Some(member), None).await?;
            }
        }
        return Ok(member);
    }
    let known: Option<UserId> =
        sqlx::query_scalar("SELECT user_id FROM imported_people WHERE snowflake = ?")
            .bind(to_column(id))
            .fetch_optional(&mut *conn)
            .await?;
    let user = known.unwrap_or(UserId(id.imported_uuid(Kind::User, key)));
    let is_shown = names_shown || person.is_webhook || person.is_bot;
    let (username, display) = match is_shown {
        true => (person.username.clone(), shown(&person.display_name)),
        false => (
            hidden_username(person.origin, user),
            hidden_name(person.origin),
        ),
    };
    if known.is_none() {
        insert_account(conn, user, person, (&username, &display)).await?;
    } else {
        // A claimed account is its owner's; only the ones that stand for somebody follow Discord.
        sqlx::query(
            "UPDATE OR IGNORE users SET display_name = ?1, username = ?2 WHERE id = ?3 AND is_webhook = 1
                AND (display_name != ?1 OR username != ?2)",
        )
        .bind(&display)
        .bind(&username)
        .bind(user)
        .execute(&mut *conn)
        .await?;
    }
    sqlx::query(
        "INSERT INTO imported_people (user_id, snowflake, display_name, nickname, is_bot, is_webhook, joined_at,
                                      roles, banned_reason, is_banned, avatar, keep, username, guilds, origin, workspace)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, json_array(?15), ?16, ?17)
         ON CONFLICT (user_id) DO UPDATE SET
             display_name = excluded.display_name, username = excluded.username, nickname = COALESCE(excluded.nickname, nickname), joined_at = COALESCE(excluded.joined_at, joined_at),
             roles = CASE WHEN ?14 THEN excluded.roles ELSE roles END,
             banned_reason = COALESCE(excluded.banned_reason, banned_reason),
             is_banned = MAX(excluded.is_banned, is_banned),
             guilds = CASE WHEN EXISTS (SELECT 1 FROM json_each(imported_people.guilds) WHERE value = ?15)
                           THEN guilds ELSE json_insert(guilds, '$[#]', ?15) END,
             workspace = COALESCE(excluded.workspace, workspace),
             avatar = COALESCE(excluded.avatar, avatar),
             keep = CASE WHEN ?14 THEN excluded.keep ELSE COALESCE(excluded.keep, keep) END",
    )
    .bind(user)
    .bind(to_column(id))
    // The name it had, so hiding and showing again loses nothing.
    .bind(&person.display_name)
    .bind(&person.nickname)
    .bind(person.is_bot)
    .bind(person.is_webhook)
    .bind(person.joined_at)
    .bind(serde_json::to_string(person.roles.as_deref().unwrap_or_default())?)
    .bind(person.banned.as_deref().filter(|reason| !reason.is_empty()))
    .bind(person.banned.is_some())
    .bind(&person.avatar)
    .bind(&person.keep)
    .bind(&person.username)
    .bind(person.roles.is_some())
    .bind(to_column(guild))
    .bind(person.origin.as_str())
    .bind(workspace)
    .execute(&mut *conn)
    .await?;
    Ok(user)
}

async fn insert_account(
    conn: &mut SqliteConnection,
    user: UserId,
    &PersonRow {
        snowflake, origin, ..
    }: &PersonRow,
    (username, display): (&str, &str),
) -> anyhow::Result<()> {
    let created = Snowflake(snowflake).unix_ms() as i64;
    // A name can be somebody else's by now: Discord gives names of deleted accounts away.
    let end = format!("@{}", origin.as_str());
    let second = format!("{}-{snowflake}{end}", username.trim_end_matches(&end));
    // A webhook may be called anything, even that; nobody can guess the last one.
    for username in [username, &second, &hidden_username(origin, user)] {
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
        let linked: Vec<(String, UserId)> =
            sqlx::query_as("SELECT external_id, user_id FROM discord_people")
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
             SELECT CAST(d.external_id AS INTEGER), COALESCE(l.username, u.display_name), u.username
               FROM discord_people d JOIN users u ON u.id = d.user_id
               LEFT JOIN linked_accounts l ON l.user_id = d.user_id AND l.provider = 'discord'",
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|(id, name, member)| (from_column(id), name, member))
            .collect())
    }

    /// Everybody but those who asked to be left out, so the answer can be shorter than `people`.
    pub(crate) async fn save_imported_people(
        &self,
        (guild, key): (Snowflake, &[u8; 32]),
        people: &[PersonRow],
    ) -> anyhow::Result<Vec<(Snowflake, UserId)>> {
        let shown = self.imported_names_shown().await?;
        let mut tx = self.begin_write().await?;
        let of_slack = people
            .iter()
            .filter(|person| person.origin == Origin::Slack);
        let of_slack = of_slack.map(|person| (person.workspace, person.snowflake));
        recognise_slack_people(&mut tx, key, of_slack).await?;
        let ids = people.iter().map(|person| Snowflake(person.snowflake));
        let blocked = blocked_among(&mut tx, key, ids).await?;
        let mut saved = Vec::with_capacity(people.len());
        for person in people {
            if blocked.contains(&Snowflake(person.snowflake)) {
                continue;
            }
            let user = save_person(&mut tx, (guild, key), person, shown).await?;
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
    pub(crate) async fn show_imported_names(
        &self,
        Turn { mut tx, .. }: Turn,
        shown: bool,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO server_meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        )
        .bind(RULE)
        .bind(if shown { "1" } else { "0" })
        .execute(&mut *tx)
        .await?;
        sqlx::query(
            "UPDATE users SET
                 display_name = CASE WHEN ?1 THEN COALESCE(NULLIF(substr(trim(p.display_name), 1, 64), ''), 'Unnamed')
                                ELSE CASE p.origin WHEN 'slack' THEN 'Slack' ELSE 'Discord' END || ' member' END,
                 avatar_updated_at = CASE WHEN ?1 AND p.avatar_stored IS NOT NULL THEN ?2 ELSE NULL END
               FROM imported_people p
              WHERE p.user_id = users.id AND users.is_webhook = 1 AND p.is_bot = 0 AND p.is_webhook = 0",
        )
        .bind(shown)
        .bind(now_ms())
        .execute(&mut *tx)
        .await?;
        // On its own: a name that is taken by now must not keep the rest from changing.
        sqlx::query(
            "UPDATE OR IGNORE users SET username = CASE WHEN ?1 THEN p.username ELSE lower(hex(p.user_id)) || '@' || p.origin END
               FROM imported_people p
              WHERE p.user_id = users.id AND users.is_webhook = 1 AND p.is_bot = 0 AND p.is_webhook = 0 AND p.username != ''",
        )
        .bind(shown)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// People whose picture is not stored yet or was another one, newest accounts last. The text
    /// says which it is: a path at Discord, else what the source calls it. That of a webhook is
    /// never shown, and only kept once in case it turns out to be a bot.
    pub(crate) async fn imported_people_without_picture(
        &self,
        after: Option<UserId>,
        limit: i64,
    ) -> anyhow::Result<Vec<(UserId, Snowflake, String)>> {
        let after = after.map_or(Uuid::nil(), |id| id.0);
        let sql = format!(
            "SELECT p.user_id, p.snowflake,
                    CASE p.origin WHEN 'discord' THEN COALESCE({OF_THE_SERVER}, {USUAL}) ELSE p.avatar END AS wanted
               FROM imported_people p JOIN users u ON u.id = p.user_id
              WHERE wanted IS NOT NULL AND wanted IS NOT p.avatar_stored AND u.is_webhook = 1 AND p.user_id > ?
                AND (p.is_webhook = 0 OR p.avatar_stored IS NULL)
              ORDER BY p.user_id LIMIT ?"
        );
        let rows: Vec<(UserId, i64, String)> = sqlx::query_as(sqlx::AssertSqlSafe(sql))
            .bind(after)
            .bind(limit)
            .fetch_all(&self.pool)
            .await?;
        Ok(rows
            .into_iter()
            .map(|(user, id, avatar)| (user, from_column(id), avatar))
            .collect())
    }

    /// Where the usual picture of somebody is whose `wanted` one was only for the server. That one
    /// can be gone by the time it is fetched, long after the members were read. What is stored then
    /// still counts as `wanted`, or every look would fetch it again.
    pub(crate) async fn usual_picture_instead(
        &self,
        user: UserId,
        wanted: &str,
    ) -> anyhow::Result<Option<String>> {
        if !wanted.starts_with("guilds/") {
            return Ok(None);
        }
        let sql = format!("SELECT {USUAL} FROM imported_people p WHERE p.user_id = ?");
        let usual: Option<Option<String>> = sqlx::query_scalar(sqlx::AssertSqlSafe(sql))
            .bind(user)
            .fetch_optional(&self.pool)
            .await?;
        Ok(usual.flatten())
    }

    /// Whether a picture is only hidden: showing names again shows it again.
    pub(crate) async fn is_hidden_imported_picture(&self, user: UserId) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_people WHERE user_id = ? AND avatar_stored IS NOT NULL)",
        )
        .bind(user)
        .fetch_one(&self.pool)
        .await?)
    }

    /// False when nobody is copied under this account any more.
    pub(crate) async fn imported_picture_stored(
        &self,
        user: UserId,
        avatar: &str,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let stored = sqlx::query("UPDATE imported_people SET avatar_stored = ? WHERE user_id = ?")
            .bind(avatar)
            .bind(user)
            .execute(&mut *tx)
            .await?;
        sqlx::query(
            "UPDATE users SET avatar_updated_at = ? WHERE id = ? AND is_webhook = 1
                AND NOT EXISTS (SELECT 1 FROM server_meta WHERE key = ? AND value = '0')",
        )
        .bind(now_ms())
        .bind(user)
        .bind(RULE)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(stored.rows_affected() == 1)
    }
}
