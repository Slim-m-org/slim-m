// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One-time codes for a copied account, for somebody who cannot link their Discord account.
//! An administrator vouches for them instead.

use slimm_discord::ids::Snowflake;
use sqlx::SqliteConnection;

use super::blocks::blocked_among;
use super::claim_requests::end_requests;
use super::claims::{Claim, claim_person, given_role};
use super::{from_column, to_column};
use crate::auth::hash_secret;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::linked_accounts::{generate_handoff, normalize_handoff};
use crate::store::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use crate::store::{Store, Turn, now_ms};

/// Long enough for somebody who reads it days later and first has to sign up. A code has 125
/// random bits, so it is not guessed in that time either.
const LIFETIME_MS: i64 = 3 * 24 * 60 * 60 * 1000;

/// Why there is no code for an account.
#[derive(Debug)]
pub(crate) enum NoCode {
    Unknown,
    NotAPerson,
    Banned,
    Claimed,
    BeingRemoved,
    Internal(anyhow::Error),
}

/// Why a code gives nothing.
#[derive(Debug)]
pub(crate) enum NoClaim {
    /// Unknown, used or too old: one answer, so that nobody learns which.
    Unusable,
    NotAPerson,
    Trial,
    LinkedToAnother,
    SomebodyAlready,
    Internal(anyhow::Error),
}

/// Whom a code is for, as they are shown here.
#[derive(Debug, Clone, sqlx::FromRow)]
pub(crate) struct Claimable {
    pub user_id: UserId,
    pub display_name: String,
    pub avatar_updated_at: Option<i64>,
    pub messages: i64,
    pub(super) snowflake: i64,
    pub(super) origin: String,
    pub issued_by: UserId,
}

macro_rules! internal {
    ($($error:ident),*) => {$(
        impl From<sqlx::Error> for $error {
            fn from(err: sqlx::Error) -> Self {
                Self::Internal(err.into())
            }
        }
        impl From<anyhow::Error> for $error {
            fn from(err: anyhow::Error) -> Self {
                Self::Internal(err)
            }
        }
    )*};
}
internal!(NoCode, NoClaim);

impl Store {
    /// Makes the one code of a copied person. The one from before stops working.
    pub(crate) async fn issue_discord_claim_code(
        &self,
        Turn { mut tx, .. }: Turn,
        by: UserId,
        person: UserId,
    ) -> Result<(String, i64), NoCode> {
        let key = self.discord_key().await?;
        still_open(&mut tx, &key, person).await?;
        let now = now_ms();
        let (code, expires_at) = (generate_handoff(), now + LIFETIME_MS);
        sqlx::query("DELETE FROM discord_claim_codes WHERE imported_id = ? OR expires_at <= ?")
            .bind(person)
            .bind(now)
            .execute(&mut *tx)
            .await?;
        sqlx::query(
            "INSERT INTO discord_claim_codes (code_hash, imported_id, issued_by, expires_at) VALUES (?, ?, ?, ?)",
        )
        .bind(hash_secret(&code))
        .bind(person)
        .bind(by)
        .bind(expires_at)
        .execute(&mut *tx)
        .await?;
        audit(
            &mut tx,
            (by, person),
            ModerationAction::DiscordClaimCodeIssue,
        )
        .await?;
        tx.commit().await?;
        Ok((code, expires_at))
    }

    /// The position of the highest role that claiming `person` gives, if it gives any.
    pub(crate) async fn highest_role_of_claim(
        &self,
        person: UserId,
    ) -> anyhow::Result<Option<i64>> {
        let key = self.discord_key().await?;
        let mut conn = self.pool.acquire().await?;
        let roles: Option<String> =
            sqlx::query_scalar("SELECT roles FROM imported_people WHERE user_id = ?")
                .bind(person)
                .fetch_optional(&mut *conn)
                .await?;
        let mut highest = None;
        for role in serde_json::from_str::<Vec<u64>>(roles.as_deref().unwrap_or("[]"))? {
            if let Some(role) = given_role(&mut conn, &key, role).await?
                && !role.has_power
            {
                highest = highest.max(Some(role.position));
            }
        }
        Ok(highest)
    }

