// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may do what in a copied channel or category, and that nobody gets a power by it.

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound_space::Rule;
use slimm_discord::permissions::to_slim;
use sqlx::{AssertSqlSafe, SqliteConnection};
use uuid::Uuid;

use super::claims::{POWERS, account_of};
use super::structure::Laying;
use crate::ids::{ChannelId, RoleId, UserId};
use crate::permissions::Permissions;

/// A table of rules, and its column for what they are about.
pub(super) type Table = (&'static str, &'static str);
pub(super) const OF_CHANNELS: Table = ("channel_overwrites", "channel_id");
pub(super) const OF_CATEGORIES: Table = ("category_overwrites", "category_id");

/// Powers a rule gives on Discord to a role that members here have already.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct LeftOut {
    pub place: String,
    pub role: String,
    pub powers: Permissions,
}

/// Where a rule's target lives here: a role, or the account of a person.
pub(super) async fn target(
    conn: &mut SqliteConnection,
    (is_role, id): (bool, Snowflake),
    everyone: (Snowflake, RoleId),
    key: &[u8; 32],
) -> anyhow::Result<(&'static str, Uuid)> {
    Ok(if !is_role {
        ("member", account_of(conn, key, id).await?)
    } else if id == everyone.0 {
        ("role", everyone.1.0)
    } else {
        ("role", id.imported_uuid(Kind::Role, key))
    })
}

/// Writes the rules of a new place, called `name`, and returns what was left out of them.
pub(super) async fn write_rules(
    conn: &mut SqliteConnection,
    (table, column): Table,
    (place, name): (Uuid, &str),
    rules: &[Rule],
    laying: &Laying<'_>,
) -> anyhow::Result<Vec<LeftOut>> {
    let sql = format!(
        "INSERT INTO {table} ({column}, target_type, target_id, allow, deny) VALUES (?, ?, ?, ?, ?)
         ON CONFLICT DO NOTHING"
    );
    let mut left_out = Vec::new();
    for rule in rules {
        let about = (rule.is_role, rule.target);
        let (kind, target) = target(conn, about, laying.everyone, laying.key).await?;
        let wanted = Permissions::from_bits(to_slim(rule.allow, 0));
        let powers = wanted.intersect(POWERS);
        let mut allow = wanted;
        // A role is given by hand when it has a power anywhere; these two would just have it.
        if !rule.is_role || rule.target == laying.everyone.0 {
            allow = wanted.remove(POWERS);
        } else if powers != Permissions::NONE
            && let Some(role) = held_role(conn, target).await?
        {
            allow = wanted.remove(POWERS);
            left_out.push(LeftOut {
                place: name.to_owned(),
                role,
                powers,
            });
        }
        let deny = to_slim(rule.deny, 0);
        if allow.bits() | deny == 0 {
            continue;
        }
        sqlx::query(AssertSqlSafe(sql.as_str()))
            .bind(place)
            .bind(kind)
            .bind(target)
            .bind(allow.bits())
            .bind(deny)
            .execute(&mut *conn)
            .await?;
    }
    keep_out_by_waiting_roles(conn, None, Some(place)).await?;
    Ok(left_out)
}

/// The name of a role that some member has, who would get whatever it is given now.
async fn held_role(conn: &mut SqliteConnection, role: Uuid) -> anyhow::Result<Option<String>> {
    Ok(sqlx::query_scalar(
        "SELECT name FROM roles r WHERE id = ? AND EXISTS
            (SELECT 1 FROM member_roles m JOIN users u ON u.id = m.user_id
              WHERE m.role_id = r.id AND u.is_webhook = 0 AND u.deleted_at IS NULL)",
    )
    .bind(role)
    .fetch_optional(conn)
    .await?)
}

/// A role that a member had on Discord and an administrator has not given yet still keeps
/// them out of where it did there. For one member or all, in one place or all.
pub(super) async fn keep_out_by_waiting_roles(
    conn: &mut SqliteConnection,
    member: Option<UserId>,
    place: Option<Uuid>,
) -> anyhow::Result<()> {
    let waiting: Vec<(UserId, String)> = sqlx::query_as(
        "SELECT user_id, held_back FROM discord_members
          WHERE held_back != '[]' AND (?1 IS NULL OR user_id = ?1)",
    )
    .bind(member)
    .fetch_all(&mut *conn)
    .await?;
    for (member, roles) in waiting {
        for role in serde_json::from_str::<Vec<Uuid>>(&roles)? {
            for (table, column) in [OF_CHANNELS, OF_CATEGORIES] {
                let sql = format!(
                    "INSERT INTO {table} ({column}, target_type, target_id, allow, deny)
                     SELECT {column}, 'member', ?1, 0, ?3 FROM {table}
                      WHERE target_type = 'role' AND target_id = ?2 AND deny & ?3 != 0
                        AND (?4 IS NULL OR {column} = ?4)
                        AND NOT EXISTS (SELECT 1 FROM member_roles WHERE user_id = ?1 AND role_id = ?2)
                     ON CONFLICT DO UPDATE SET deny = deny | excluded.deny WHERE allow & ?3 = 0"
                );
                sqlx::query(AssertSqlSafe(sql))
                    .bind(member)
                    .bind(role)
                    .bind(Permissions::VIEW_CHANNEL.bits())
                    .bind(place)
                    .execute(&mut *conn)
                    .await?;
            }
        }
    }
    Ok(())
}

/// Whether a channel's rules are those of its category here, which may be from an earlier
/// copy or changed since. Otherwise the next change of the category would bring its own.
pub(super) async fn has_rules_of_its_category(
    conn: &mut SqliteConnection,
    channel: ChannelId,
) -> anyhow::Result<bool> {
    let columns = "target_type, target_id, allow, deny";
    let own = format!("SELECT {columns} FROM channel_overwrites WHERE channel_id = ?1");
    let shared = format!(
        "SELECT {columns} FROM category_overwrites
          WHERE category_id = (SELECT category_id FROM channels WHERE id = ?1)"
    );
    let sql = format!(
        "SELECT NOT EXISTS (SELECT * FROM ({own}) EXCEPT SELECT * FROM ({shared}))
            AND NOT EXISTS (SELECT * FROM ({shared}) EXCEPT SELECT * FROM ({own}))"
    );
    Ok(sqlx::query_scalar(AssertSqlSafe(sql))
        .bind(channel)
        .fetch_one(conn)
        .await?)
}
