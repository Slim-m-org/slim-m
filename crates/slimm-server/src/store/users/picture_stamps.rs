// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When a member's avatar, banner and call tile picture were last set or cleared. The bytes themselves belong to
//! `Media`; only the version a reader sees is kept here.

use crate::ids::UserId;
use crate::store::{Store, Turn, User};

impl Store {
    /// Marks the caller's avatar as freshly set, stamping `avatar_updated_at`
    /// with now. Called after the bytes are already written to disk (see
    /// `Media::write_avatar`), never before: the file-then-row ordering means
    /// a crash between the two steps leaves the old avatar's timestamp
    /// pointing at bytes that were just overwritten, not a row that promises
    /// an avatar no file backs.
    ///
    /// Returns `None` if the account is gone, the same tiny race documented
    /// on [`Store::update_profile`].
    pub async fn set_avatar_updated(&self, user_id: UserId) -> anyhow::Result<Option<User>> {
        let mut turn = self.turn().await?;
        if !self.stamp_avatar(&mut turn, user_id).await? {
            return Ok(None);
        }
        turn.commit().await?;
        self.user_profile(user_id).await
    }

    /// Gives the avatar a new version, which counts once `turn` is committed; false for an
    /// account that is gone. Have the picture in place by then, or readers keep the old one as
    /// the new version.
    pub async fn stamp_avatar(&self, turn: &mut Turn, user_id: UserId) -> anyhow::Result<bool> {
        let now = crate::store::now_ms();
        let affected = sqlx::query!(
            "UPDATE users SET avatar_updated_at = ? WHERE id = ? AND deleted_at IS NULL",
            now,
            user_id
        )
        .execute(&mut *turn.tx)
        .await?
        .rows_affected();
        Ok(affected == 1)
    }

    /// Stamps `banner_updated_at` after the banner bytes are written, the same file-then-row order as an avatar.
    pub async fn set_banner_updated(&self, user_id: UserId) -> anyhow::Result<Option<User>> {
        let mut turn = self.turn().await?;
        if !self.stamp_banner(&mut turn, user_id).await? {
            return Ok(None);
        }
        turn.commit().await?;
        self.user_profile(user_id).await
    }

    /// Gives the banner a new version, which counts once `turn` is committed; false for an
    /// account that is gone. Have the picture in place by then, or readers keep the old one as
    /// the new version.
    pub async fn stamp_banner(&self, turn: &mut Turn, user_id: UserId) -> anyhow::Result<bool> {
        let now = crate::store::now_ms();
        let affected = sqlx::query!(
            "UPDATE users SET banner_updated_at = ? WHERE id = ? AND deleted_at IS NULL",
            now,
            user_id
        )
        .execute(&mut *turn.tx)
        .await?
        .rows_affected();
        Ok(affected == 1)
    }

    /// Clears a banner so the profile colour shows again; the file is removed by the caller.
    pub async fn clear_banner_in(
        &self,
        Turn { mut tx, .. }: Turn,
        user_id: UserId,
    ) -> anyhow::Result<Option<User>> {
        let affected = sqlx::query!(
            "UPDATE users SET banner_updated_at = NULL WHERE id = ? AND deleted_at IS NULL",
            user_id
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        tx.commit().await?;
        if affected == 0 {
            return Ok(None);
        }
        self.user_profile(user_id).await
    }

    /// Stamps the call tile's own picture after its bytes are written, as for a banner, and puts it on the tile.
    pub async fn set_call_tile_picture_updated(
        &self,
        user_id: UserId,
    ) -> anyhow::Result<Option<User>> {
        let mut turn = self.turn().await?;
        if !self.stamp_call_tile_picture(&mut turn, user_id).await? {
            return Ok(None);
        }
        turn.commit().await?;
        self.user_profile(user_id).await
    }

    /// [`Store::stamp_banner`] for the call tile's own picture, which the tile stands on from then
    /// on: nobody sends one for a tile that is to show something else.
    pub async fn stamp_call_tile_picture(
        &self,
        turn: &mut Turn,
        user_id: UserId,
    ) -> anyhow::Result<bool> {
        let now = crate::store::now_ms();
        let affected = sqlx::query!(
            "UPDATE users SET call_tile_picture_updated_at = ?, call_tile_picture_chosen = 1,
                 call_tile = 'banner'
             WHERE id = ? AND deleted_at IS NULL",
            now,
            user_id
        )
        .execute(&mut *turn.tx)
        .await?
        .rows_affected();
        Ok(affected == 1)
    }

    /// Takes the call tile's own picture away. A tile that stood on it is the banner again, and
    /// one that is a colour or plain stays that.
    pub async fn clear_call_tile_picture_in(
        &self,
        Turn { mut tx, .. }: Turn,
        user_id: UserId,
    ) -> anyhow::Result<Option<User>> {
        let affected = sqlx::query!(
            "UPDATE users SET call_tile_picture_updated_at = NULL, call_tile_picture_chosen = 0
             WHERE id = ? AND deleted_at IS NULL",
            user_id
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        tx.commit().await?;
        if affected == 0 {
            return Ok(None);
        }
        self.user_profile(user_id).await
    }

    /// Clears the caller's avatar. The file itself is removed by the caller
    /// (`Media::delete_avatar`) after this succeeds.
    pub async fn clear_avatar(&self, user_id: UserId) -> anyhow::Result<Option<User>> {
        let turn = self.turn().await?;
        self.clear_avatar_in(turn, user_id).await
    }

    pub async fn clear_avatar_in(
        &self,
        Turn { mut tx, .. }: Turn,
        user_id: UserId,
    ) -> anyhow::Result<Option<User>> {
        let affected = sqlx::query!(
            "UPDATE users SET avatar_updated_at = NULL WHERE id = ? AND deleted_at IS NULL",
            user_id
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        tx.commit().await?;
        if affected == 0 {
            return Ok(None);
        }
        self.user_profile(user_id).await
    }
}
