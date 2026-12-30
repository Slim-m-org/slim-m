// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who this deployment is: its identity keypair, the key a module caller id is
//! derived with, and its display name.

/// Longest Space name, in characters. Enforced in Rust so it can move without
/// a migration.
pub const MAX_SPACE_NAME_CHARS: usize = crate::limits::MAX_NAME_CHARS;

use tokio::sync::OnceCell;

use super::Store;
use crate::identity::purpose;

/// Keys read once, since none changes while the server runs. All but `join_marks` are derived
/// from the identity secret.
#[derive(Default)]
pub(in crate::store) struct DerivedKeys {
    module_caller: OnceCell<[u8; 32]>,
    link_preview_image: OnceCell<[u8; 32]>,
    download_link: OnceCell<[u8; 32]>,
    discord: OnceCell<[u8; 32]>,
    push_send_id: OnceCell<[u8; 32]>,
    link_portal: OnceCell<[u8; 32]>,
    pub(in crate::store) join_marks: OnceCell<[u8; 32]>,
}

impl Store {
    async fn derive(&self, purpose: &[u8]) -> anyhow::Result<[u8; 32]> {
        self.server_identity().await?;
        crate::identity::derived_key(&self.pool, &self.data_key, purpose).await
    }

    /// The server's long-lived identity keypair, generating and persisting
    /// one on the first call a fresh deployment ever makes. See
    /// [`crate::identity`] for what a client may and may not conclude from it.
    pub async fn server_identity(&self) -> anyhow::Result<crate::identity::ServerIdentity> {
        match crate::identity::read(&self.pool).await? {
            Some(identity) => Ok(identity),
            None => crate::identity::load_or_create(&self.writer).await,
        }
    }

    /// Signs a client's identity challenge; see [`crate::identity::sign_proof`].
    pub async fn sign_identity_proof(
        &self,
        challenge: &[u8],
    ) -> anyhow::Result<(crate::identity::ServerIdentity, [u8; 64])> {
        self.server_identity().await?;
        crate::identity::sign_proof(&self.pool, &self.data_key, challenge).await
    }

    /// Vouches for a member's call card; see [`crate::identity::vouch_for_card`].
    pub async fn vouch_for_card(&self, card: &crate::voice::CardBytes) -> anyhow::Result<[u8; 64]> {
        self.server_identity().await?;
        crate::identity::vouch_for_card(&self.pool, &self.data_key, card).await
    }

    /// The id this deployment names itself with to the connector supervisor, which binds to
    /// the first one it hears; derived, so it survives a restart and names nothing secret.
    pub async fn connector_deployment_id(&self) -> anyhow::Result<String> {
        let key = self.derive(purpose::CONNECTOR_DEPLOYMENT).await?;
        Ok(key[..16].iter().map(|b| format!("{b:02x}")).collect())
    }

    /// The secret a module's caller id is keyed with, so the id cannot be
    /// recomputed from a module id and a user id, both of which are public.
    pub async fn module_caller_key(&self) -> anyhow::Result<[u8; 32]> {
        self.derived_keys
            .module_caller
            .get_or_try_init(|| self.derive(purpose::MODULE_CALLER))
            .await
            .copied()
    }

    /// The secret link preview image tokens are signed with, so a token still
    /// redeems after a restart; see `http::link_preview::image_token`.
    pub async fn link_preview_image_key(&self) -> anyhow::Result<[u8; 32]> {
        self.derived_keys
            .link_preview_image
            .get_or_try_init(|| self.derive(purpose::LINK_PREVIEW_IMAGE))
            .await
            .copied()
    }

    /// The secret short-lived download links are signed with; see `http::download_links`.
    pub async fn download_link_key(&self) -> anyhow::Result<[u8; 32]> {
        self.derived_keys
            .download_link
            .get_or_try_init(|| self.derive(purpose::DOWNLOAD_LINK))
            .await
            .copied()
    }

    /// The secret behind everything Discord-shaped: imported ids, interaction tokens, file links.
    /// Each use mixes its own word into the message it signs.
    pub async fn discord_key(&self) -> anyhow::Result<[u8; 32]> {
        self.derived_keys
            .discord
            .get_or_try_init(|| self.derive(purpose::DISCORD))
            .await
            .copied()
    }

    /// The secret the ids of pushes are made with, so the relay learns nothing from one.
    pub async fn push_send_id_key(&self) -> anyhow::Result<[u8; 32]> {
        self.derived_keys
            .push_send_id
            .get_or_try_init(|| self.derive(purpose::PUSH_SEND_ID))
            .await
            .copied()
    }

    /// The secret behind the verifier of a visit to the sign-in portal; see `http::portal_link`.
    pub async fn link_portal_key(&self) -> anyhow::Result<[u8; 32]> {
        self.derived_keys
            .link_portal
            .get_or_try_init(|| self.derive(purpose::LINK_PORTAL))
            .await
            .copied()
    }

    /// This deployment's display name, shown to a prospective joiner (invite
    /// metadata) before they have an account.
    ///
    /// Backed by `server_meta` rather than a dedicated column: it is exactly
    /// the kind of singleton deployment-wide setting that table already
    /// exists for, seeded with a default by migration 0010. The fallback
    /// here is defensive only (every deployment gets the seeded row), not a
    /// substitute for it.
    pub async fn deployment_name(&self) -> anyhow::Result<String> {
        let value = sqlx::query_scalar!(
            r#"SELECT value AS "value!" FROM server_meta WHERE key = 'deployment_name'"#
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(value.unwrap_or_else(|| "slim-m".to_owned()))
    }

    /// Names a Space nobody has registered on and nobody has named, and says whether it did.
    pub async fn name_new_space(&self, name: &str) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE server_meta SET value = ?
              WHERE key = 'deployment_name' AND value = 'slim-m'
                AND NOT EXISTS (SELECT 1 FROM users)",
        )
        .bind(name)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() > 0)
    }

    /// Renames the deployment; the caller has already trimmed and bounded it.
    pub async fn set_deployment_name(&self, name: &str) -> anyhow::Result<()> {
        sqlx::query!(
            "INSERT INTO server_meta (key, value) VALUES ('deployment_name', ?)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            name
        )
        .execute(&self.writer)
        .await?;
        Ok(())
    }
}
