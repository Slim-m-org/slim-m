// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a start says or settles about the deployment before it serves.

use crate::{fd_limit, http, hub, store};

/// Prints this deployment's identity fingerprint where its operator can read
/// it, as the same five words a client shows when a pinned key changes.
///
/// A client that sees the key change asks the person to check it with whoever
/// runs the server, so the operator needs a copy to read aloud. It is public
/// information by construction - every client that connects is handed it - so
/// logging it discloses nothing. Generating the keypair on the first call is
/// also why this runs here: the line doubles as the record of when a
/// deployment's identity was established.
pub(crate) async fn log_server_identity(store: &store::Store) -> anyhow::Result<()> {
    let identity = store.server_identity().await?;
    tracing::info!(
        fingerprint = %identity.fingerprint_words().join(" "),
        "server identity; a client whose pinned key changed shows these words, so read them out"
    );
    Ok(())
}

/// Applies `SLIMM_SPACE_NAME` to a new database; a name the settings page would refuse stops the start.
pub(crate) async fn name_new_space(store: &store::Store, name: Option<&str>) -> anyhow::Result<()> {
    let Some(name) = name else { return Ok(()) };
    let name = http::validate_space_name(name).map_err(|_| {
        anyhow::anyhow!(
            "SLIMM_SPACE_NAME is not a name a Space can have: 1 to 64 visible characters"
        )
    })?;
    if store.name_new_space(name).await? {
        tracing::info!("the new Space is named from SLIMM_SPACE_NAME");
    }
    Ok(())
}

/// Says so, loudly, while the deployment has no administrator yet.
///
/// The first account to register claims the deployment: it is granted the
/// admin role and seeds `@everyone` and the first channels. Until that
/// happens the invite gate is skipped entirely, because there is nobody to
/// issue an invite. So between `docker compose up` and the operator getting
/// round to registering, whoever reaches `/auth/register` first becomes the
/// permanent administrator - and the stack is already publicly reverse-proxied
/// by then.
///
/// That window is short and usually harmless, but it is invisible, which is
/// the part worth fixing. An operator who reads their own startup log should
/// not have to learn this from the source.
pub(crate) async fn warn_if_unclaimed(store: &store::Store, token_set: bool) -> anyhow::Result<()> {
    if !store.is_bootstrapped().await? && !token_set {
        tracing::warn!(
            "this deployment has no administrator yet; the first account to \
             register claims it, so register yours before sharing the address"
        );
    }
    Ok(())
}

pub(crate) fn log_fd_limit(limit: Option<fd_limit::FdLimit>) {
    let Some(limit) = limit else {
        return;
    };
    tracing::info!(
        inherited = limit.inherited,
        soft = limit.soft,
        hard = limit.hard,
        "open file limit"
    );
    if limit.connection_cap(hub::MAX_CONNECTIONS) < hub::MAX_CONNECTIONS {
        tracing::warn!(
            soft = limit.soft,
            "the open file limit is too low for the live connection cap; raise the container's nofile ulimit"
        );
    }
}
