// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "This was me": a member asks for a copied account, and any administrator says yes or no
//! (decision 0165). Yes is the same step as using a code, with the same checks.

use sqlx::SqliteConnection;
use uuid::Uuid;

use super::claim_codes::{Claimable, NoClaim, NoCode, audit, may_be, still_open, vouch};
use super::claims::Claim;
use super::people::shown;
use crate::ids::UserId;
use crate::store::moderation_audit::ModerationAction;
use crate::store::roles::administrator_count;
use crate::store::{Store, Turn, now_ms};

const DAY_MS: i64 = 24 * 60 * 60 * 1000;
/// Enough for a slip or two, too few to go through everybody.
const MOST_A_DAY: i64 = 3;
/// Copied people in one part of the administrators' list.
const PEOPLE_AT_ONCE: i64 = 20;
/// Members shown with a person at first, and in each part after that.
const FIRST_MEMBERS: i64 = 3;
const MORE_MEMBERS: i64 = 50;

/// Why somebody cannot ask.
#[derive(Debug)]
pub(crate) enum NoRequest {
    /// Unknown, claimed, banned or erased: one answer, so that nobody learns which.
    NotOpen,
    AskedAlready,
    TooOften,
    MayNot(NoClaim),
    Internal(anyhow::Error),
}

/// Why a request cannot be answered.
#[derive(Debug)]
pub(crate) enum NoAnswer {
    NotWaiting,
    MemberLeft,
    NotOpen(NoCode),
    MayNot(NoClaim),
    Internal(anyhow::Error),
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
internal!(NoRequest, NoAnswer);

/// What a member asked for, as they are shown that person.
#[derive(Debug, sqlx::FromRow)]
pub(crate) struct OwnRequest {
    pub person_id: UserId,
    pub display_name: String,
    pub state: String,
    pub created_at: i64,
}

/// Somebody copied whom members ask for, by the name they had there also where names are hidden.
#[derive(Debug, sqlx::FromRow)]
pub(crate) struct AskedFor {
    pub person_id: UserId,
    pub display_name: String,
    /// Ends in `@discord` or `@slack`.
    pub username: String,
    pub messages: i64,
    pub waiting: i64,
    /// The oldest request, which the list goes by.
    pub oldest: Uuid,
}

/// A member who asks.
#[derive(Debug, sqlx::FromRow)]
pub(crate) struct WaitingRequest {
    pub id: Uuid,
    pub member_id: UserId,
    pub member_name: String,
    pub member_username: String,
    pub member_since: i64,
    pub member_avatar_updated_at: Option<i64>,
    pub created_at: i64,
}

/// A part of a longer list, and what to ask for the next one with.
#[derive(Debug)]
pub(crate) struct Part<T> {
    pub items: Vec<T>,
    pub next: Option<Uuid>,
}

impl<T> Part<T> {
    /// `items` was read with one more than `most`, which tells whether there is a next part.
    fn of(mut items: Vec<T>, most: i64, place: impl Fn(&T) -> Uuid) -> Self {
        let is_more = items.len() as i64 > most;
        items.truncate(most as usize);
        let next = items.last().filter(|_| is_more).map(place);
        Self { items, next }
    }
}

impl Store {
    /// The services, `discord` or `slack`, from which somebody copied can still be claimed.
    pub(crate) async fn claimable_origins(&self) -> anyhow::Result<Vec<&'static str>> {
        let mut origins = Vec::new();
        for origin in ["discord", "slack"] {
            let is_open: bool = sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM imported_people p JOIN users u ON u.id = p.user_id
                  WHERE p.origin = ? AND p.is_bot = 0 AND p.is_webhook = 0 AND p.is_banned = 0
                    AND u.is_webhook = 1 AND u.deleted_at IS NULL
                    AND NOT EXISTS (SELECT 1 FROM barred_people b WHERE b.snowflake = p.snowflake))
                 AND NOT EXISTS (SELECT 1 FROM discord_removals WHERE finished_at IS NULL)",
            )
            .bind(origin)
            .fetch_one(&self.pool)
            .await?;
            if is_open {
                origins.push(origin);
            }
        }
        Ok(origins)
    }

    /// Asks for `person`. Asking for the same person again changes nothing.
    pub(crate) async fn ask_to_be(&self, member: UserId, person: UserId) -> Result<(), NoRequest> {
        let key = self.discord_key().await?;
        let mut tx = self.begin_write().await?;
        still_open(&mut tx, &key, person)
            .await
            .map_err(|why| match why {
                NoCode::Internal(err) => NoRequest::Internal(err),
                _ => NoRequest::NotOpen,
            })?;
        let wanted = claimable(&mut tx, person, member).await?;
        may_be(&mut tx, member, &wanted)
            .await
            .map_err(|why| match why {
                NoClaim::Internal(err) => NoRequest::Internal(err),
                why => NoRequest::MayNot(why),
            })?;
        let waiting: Option<UserId> = sqlx::query_scalar(
            "SELECT imported_id FROM imported_claim_requests WHERE member_id = ? AND state = 'waiting'",
        )
        .bind(member)
        .fetch_optional(&mut *tx)
        .await?;
        match waiting {
            Some(asked) if asked == person => return Ok(()),
            Some(_) => return Err(NoRequest::AskedAlready),
            None => {}
        }
        let now = now_ms();
        close(&mut tx, member).await?;
        sqlx::query(
            "DELETE FROM imported_claim_requests WHERE state = 'closed' AND created_at <= ?",
        )
        .bind(now - DAY_MS)
        .execute(&mut *tx)
        .await?;
        let asked: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM imported_claim_requests WHERE member_id = ? AND created_at > ?",
        )
        .bind(member)
        .bind(now - DAY_MS)
        .fetch_one(&mut *tx)
        .await?;
        if asked >= MOST_A_DAY {
            return Err(NoRequest::TooOften);
        }
        sqlx::query(
            "INSERT INTO imported_claim_requests (id, member_id, imported_id, created_at) VALUES (?, ?, ?, ?)",
        )
        .bind(Uuid::now_v7())
        .bind(member)
        .bind(person)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Takes a waiting request back, or puts an answered one away.
    pub(crate) async fn close_claim_request(&self, member: UserId) -> anyhow::Result<()> {
        close(&mut *self.writer.acquire().await?, member).await?;
        Ok(())
    }

    pub(crate) async fn own_claim_request(
        &self,
        member: UserId,
    ) -> anyhow::Result<Option<OwnRequest>> {
        Ok(sqlx::query_as(
            "SELECT r.imported_id AS person_id, u.display_name, r.state, r.created_at
               FROM imported_claim_requests r JOIN users u ON u.id = r.imported_id
              WHERE r.member_id = ? AND r.state != 'closed'",
        )
        .bind(member)
        .fetch_optional(&self.pool)
        .await?)
    }

    /// How many people are administrators here, neither bots nor webhooks among them.
    pub(crate) async fn count_administrators(&self) -> anyhow::Result<i64> {
        Ok(administrator_count(&mut *self.pool.acquire().await?).await?)
    }

    /// Whom members ask for, those who wait longest first.
    pub(crate) async fn people_asked_for(
        &self,
        after: Option<Uuid>,
    ) -> anyhow::Result<Part<AskedFor>> {
        let mut people: Vec<AskedFor> = sqlx::query_as(
            "SELECT p.user_id AS person_id, p.display_name, COALESCE(NULLIF(p.username, ''), u.username) AS username,
                    (SELECT COUNT(*) FROM messages g WHERE g.author_id = p.user_id AND g.deleted_at IS NULL) AS messages,
                    COUNT(*) AS waiting, MIN(r.id) AS oldest
               FROM imported_claim_requests r JOIN users m ON m.id = r.member_id
               JOIN imported_people p ON p.user_id = r.imported_id JOIN users u ON u.id = p.user_id
              WHERE r.state = 'waiting' AND m.deleted_at IS NULL
                AND NOT EXISTS (SELECT 1 FROM space_removals s WHERE s.user_id = m.id)
              GROUP BY p.user_id HAVING MIN(r.id) > ? ORDER BY oldest LIMIT ?",
        )
        .bind(after.unwrap_or_default())
        .bind(PEOPLE_AT_ONCE + 1)
        .fetch_all(&self.pool)
        .await?;
        for person in &mut people {
            person.display_name = shown(&person.display_name);
        }
        Ok(Part::of(people, PEOPLE_AT_ONCE, |person| person.oldest))
    }

    /// Who asks for `person`, the oldest first; the first look is short.
    pub(crate) async fn who_asks_for(
        &self,
        person: UserId,
        after: Option<Uuid>,
    ) -> anyhow::Result<Part<WaitingRequest>> {
        let most = after.map_or(FIRST_MEMBERS, |_| MORE_MEMBERS);
        let requests = sqlx::query_as(
            "SELECT r.id, r.created_at, m.id AS member_id, m.display_name AS member_name,
                    m.username AS member_username, m.created_at AS member_since,
                    m.avatar_updated_at AS member_avatar_updated_at
               FROM imported_claim_requests r JOIN users m ON m.id = r.member_id
              WHERE r.imported_id = ? AND r.state = 'waiting' AND r.id > ? AND m.deleted_at IS NULL
                AND NOT EXISTS (SELECT 1 FROM space_removals s WHERE s.user_id = m.id)
              ORDER BY r.id LIMIT ?",
        )
        .bind(person)
        .bind(after.unwrap_or_default())
        .bind(most + 1)
        .fetch_all(&self.pool)
        .await?;
        Ok(Part::of(requests, most, |request: &WaitingRequest| {
            request.id
        }))
    }

    pub(crate) async fn count_waiting_claim_requests(&self) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar(
            "SELECT COUNT(*) FROM imported_claim_requests r JOIN users m ON m.id = r.member_id
              WHERE r.state = 'waiting' AND m.deleted_at IS NULL
                AND NOT EXISTS (SELECT 1 FROM space_removals s WHERE s.user_id = m.id)",
        )
        .fetch_one(&self.pool)
        .await?)
    }

    /// Who asks to be whom in a request that waits.
    pub(crate) async fn claim_request_parties(
        &self,
        request: Uuid,
    ) -> anyhow::Result<Option<(UserId, UserId)>> {
        Ok(parties(&mut *self.pool.acquire().await?, request).await?)
    }

    pub(crate) async fn decline_claim_request(
        &self,
        Turn { mut tx, .. }: Turn,
        by: UserId,
        request: Uuid,
    ) -> Result<UserId, NoAnswer> {
        let (member, _) = parties(&mut tx, request)
            .await?
            .ok_or(NoAnswer::NotWaiting)?;
        sqlx::query("UPDATE imported_claim_requests SET state = 'declined' WHERE id = ?")
            .bind(request)
            .execute(&mut *tx)
            .await?;
        let action = ModerationAction::ClaimRequestDecline;
        audit(&mut tx, (by, member), action).await?;
        tx.commit().await?;
        Ok(member)
    }

    /// Whether `by` may give that account away was judged in this turn.
    pub(crate) async fn accept_claim_request(
        &self,
        Turn { mut tx, .. }: Turn,
        by: UserId,
        request: Uuid,
    ) -> Result<(UserId, Claim), NoAnswer> {
        let key = self.discord_key().await?;
        let (member, person) = parties(&mut tx, request)
            .await?
            .ok_or(NoAnswer::NotWaiting)?;
        let is_here: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM users u WHERE u.id = ? AND u.deleted_at IS NULL
                AND NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = u.id))",
        )
        .bind(member)
        .fetch_one(&mut *tx)
        .await?;
        if !is_here {
            return Err(NoAnswer::MemberLeft);
        }
        still_open(&mut tx, &key, person)
            .await
            .map_err(|why| match why {
                NoCode::Internal(err) => NoAnswer::Internal(err),
                why => NoAnswer::NotOpen(why),
            })?;
        let refused = |why| match why {
            NoClaim::Internal(err) => NoAnswer::Internal(err),
            why => NoAnswer::MayNot(why),
        };
        let wanted = claimable(&mut tx, person, by).await?;
        may_be(&mut tx, member, &wanted).await.map_err(refused)?;
        let action = ModerationAction::ClaimRequestAccept;
        audit(&mut tx, (by, person), action).await?;
        let claim = vouch(&mut tx, &key, (member, &wanted)).await;
        let claim = claim.map_err(refused)?;
        tx.commit().await?;
        Ok((member, claim))
    }
}

