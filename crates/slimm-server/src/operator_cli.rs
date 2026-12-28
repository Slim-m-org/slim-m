// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-server import-emoji` and `slimm-server clear-totp`, run by an operator beside the server.

use crate::config::Config;
use crate::store::{Store, TotpError};

/// Imports a directory of images as custom emoji, printing a line per file.
///
/// Reads the same `SLIMM_`-prefixed configuration [`crate::run`] does and opens the
/// same database, data key and blob directory through the same wiring, so an
/// operator points it at a deployment by running it where the server runs, and
/// what it writes is sealed and recorded exactly as an upload would be. It is
/// safe to run against a live server: SQLite in WAL mode takes concurrent
/// writers from separate processes, and every emoji is its own transaction.
///
/// Errors if any file did not end up as an emoji, so a script sees a non-zero
/// exit rather than having to parse the report.
pub async fn import_emoji(dir: &std::path::Path) -> anyhow::Result<()> {
    crate::init_tracing_to_stderr();
    let config = Config::from_env_with_key()?;
    let (store, media) = crate::blob_sealing::open_for_tool(&config).await?;

    let report = crate::emoji::import::import_directory(&store, &media, dir).await?;
    print!("{report}");

    if !report.is_clean() {
        anyhow::bail!(
            "{} of {} files are not emoji",
            report.unimported(),
            report.files.len()
        );
    }
    Ok(())
}

/// Clears a member's second factor straight in the database, for an operator
/// who has file access and no administrator able to sign in.
///
/// Does what `DELETE /admin/users/{id}/totp` does: removes the factor and its
/// recovery codes, revokes every session, and writes a `totp_cleared` audit row
/// with no actor, since nobody was signed in. Safe beside a running server for
/// the same reason [`import_emoji`] is.
pub async fn clear_totp(username: &str) -> anyhow::Result<()> {
    crate::init_tracing_to_stderr();
    let config = Config::from_env_with_key()?;
    let pool = crate::db::open(&config).await?;
    let store = Store::new(pool);

    let Some(user_id) = store.live_user_id_by_username(username).await? else {
        anyhow::bail!("no account is named {username:?}");
    };
    match store.clear_totp_factor(None, user_id).await {
        Ok(revoked) => {
            println!(
                "cleared two-factor for {username}; signed out {} session(s)",
                revoked.len()
            );
            Ok(())
        }
        Err(TotpError::NotEnrolled) => {
            anyhow::bail!("{username:?} has no two-factor authentication to clear")
        }
        Err(other) => anyhow::bail!("could not clear two-factor for {username:?}: {other:?}"),
    }
}