    /// Whom `member` would become with this code, which stays as it is.
    pub(crate) async fn look_up_discord_claim(
        &self,
        member: UserId,
        code: &str,
    ) -> Result<Claimable, NoClaim> {
        let mut conn = self.pool.acquire().await?;
        let person = holder(&mut conn, member, code).await?;
        drop(conn);
        // It is as good as whoever made it.
        let rights = self.base_permissions(person.issued_by).await?;
        if !rights.contains(Permissions::ADMINISTRATOR) {
            return Err(NoClaim::Unusable);
        }
        Ok(person)
    }

    /// Uses a code up: `member` is that person from now on, as after linking their account.
    /// Whether it still is as good as when it was made was judged in this turn.
    pub(crate) async fn claim_with_code(
        &self,
        Turn { mut tx, .. }: Turn,
        member: UserId,
        code: &str,
    ) -> Result<(Claimable, Claim), NoClaim> {
        let key = self.discord_key().await?;
        let person = holder(&mut tx, member, code).await?;
        let claim = vouch(&mut tx, &key, (member, &person)).await?;
        tx.commit().await?;
        Ok((person, claim))
    }
}

/// Makes `member` that person on an administrator's word.
pub(super) async fn vouch(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    (member, person): (UserId, &Claimable),
) -> Result<Claim, NoClaim> {
    sqlx::query(
        "INSERT INTO discord_vouched (snowflake, user_id, created_at, origin) VALUES (?, ?, ?, ?)
         ON CONFLICT (snowflake) DO UPDATE SET user_id = excluded.user_id, created_at = excluded.created_at",
    )
    .bind(person.snowflake)
    .bind(member)
    .bind(now_ms())
    .bind(&person.origin)
    .execute(&mut *conn)
    .await?;
    let id = from_column(person.snowflake);
    let claim = claim_person(conn, key, (member, id)).await?;
    let claim = claim.ok_or(NoClaim::Unusable)?;
    let who = (member, person.user_id);
    audit(conn, who, ModerationAction::DiscordClaim).await?;
    Ok(claim)
}

/// Whether nobody is `person` yet and somebody can be.
pub(super) async fn still_open(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    person: UserId,
) -> Result<(), NoCode> {
    let known: Option<(i64, bool, bool)> = sqlx::query_as(
        "SELECT p.snowflake, p.is_bot OR p.is_webhook,
                EXISTS (SELECT 1 FROM barred_people b WHERE b.snowflake = p.snowflake)
           FROM imported_people p JOIN users u ON u.id = p.user_id
          WHERE p.user_id = ? AND u.is_webhook = 1 AND u.deleted_at IS NULL",
    )
    .bind(person)
    .fetch_optional(&mut *conn)
    .await?;
    let id = match known {
        Some((_, true, _)) => return Err(NoCode::NotAPerson),
        Some((_, _, true)) => return Err(NoCode::Banned),
        Some((id, false, false)) => from_column(id),
        None if is_claimed(conn, person).await? => return Err(NoCode::Claimed),
        None => return Err(NoCode::Unknown),
    };
    // What they wrote is being deleted, because they asked for it.
    let erased = blocked_among(conn, key, [id].into_iter()).await?;
    if !erased.is_empty() {
        return Err(NoCode::Unknown);
    }
    let is_going: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM discord_removals WHERE finished_at IS NULL)",
    )
    .fetch_one(conn)
    .await?;
    if is_going {
        return Err(NoCode::BeingRemoved);
    }
    Ok(())
}

