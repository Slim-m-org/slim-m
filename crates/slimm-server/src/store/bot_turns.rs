// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The bot writes for a caller with nothing to judge first; each takes a turn of its own.

use super::Store;
use super::bots::{Bot, CreateBotError, NewBot, UpdateBotPermissionsError};
use crate::ids::{SessionId, UserId};
use crate::permissions::Permissions;

impl Store {
    /// [`Self::create_bot`] with the prefix the admin assigned; `prefix` is already validated.
    pub async fn create_bot_with_prefix(
        &self,
        username: &str,
        display_name: &str,
        permissions: Permissions,
        created_by: UserId,
        prefix: Option<&str>,
    ) -> Result<NewBot, CreateBotError> {
        let turn = self.turn().await.map_err(CreateBotError::Internal)?;
        self.create_bot_with_prefix_in(
            turn,
            username,
            display_name,
            permissions,
            created_by,
            prefix,
        )
        .await
    }

    /// Revokes a bot's token and session in one transaction, so a failure leaves the token
    /// live and the call retryable. The account and its roles stay, so a role shared with a
    /// human is unaffected.
    ///
    /// Returns `None` if no bot by that id exists, and otherwise the sessions
    /// it revoked. The caller must publish
    /// [`crate::hub::Event::SessionRevoked`] for each.
    pub async fn revoke_bot(
        &self,
        bot_user_id: UserId,
        revoked_by: UserId,
    ) -> anyhow::Result<Option<Vec<SessionId>>> {
        let turn = self.turn().await?;
        self.revoke_bot_in(turn, bot_user_id, revoked_by).await
    }

    /// Changes what a bot's managed role grants; `permissions` is already validated by
    /// `http::bots`. Non-zero bits create the role if the bot has none, and zero deletes it
    /// (the bot keeps the shared Bots role). A revoked bot still counts (ADR 0028);
    /// `NoSuchBot` means no bot record exists.
    pub async fn update_bot_permissions(
        &self,
        bot_user_id: UserId,
        actor_id: UserId,
        permissions: Permissions,
    ) -> Result<Bot, UpdateBotPermissionsError> {
        let turn = self
            .turn()
            .await
            .map_err(UpdateBotPermissionsError::Internal)?;
        self.update_bot_permissions_in(turn, bot_user_id, actor_id, permissions)
            .await
    }
}