async fn claimable(
    conn: &mut SqliteConnection,
    person: UserId,
    by: UserId,
) -> sqlx::Result<Claimable> {
    sqlx::query_as(
        "SELECT p.user_id, u.display_name, u.avatar_updated_at, p.snowflake, p.origin, ? AS issued_by,
                0 AS messages
           FROM imported_people p JOIN users u ON u.id = p.user_id WHERE p.user_id = ?",
    )
    .bind(by)
    .bind(person)
    .fetch_one(conn)
    .await
}

async fn parties(
    conn: &mut SqliteConnection,
    request: Uuid,
) -> sqlx::Result<Option<(UserId, UserId)>> {
    sqlx::query_as(
        "SELECT member_id, imported_id FROM imported_claim_requests WHERE id = ? AND state = 'waiting'",
    )
    .bind(request)
    .fetch_optional(conn)
    .await
}

async fn close(conn: &mut SqliteConnection, member: UserId) -> sqlx::Result<()> {
    sqlx::query("UPDATE imported_claim_requests SET state = 'closed' WHERE member_id = ? AND state != 'closed'")
        .bind(member)
        .execute(conn)
        .await?;
    Ok(())
}

/// Nobody can become `person` any more: `member` did, or they are gone.
pub(super) async fn end_requests(
    conn: &mut SqliteConnection,
    person: UserId,
    member: Option<UserId>,
) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE imported_claim_requests SET state = CASE WHEN member_id = ?2 THEN 'accepted' ELSE 'gone' END
          WHERE imported_id = ?1 AND state = 'waiting'",
    )
    .bind(person)
    .bind(member)
    .execute(conn)
    .await?;
    Ok(())
}