/// Whom a code that works now is for, if `member` may use one.
async fn holder(
    conn: &mut SqliteConnection,
    member: UserId,
    code: &str,
) -> Result<Claimable, NoClaim> {
    let person: Option<Claimable> = sqlx::query_as(
        "SELECT p.user_id, u.display_name, u.avatar_updated_at, p.snowflake, p.origin, c.issued_by,
                (SELECT COUNT(*) FROM messages m WHERE m.author_id = p.user_id AND m.deleted_at IS NULL) AS messages
           FROM discord_claim_codes c JOIN imported_people p ON p.user_id = c.imported_id
           JOIN users u ON u.id = p.user_id JOIN users i ON i.id = c.issued_by
          WHERE c.code_hash = ? AND c.expires_at > ? AND i.deleted_at IS NULL
            AND NOT EXISTS (SELECT 1 FROM barred_people b WHERE b.snowflake = p.snowflake)
            AND NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = c.issued_by)",
    )
    .bind(hash_secret(&normalize_handoff(code)))
    .bind(now_ms())
    .fetch_optional(&mut *conn)
    .await?;
    let person = person.ok_or(NoClaim::Unusable)?;
    may_be(conn, member, &person).await?;
    Ok(person)
}

/// Whether `member` is nobody else from there and somebody who can be a person at all.
pub(super) async fn may_be(
    conn: &mut SqliteConnection,
    member: UserId,
    person: &Claimable,
) -> Result<(), NoClaim> {
    let (is_program, is_trial, is_linked, is_somebody): (bool, bool, bool, bool) = sqlx::query_as(
        "SELECT u.is_bot OR u.is_webhook,
                EXISTS (SELECT 1 FROM trial_accounts t WHERE t.user_id = u.id),
                EXISTS (SELECT 1 FROM linked_accounts l WHERE l.user_id = u.id AND l.provider = ?3
                           AND substr(l.external_id, instr(l.external_id, ':') + 1) != CAST(?2 AS TEXT)),
                EXISTS (SELECT 1 FROM discord_vouched v WHERE v.user_id = u.id AND v.origin = ?3 AND v.snowflake != ?2)
           FROM users u WHERE u.id = ?1",
    )
    .bind(member)
    .bind(person.snowflake)
    .bind(&person.origin)
    .fetch_one(&mut *conn)
    .await?;
    match (is_program, is_trial, is_linked, is_somebody) {
        (true, ..) => Err(NoClaim::NotAPerson),
        (_, true, ..) => Err(NoClaim::Trial),
        (_, _, true, _) => Err(NoClaim::LinkedToAnother),
        (.., true) => Err(NoClaim::SomebodyAlready),
        _ => Ok(()),
    }
}

async fn is_claimed(conn: &mut SqliteConnection, person: UserId) -> sqlx::Result<bool> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM imported_people_claims WHERE imported_id = ?)")
        .bind(person)
        .fetch_one(conn)
        .await
}

pub(super) async fn audit(
    conn: &mut SqliteConnection,
    (actor_id, subject_id): (UserId, UserId),
    action: ModerationAction,
) -> sqlx::Result<()> {
    let entry = ModerationAudit {
        actor_id,
        subject_id,
        action,
        reason: None,
        until: None,
        created_at: now_ms(),
    };
    record_moderation_audit(conn, entry).await
}

/// Codes of a person stop working, or everybody's.
pub(super) async fn forget_codes(
    conn: &mut SqliteConnection,
    person: Option<Snowflake>,
) -> sqlx::Result<()> {
    sqlx::query(
        "DELETE FROM discord_claim_codes WHERE ?1 IS NULL
            OR imported_id IN (SELECT user_id FROM imported_people WHERE snowflake = ?1)",
    )
    .bind(person.map(to_column))
    .execute(&mut *conn)
    .await?;
    let gone: Vec<UserId> = sqlx::query_scalar(
        "SELECT user_id FROM imported_people WHERE ?1 IS NULL OR snowflake = ?1",
    )
    .bind(person.map(to_column))
    .fetch_all(&mut *conn)
    .await?;
    for person in gone {
        end_requests(conn, person, None).await?;
    }
    Ok(())
}
