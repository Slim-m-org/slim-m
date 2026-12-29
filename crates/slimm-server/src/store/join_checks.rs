// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a new account does before it is in: the settings, and the steps still open for somebody.
//! docs/join-checks.md has the rules, decision 0172 the reasons.

mod dropped_links;
mod email;
mod mail_address;
mod marks;
mod marks_key;
mod notice;
mod requests;
mod settling;

use anyhow::Context;
use hmac::{Hmac, Mac};
use sha2::Sha256;
use sqlx::SqliteConnection;

use super::member_gate::JoinGate;
use super::{JoinPolicy, Store, now_ms};
use crate::ids::UserId;

pub use email::{Asked, Confirmed, JoinCode, RESEND_AFTER_MS};
pub use mail_address::MailAddress;
pub use marks::Arrival;
pub(super) use marks::{ban_marks, unban_marks};
pub(super) use marks_key::reseal_marks_key;
pub use notice::NOTICE_EVERY_MS;
pub use requests::{Declined, JoinReason, JoinRequest, PowerRole};
pub use settling::{LetIn, OwnStanding};
pub(super) use settling::{drop_links_of_waiting, end_for_everybody, end_steps};

/// Who waits longer than this for more than the rules is deleted, and every mark is after as long.
pub const WAIT_AT_MOST_MS: i64 = 30 * 24 * 60 * 60 * 1000;

/// When the time of `pending_members p` began to run: at their registration, but not before
/// somebody saved the settings with an app that shows who waits. Null until then.
const CLOCK_FROM: &str =
    "MAX(p.since, (SELECT s.join_checks_since FROM space_settings s WHERE s.id = 1))";

/// Whether somebody who may be coming back after a ban waits for approval.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Returning {
    /// While anybody may join without an invite.
    Auto,
    On,
    #[default]
    Off,
}

impl Returning {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::On => "on",
            Self::Off => "off",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw {
            "auto" => Some(Self::Auto),
            "on" => Some(Self::On),
            "off" => Some(Self::Off),
            _ => None,
        }
    }
}

/// The settings of the steps other than the rules.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct JoinChecks {
    pub approval: bool,
    /// Whether people invited by somebody who may let people in skip the approval.
    pub invite_counts: bool,
    pub returning: Returning,
    pub known_account: bool,
    pub email: bool,
}

impl JoinChecks {
    pub fn returning_active(&self, policy: JoinPolicy) -> bool {
        match self.returning {
            Returning::Auto => policy == JoinPolicy::Open,
            Returning::On => true,
            Returning::Off => false,
        }
    }
}

/// The open steps of one account.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Steps {
    pub rules: bool,
    pub approval: bool,
    /// The approval as well, because somebody who was banned may be behind the account.
    pub returning: bool,
    pub link: bool,
    pub email: bool,
}

impl Steps {
    /// Whether more than the rules is open, which keeps the account out altogether.
    pub fn held(self) -> bool {
        self.approval || self.returning || self.link || self.email
    }

    pub fn any(self) -> bool {
        self.rules || self.held()
    }
}

pub(super) async fn read_checks(conn: &mut SqliteConnection) -> anyhow::Result<JoinChecks> {
    let (approval, invite_counts, returning, known_account, email): (
        bool,
        bool,
        String,
        bool,
        bool,
    ) = sqlx::query_as(
        "SELECT join_approval, join_invite_counts, join_returning, join_known_account, join_email
           FROM space_settings WHERE id = 1",
    )
    .fetch_one(conn)
    .await
    .context("read join checks")?;
    Ok(JoinChecks {
        approval,
        invite_counts,
        returning: Returning::parse(&returning).unwrap_or_default(),
        known_account,
        email,
    })
}

/// One new account, as its registration knows it.
pub(super) struct NewArrival<'a> {
    pub user: UserId,
    pub invite: Option<&'a str>,
    pub policy: JoinPolicy,
    pub arrival: &'a Arrival,
    pub now: i64,
}

