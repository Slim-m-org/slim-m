// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Codes by mail. The address is hashed here and goes no further into the store.

use rand_core::{OsRng, RngCore};
use sqlx::SqliteConnection;

use super::settling::{end_steps, open_steps};
use super::{MailAddress, Steps, WAIT_AT_MOST_MS, tag};
use crate::ids::UserId;
use crate::store::{Store, now_ms};

const CODE_LASTS_MS: i64 = 15 * 60 * 1000;
const TRIES: i64 = 5;
const MINUTE_MS: i64 = 60 * 1000;
const HOUR_MS: i64 = 60 * MINUTE_MS;
const DAY_MS: i64 = 24 * HOUR_MS;
/// How long one account waits between two codes.
pub const RESEND_AFTER_MS: i64 = MINUTE_MS;
const PER_ACCOUNT: [(i64, i64); 3] = [(1, RESEND_AFTER_MS), (3, HOUR_MS), (6, DAY_MS)];
/// From one network, whatever the accounts: enough for a class, and far from the server's hour.
const PER_NETWORK: [(i64, i64); 2] = [(20, HOUR_MS), (60, DAY_MS)];
/// One network cannot use up the mails of an address that is not its own.
const PER_ADDRESS_AND_NETWORK_A_DAY: i64 = 3;
const PER_ADDRESS_A_DAY: i64 = 6;
const PER_SERVER_AN_HOUR: i64 = 100;

/// A code on its way to one person. Printing one shows nothing of it.
pub struct JoinCode(String);

impl JoinCode {
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl std::fmt::Debug for JoinCode {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("JoinCode(..)")
    }
}

/// What asking for a code comes to. The person is told the same for `Send`, `Taken` and `Quiet`.
#[derive(Debug)]
pub enum Asked {
    Send {
        code: JoinCode,
        expires_at: i64,
    },
    /// The address belongs to an account already: its owner is told so, by mail.
    Taken {
        expires_at: i64,
    },
    /// The address had its mails for today.
    Quiet {
        expires_at: i64,
    },
    NotOpen,
    TooSoon {
        retry_after_ms: i64,
    },
}

#[derive(Debug, PartialEq, Eq)]
pub enum Confirmed {
    /// Proven, now or before, or nothing is left to prove. Says whether this let them in.
    Done {
        let_in: bool,
    },
    Wrong,
    /// Another account proved the address first.
    Taken,
}

/// Six digits, each as likely as the next.
fn generate_code() -> JoinCode {
    let ceiling = u32::MAX - u32::MAX % 1_000_000;
    loop {
        let n = OsRng.next_u32();
        if n < ceiling {
            return JoinCode(format!("{:06}", n % 1_000_000));
        }
    }
}

/// Bound to the account, so that a code is worth nothing anywhere else.
fn code_tag(key: &[u8; 32], user: UserId, code: &str) -> [u8; 32] {
    tag(key, "code", &format!("{user}:{code}"))
}

/// Whose requests a limit counts. The server's counts mails alone, or asking for nothing would
/// use up its hour.
#[derive(Clone, Copy)]
enum Whose {
    Account(UserId),
    Network([u8; 32]),
    Everybody,
}

/// How long until fewer than `most` of what `whose` counts are left within `window`.
async fn wait_for(
    conn: &mut SqliteConnection,
    whose: Whose,
    (most, window): (i64, i64),
    now: i64,
) -> sqlx::Result<Option<i64>> {
    let (user, network) = match whose {
        Whose::Account(user) => (Some(user), None),
        Whose::Network(tag) => (None, Some(tag.to_vec())),
        Whose::Everybody => (None, None),
    };
    let oldest: Option<i64> = sqlx::query_scalar(
        "SELECT sent_at FROM join_mails
          WHERE sent_at > ?1 AND (user_id = ?2 OR network = ?3 OR ?4 AND is_sent = 1)
          ORDER BY sent_at DESC LIMIT 1 OFFSET ?5",
    )
    .bind(now - window)
    .bind(user)
    .bind(network)
    .bind(matches!(whose, Whose::Everybody))
    .bind(most - 1)
    .fetch_optional(conn)
    .await?;
    Ok(oldest.map(|at| at + window - now))
}

