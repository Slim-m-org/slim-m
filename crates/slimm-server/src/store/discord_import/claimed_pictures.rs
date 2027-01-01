// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who claimed a copied account and has no picture of their own.

use super::claims::is_still_linked;
use crate::ids::UserId;
use crate::store::Store;

/// Those who claimed before their picture came along were looked at, which happens once: whoever
/// removes it afterwards keeps none.
pub(crate) const CLAIMED_PICTURES: &str = "claimed_pictures_given";

impl Store {
    /// The copied account and the member of each claim, or of those `by` one member, the latest
    /// first. Nobody is named who has a picture or took the link back.
    pub(crate) async fn claims_without_picture(
        &self,
        by: Option<UserId>,
    ) -> anyhow::Result<Vec<(UserId, UserId)>> {
        let claims: Vec<(UserId, UserId)> = sqlx::query_as(
            "SELECT c.imported_id, c.user_id FROM imported_people_claims c JOIN users u ON u.id = c.user_id
              WHERE u.avatar_updated_at IS NULL AND u.deleted_at IS NULL
                AND (?1 IS NULL OR c.user_id = ?1)
              ORDER BY c.created_at DESC",
        )
        .bind(by)
        .fetch_all(&self.pool)
        .await?;
        let mut conn = self.pool.acquire().await?;
        let mut linked = Vec::with_capacity(claims.len());
        for (imported, member) in claims {
            if is_still_linked(&mut conn, imported.0, member.0).await? {
                linked.push((imported, member));
            }
        }
        Ok(linked)
    }
}
