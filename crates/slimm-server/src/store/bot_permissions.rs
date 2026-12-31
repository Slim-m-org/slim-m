// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Changing what a bot may do: its managed role, and its rights beside it.

use super::bots::Bot;
use super::discord::rights::{DiscordRights, keep_discord_rights, kept_discord_rights};
use super::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use super::roles::role_bots::set_managed_role;
use super::{Store, Turn, now_ms};
use crate::ids::UserId;
use crate::permissions::Permissions;

/// Why changing a bot's permissions failed.
#[derive(Debug)]
pub enum UpdateBotPermissionsError {
    /// No bot by that id, or it has no managed role to change.
    NoSuchBot,
    /// A new right beside its role that the caller does not hold in this server's own terms.
    NotCovered,
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for UpdateBotPermissionsError {
    fn from(err: sqlx::Error) -> Self {
        UpdateBotPermissionsError::Internal(err.into())
    }
}

impl From<anyhow::Error> for UpdateBotPermissionsError {
    fn from(err: anyhow::Error) -> Self {
        UpdateBotPermissionsError::Internal(err)
    }
}

impl Store {
    /// Changes what a bot's managed role grants; `permissions` is already validated by
    /// `http::bots`, and `discord_rights` is `None` to leave those alone. What `held`, the
    /// caller's own rights, does not cover is judged here, against what the bot has at the write.
    /// Non-zero bits create the role if the bot has none, and zero deletes it (the bot keeps the
    /// shared Bots role). A revoked bot still counts (ADR 0028);
    /// `NoSuchBot` means no bot record exists.
    pub async fn update_bot_permissions(
        &self,
        bot_user_id: UserId,
        (actor_id, held): (UserId, Permissions),
        permissions: Permissions,
        discord_rights: Option<DiscordRights>,
    ) -> Result<Bot, UpdateBotPermissionsError> {
        let turn = self.turn().await?;
        self.update_bot_permissions_in(
            turn,
            bot_user_id,
            (actor_id, held),
            permissions,
            discord_rights,
        )
        .await
    }

    /// [`Self::update_bot_permissions`] in a turn the caller judged under.
    pub async fn update_bot_permissions_in(
        &self,
        Turn { mut tx, .. }: Turn,
        bot_user_id: UserId,
        (actor_id, held): (UserId, Permissions),
        permissions: Permissions,
        discord_rights: Option<DiscordRights>,
    ) -> Result<Bot, UpdateBotPermissionsError> {
        let bot = sqlx::query!(
            r#"SELECT u.display_name FROM users u
               WHERE u.id = ? AND u.is_bot = 1 AND u.deleted_at IS NULL
                 AND EXISTS (SELECT 1 FROM bot_tokens t WHERE t.bot_user_id = u.id)"#,
            bot_user_id
        )
        .fetch_optional(&mut *tx)
        .await?;
        let Some(bot) = bot else {
            return Err(UpdateBotPermissionsError::NoSuchBot);
        };
        let before = kept_discord_rights(&mut tx, bot_user_id).await?;
        let discord_rights = discord_rights.unwrap_or(before);
        if !discord_rights.may_be_given(before, held) {
            return Err(UpdateBotPermissionsError::NotCovered);
        }
        let now = now_ms();
        let (role_id, mut reason) =
            set_managed_role(&mut tx, bot_user_id, &bot.display_name, permissions, now).await?;
        if discord_rights != before {
            keep_discord_rights(&mut tx, bot_user_id, discord_rights).await?;
            reason = format!("{reason}; {}", discord_rights.told());
        }

        record_moderation_audit(
            &mut tx,
            ModerationAudit {
                actor_id,
                subject_id: bot_user_id,
                action: ModerationAction::BotPermissionGrant,
                reason: Some(&reason),
                until: None,
                created_at: now,
            },
        )
        .await?;

        // Read inside the write, so no fallible await sits between the commit and the announcement.
        let bot = sqlx::query!(
            r#"SELECT u.id AS "user_id!: UserId", u.username, u.display_name, u.created_at, u.bot_prefix, u.call_tile_picture_updated_at,
                      t.name AS "token_name?", t.last_used_at AS "last_used_at?"
               FROM users u
               LEFT JOIN bot_tokens t ON t.bot_user_id = u.id AND t.revoked_at IS NULL
               WHERE u.id = ?"#,
            bot_user_id
        )
        .fetch_one(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(Bot {
            user_id: bot.user_id,
            username: bot.username,
            display_name: bot.display_name,
            created_at: bot.created_at,
            token_name: bot.token_name,
            token_last_used_at: bot.last_used_at,
            role_id,
            permissions,
            prefix: bot.bot_prefix,
            discord_rights,
            call_tile_picture_updated_at: bot.call_tile_picture_updated_at,
        })
    }
}
