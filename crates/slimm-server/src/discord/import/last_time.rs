// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copying a server again begins with what was chosen the last time.

use uuid::Uuid;

use super::Options;
use crate::store::Store;

/// Chooses what was copied before. A name and rights were given then, and may be meant to differ by now.
pub(super) async fn choose_again(store: &Store, import: Uuid, guild: i64) -> anyhow::Result<()> {
    let channels = store.discord_channels_chosen_before(guild).await?;
    if channels.is_empty() {
        return Ok(());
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