/// Opens the steps the Space asks of a new account, inside its registration. Answers whether
/// the account waits for more than the rules.
pub(super) async fn begin(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    gate: &JoinGate,
    new: NewArrival<'_>,
) -> anyhow::Result<bool> {
    let checks = read_checks(conn).await?;
    let is_let_in = match new.invite {
        Some(code) if checks.approval && checks.invite_counts => {
            super::invites::maker_lets_people_in(conn, code, new.now).await?
        }
        _ => false,
    };
    let mut steps = Steps {
        rules: gate.enabled,
        approval: checks.approval && !is_let_in,
        returning: false,
        link: checks.known_account,
        email: checks.email,
    };
    if checks.returning_active(new.policy) {
        let tags = new.arrival.tags(key);
        steps.returning = marks::is_recognised(conn, &tags, new.now).await?;
        marks::store(conn, new.user, &tags, new.now).await?;
    }
    if steps.any() {
        sqlx::query(
            "INSERT INTO pending_members
                 (user_id, since, rules_due, approval_due, returning_due, link_due, email_due)
             VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING",
        )
        .bind(new.user)
        .bind(new.now)
        .bind(steps.rules)
        .bind(steps.approval)
        .bind(steps.returning)
        .bind(steps.link)
        .bind(steps.email)
        .execute(conn)
        .await
        .context("open the steps of a new account")?;
    }
    Ok(steps.held())
}

/// A keyed hash for `kind`, so that two kinds of value never answer for one another.
fn tag(key: &[u8; 32], kind: &str, value: &str) -> [u8; 32] {
    let mut mac = <Hmac<Sha256>>::new_from_slice(key).expect("hmac takes any key length");
    mac.update(kind.as_bytes());
    mac.update(&[0]);
    mac.update(value.as_bytes());
    mac.finalize().into_bytes().into()
}

impl Store {
    pub async fn join_checks(&self) -> anyhow::Result<JoinChecks> {
        let mut conn = self.pool.acquire().await?;
        read_checks(&mut conn).await
    }

    /// Whether marks are kept and compared right now.
    pub async fn returning_check_active(&self) -> anyhow::Result<bool> {
        let policy = self.join_policy().await?;
        Ok(self.join_checks().await?.returning_active(policy))
    }

    /// Saves the settings. A step that ends lets in whoever waited for nothing else; nobody who
    /// is in already is ever asked for one.
    pub async fn set_join_checks(&self, checks: &JoinChecks) -> anyhow::Result<LetIn> {
        let now = now_ms();
        let mut tx = self.begin_write().await?;
        sqlx::query(
            "UPDATE space_settings SET join_approval = ?, join_invite_counts = ?,
                    join_returning = ?, join_known_account = ?, join_email = ?, updated_at = ?,
                    join_checks_since = COALESCE(join_checks_since, ?)
              WHERE id = 1",
        )
        .bind(checks.approval)
        .bind(checks.invite_counts)
        .bind(checks.returning.as_str())
        .bind(checks.known_account)
        .bind(checks.email)
        .bind(now)
        .bind(now)
        .execute(&mut *tx)
        .await
        .context("set join checks")?;
        let policy = super::space::read_join_policy(&mut *tx).await?;
        let ended = Steps {
            rules: false,
            approval: !checks.approval,
            returning: checks.returning == Returning::Off,
            link: !checks.known_account,
            email: !checks.email,
        };
        let let_in = settling::end_for_everybody(&mut tx, ended).await?;
        if !checks.returning_active(policy) {
            marks::forget_all(&mut tx).await?;
        }
        if !checks.email {
            email::forget_all(&mut tx).await?;
        }
        tx.commit().await?;
        Ok(let_in)
    }

    /// Whether a copied place exists, which `known_account` asks for.
    pub async fn has_copied_people(&self) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_people WHERE is_bot = 0 AND is_webhook = 0)",
        )
        .fetch_one(&self.pool)
        .await?)
    }

    /// Deletes marks, codes, counts, dropped links and the addresses of deleted accounts that are
    /// past their time, and the marks of a check that is off. Answers how many went.
    pub async fn sweep_join_marks(&self, now: i64) -> anyhow::Result<u64> {
        let is_active = self.returning_check_active().await?;
        let mut tx = self.begin_write().await?;
        let mut gone = match is_active {
            true => marks::forget_old(&mut tx, now).await?,
            false => marks::forget_all(&mut tx).await?,
        };
        gone += email::forget_old(&mut tx, now).await?;
        gone += dropped_links::forget_old(&mut tx, now).await?;
        tx.commit().await?;
        Ok(gone)
    }
}