impl Store {
    /// Makes a code for `address`, within the limits, and ends the one before. `network` is where
    /// it is asked from, when that says something about a person.
    pub async fn ask_join_code(
        &self,
        user: UserId,
        address: &MailAddress,
        network: Option<&str>,
    ) -> anyhow::Result<Asked> {
        let now = now_ms();
        let key = self.join_marks_key().await?;
        let mailbox = tag(&key, "mail", address.mailbox());
        let network = network.map(|network| tag(&key, "network", network));
        let mut tx = self.begin_write().await?;
        let is_open = open_steps(&mut tx, user).await?.is_some_and(|s| s.email);
        if !is_open {
            return Ok(Asked::NotOpen);
        }
        let own = PER_ACCOUNT.map(|limit| (Whose::Account(user), limit));
        let near = network
            .into_iter()
            .flat_map(|network| PER_NETWORK.map(|limit| (Whose::Network(network), limit)));
        let everybody = (Whose::Everybody, (PER_SERVER_AN_HOUR, HOUR_MS));
        for (whose, limit) in own.into_iter().chain(near).chain([everybody]) {
            if let Some(retry_after_ms) = wait_for(&mut tx, whose, limit, now).await? {
                return Ok(Asked::TooSoon { retry_after_ms });
            }
        }
        let (had, had_from_here, is_taken): (i64, i64, bool) = sqlx::query_as(
            "SELECT COUNT(*), COALESCE(SUM(network IS ?3), 0),
                    EXISTS (SELECT 1 FROM join_addresses WHERE tag = ?1)
               FROM join_mails WHERE tag = ?1 AND sent_at > ?2 AND is_sent = 1",
        )
        .bind(mailbox.as_slice())
        .bind(now - DAY_MS)
        .bind(network.as_ref().map(<[u8; 32]>::as_slice))
        .fetch_one(&mut *tx)
        .await?;
        let code = generate_code();
        let expires_at = now + CODE_LASTS_MS;
        let had_enough = had >= PER_ADDRESS_A_DAY || had_from_here >= PER_ADDRESS_AND_NETWORK_A_DAY;
        let asked = match (had_enough, is_taken) {
            (true, _) => Asked::Quiet { expires_at },
            (false, true) => Asked::Taken { expires_at },
            (false, false) => Asked::Send { code, expires_at },
        };
        // Without a mail there is still a code to be wrong about, or the next answer would tell.
        let mut stored = [0u8; 32];
        match &asked {
            Asked::Send { code, .. } => stored = code_tag(&key, user, code.as_str()),
            _ => OsRng.fill_bytes(&mut stored),
        }
        sqlx::query(
            "INSERT INTO join_mails (user_id, tag, network, is_sent, sent_at) VALUES (?, ?, ?, ?, ?)",
        )
        .bind(user)
        .bind(mailbox.as_slice())
        .bind(network.as_ref().map(<[u8; 32]>::as_slice))
        .bind(!had_enough)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        sqlx::query(
            "INSERT INTO join_codes (user_id, tag, code_tag, tries_left, expires_at)
             VALUES (?, ?, ?, ?, ?)
             ON CONFLICT (user_id) DO UPDATE SET tag = excluded.tag, code_tag = excluded.code_tag,
                 tries_left = excluded.tries_left, expires_at = excluded.expires_at",
        )
        .bind(user)
        .bind(mailbox.as_slice())
        .bind(stored.as_slice())
        .bind(TRIES)
        .bind(expires_at)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(asked)
    }

    /// Ends the step `email` with the code, which works once and for this account alone.
    pub async fn confirm_join_code(&self, user: UserId, code: &str) -> anyhow::Result<Confirmed> {
        let now = now_ms();
        let key = self.join_marks_key().await?;
        let mut tx = self.begin_write().await?;
        let is_open = open_steps(&mut tx, user).await?.is_some_and(|s| s.email);
        if !is_open {
            return Ok(Confirmed::Done { let_in: false });
        }
        // The try is spent before the code is looked at, so that none is ever free.
        let row: Option<(Vec<u8>, Vec<u8>)> = sqlx::query_as(
            "UPDATE join_codes SET tries_left = tries_left - 1
              WHERE user_id = ? AND tries_left > 0 AND expires_at > ? RETURNING tag, code_tag",
        )
        .bind(user)
        .bind(now)
        .fetch_optional(&mut *tx)
        .await?;
        let offered = code_tag(&key, user, code);
        let Some((mailbox, _)) = row.filter(|(_, stored)| *stored == offered) else {
            tx.commit().await?;
            return Ok(Confirmed::Wrong);
        };
        sqlx::query("DELETE FROM join_codes WHERE user_id = ?")
            .bind(user)
            .execute(&mut *tx)
            .await?;
        let proven = sqlx::query(
            "INSERT INTO join_addresses (user_id, tag, proven_at) VALUES (?, ?, ?)
             ON CONFLICT DO NOTHING",
        )
        .bind(user)
        .bind(mailbox)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        if proven.rows_affected() == 0 {
            tx.commit().await?;
            return Ok(Confirmed::Taken);
        }
        let email = Steps {
            email: true,
            ..Steps::default()
        };
        let let_in = end_steps(&mut tx, user, email).await? == Some(true);
        tx.commit().await?;
        Ok(Confirmed::Done { let_in })
    }
}

/// Forgets every open code and every proven address, for a check that is switched off.
pub(super) async fn forget_all(conn: &mut SqliteConnection) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM join_codes")
        .execute(&mut *conn)
        .await?;
    sqlx::query("DELETE FROM join_addresses")
        .execute(conn)
        .await?;
    Ok(())
}

pub(super) async fn forget_old(conn: &mut SqliteConnection, now: i64) -> sqlx::Result<u64> {
    let codes = sqlx::query("DELETE FROM join_codes WHERE expires_at <= ?")
        .bind(now)
        .execute(&mut *conn)
        .await?;
    let mails = sqlx::query("DELETE FROM join_mails WHERE sent_at <= ?")
        .bind(now - DAY_MS)
        .execute(&mut *conn)
        .await?;
    let addresses = sqlx::query(
        "DELETE FROM join_addresses
          WHERE user_id IN (SELECT u.id FROM users u JOIN space_removals r ON r.user_id = u.id
                             WHERE u.deleted_at IS NOT NULL AND r.removed_at <= ?)",
    )
    .bind(now - WAIT_AT_MOST_MS)
    .execute(conn)
    .await?;
    Ok(codes.rows_affected() + mails.rows_affected() + addresses.rows_affected())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_code_is_six_digits_and_fits_one_account() {
        let code = generate_code();
        assert_eq!(code.as_str().len(), 6);
        assert!(code.as_str().bytes().all(|b| b.is_ascii_digit()));
        assert!(!format!("{code:?}").contains(code.as_str()));
        let key = [7; 32];
        let (a, b) = (UserId::generate(), UserId::generate());
        assert_ne!(code_tag(&key, a, "123456"), code_tag(&key, b, "123456"));
    }
}
