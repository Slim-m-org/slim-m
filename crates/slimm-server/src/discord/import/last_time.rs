// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is chosen before the owner chooses: what was copied the last time, and nothing that
//! would replace what the Space made its own.

use uuid::Uuid;

use super::Options;
use crate::store::Store;

/// Chooses what was copied before. A name and rights were given then, and may be meant to differ by now.
/// `is_named` when it is known what the server is called.
pub(super) async fn choose_again(
    store: &Store,
    import: Uuid,
    guild: i64,
    is_named: bool,
) -> anyhow::Result<()> {
    let channels = store.discord_channels_chosen_before(guild).await?;
    if channels.is_empty() {
        let options = Options {
            identity: is_named && !store.has_own_identity().await?,
            ..Options::default()
        };
        let text = serde_json::to_string(&options)?;
        return store.set_discord_import_options(import, &text).await;
    }
    let last = store.last_discord_options(guild, import).await?;
    let last: Options = serde_json::from_str(&last.unwrap_or_default()).unwrap_or_default();
    let options = Options {
        channels: Some(channels),
        identity: false,
        everyone_rights: false,
        ..last
    };
    let text = serde_json::to_string(&options)?;
    store.set_discord_import_options(import, &text).await
}
