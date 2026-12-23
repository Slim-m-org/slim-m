// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which bot a token speaks for, in either of its two shapes.

use slimm_discord::token;

use super::ids::Ids;
use crate::ids::UserId;
use crate::store::{BOT_TOKEN_PREFIX, SessionContext, Store};

/// Signs a bot in with its slim-m token, or with the same secret in the shape of a Discord
/// token. That shape names a bot, and the secret of another one does not open it.
pub(super) async fn sign_in(store: &Store, said: &str) -> anyhow::Result<Option<SessionContext>> {
    let (named, plain) = match token::unwrap(said) {
        Some((bot, secret)) => (Some(bot), format!("{BOT_TOKEN_PREFIX}{secret}")),
        None => (None, said.to_owned()),
    };
    // A connector acts for a person within limits this API knows nothing about.
    let found = store.authenticate_bot(&plain).await?;
    let Some(ctx) = found.filter(|ctx| ctx.connector.is_none()) else {
        return Ok(None);
    };
    match named {
        Some(bot) if Ids(store).find_user(bot).await? != Some(ctx.user_id) => Ok(None),
        _ => Ok(Some(ctx)),
    }
}

/// A bot's slim-m token in the shape of a Discord token, for the libraries that check it.
pub(crate) async fn discord_shape(
    store: &Store,
    bot: UserId,
    plain: &str,
) -> anyhow::Result<Option<String>> {
    let Some(secret) = plain.strip_prefix(BOT_TOKEN_PREFIX) else {
        return Ok(None);
    };
    Ok(token::wrap(Ids(store).user(bot).await?, secret))
}
