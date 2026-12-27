// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which member is who in a copied Slack workspace, by the account they linked.
//!
//! A link counts for a copied person only where the export said the same workspace as Slack did.
//! `linked_accounts.person` holds the person's number once that is so; until then a link is a
//! link and nothing more, and a code from an administrator does the job.

use std::fmt;
use std::str::FromStr;

use slimm_discord::ids::Snowflake;
use sqlx::SqliteConnection;

use super::discord_import::{Claim, claim_person};
use super::{AccountLinkError, LinkedAccount, Store};
use crate::ids::UserId;

/// Somebody at Slack, by the numbers a copy has for their workspace and for them.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SlackIdentity {
    pub workspace: u64,
    pub person: u64,
}

impl fmt::Display for SlackIdentity {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}:{}", self.workspace, self.person)
    }
}

impl FromStr for SlackIdentity {
    type Err = anyhow::Error;

    fn from_str(text: &str) -> anyhow::Result<Self> {
        let (workspace, person) = text
            .split_once(':')
            .ok_or_else(|| anyhow::anyhow!("not somebody at Slack"))?;
        Ok(Self {
            workspace: workspace.parse()?,
            person: person.parse()?,
        })
    }
}

impl Store {
    /// Links `account` to `member`, and makes them the copied person it proves them to be.
    pub(crate) async fn link_slack_account(
        &self,
        member: UserId,
        account: &LinkedAccount,
        identity: SlackIdentity,
    ) -> Result<Option<Claim>, AccountLinkError> {
        let key = self
            .discord_key()
            .await
            .map_err(AccountLinkError::Internal)?;
        let mut tx = self.begin_write().await?;
        let saved = sqlx::query(
            "INSERT INTO linked_accounts
                 (user_id, provider, external_id, username, linked_at, display_name, workspace)
             VALUES (?1, 'slack', ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT (user_id, provider) DO UPDATE SET
                 person = CASE WHEN external_id = excluded.external_id THEN person END,
                 external_id = excluded.external_id, username = excluded.username,
                 linked_at = excluded.linked_at, display_name = excluded.display_name,
                 workspace = excluded.workspace",
        )
        .bind(member)
        .bind(identity.to_string())
        .bind(&account.username)
        .bind(account.linked_at)
        .bind(&account.display_name)
        .bind(&account.workspace)
        .execute(&mut *tx)
        .await;
        match saved {
            Err(sqlx::Error::Database(error)) if error.is_unique_violation() => {
                return Err(AccountLinkError::TakenByAnotherMember);
            }
            saved => saved?,
        };
        // Older copies know the workspace as the server; somebody of two is nobody's by a link.
        let is_known: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_people
                             WHERE snowflake = ?1 AND origin = 'slack'
                               AND (workspace = ?2 OR workspace IS NULL AND guilds = json_array(?2)))",
        )
        .bind(identity.person as i64)
        .bind(identity.workspace as i64)
        .fetch_one(&mut *tx)
        .await?;
        let mut claim = None;
        if is_known {
            count_links(&mut tx, identity).await?;
            claim = claim_person(&mut tx, &key, (member, Snowflake(identity.person)))
                .await
                .map_err(AccountLinkError::Internal)?;
        }
        tx.commit().await?;
        Ok(claim)
    }
}

/// From now on a link to this person counts if it is of this workspace, and no other does.
async fn count_links(conn: &mut SqliteConnection, identity: SlackIdentity) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE linked_accounts SET person = CASE WHEN external_id = ?1 THEN ?2 END
          WHERE provider = 'slack' AND (external_id = ?1 OR person = ?2)",
    )
    .bind(identity.to_string())
    .bind(identity.person.to_string())
    .execute(conn)
    .await?;
    Ok(())
}

/// Takes in what an export says about whose somebody is, and returns what is known from now on:
/// 0, which no workspace has, when it does not say or when two exports disagree.
pub(super) async fn settle_workspace(
    conn: &mut SqliteConnection,
    person: Snowflake,
    stated: Option<u64>,
) -> sqlx::Result<Option<i64>> {
    let Some(stated) = stated else {
        return Ok(None);
    };
    let known: Option<Option<i64>> =
        sqlx::query_scalar("SELECT workspace FROM imported_people WHERE snowflake = ?")
            .bind(person.0 as i64)
            .fetch_optional(&mut *conn)
            .await?;
    let workspace = match known.flatten() {
        Some(known) if known != stated as i64 => 0,
        _ => stated,
    };
    let person = person.0;
    count_links(conn, SlackIdentity { workspace, person }).await?;
    Ok(Some(workspace as i64))
}
