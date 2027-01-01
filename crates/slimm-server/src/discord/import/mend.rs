// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Puts right what older copies stored wrongly about people and roles, once after an update. The
//! bot has often left the server by then, so nothing here needs it: pictures are open to anybody
//! who knows their address. Only bots are looked for after every copy, for whoever came with it.

use std::time::Duration;

use futures_util::StreamExt;
use slimm_discord::ids::Snowflake;
use slimm_discord_reader::{FileStream, Files, ReadError};
use tokio::sync::OwnedMutexGuard;

use super::banner::{self, copy_missing_banner};
use super::claimed_picture;
use super::emoji::ONE_PICTURE;
use super::people::{PICTURE_MAX, picture_path};
use super::{Imports, Options};
use crate::hub::Event;
use crate::ids::UserId;
use crate::media::{AVATAR_SIDE, fit_profile_image};
use crate::state::AppState;
use crate::store::Store;
use crate::store::discord_import::{
    CopiedColour, ImportState, PEOPLE_MENDED, ROLES_EXACT, ROLES_RECOLOURED, person_tag,
};
use crate::store::{NEUTRAL_ROLE_COLOR, ROLE_PALETTE, RoleColor};

const PEOPLE_AT_ONCE: i64 = 100;
/// Beside everything else the server does.
const PICTURES_AT_ONCE: usize = 2;
/// Then the store of pictures is out of reach, and the next start tries again.
const FAILURES_IN_A_ROW: usize = 5;
const WAITS_AT_MOST: Duration = Duration::from_secs(60);

/// One after the other, and before the emoji of old messages, which can take hours: a small server
/// has no room for the pictures of all of them at once. Does nothing once everything is right.
pub(super) fn spawn(state: AppState, turn: OwnedMutexGuard<()>) {
    crate::sleep::work::spawn("start_up", async move {
        let _turn = turn;
        if copy_missing_banner(&state).await {
            banner::try_again(state.clone());
        }
        if let Err(err) = claimed_picture::give_to_earlier_claims(&state).await {
            tracing::warn!(error = %err, "pictures of claimed accounts could not be handed over yet");
        }
        match once(&state).await {
            Ok(true) => tracing::info!("people copied from Discord are up to date"),
            Ok(false) => {}
            Err(err) => tracing::warn!(error = %err, "copied people could not be put right yet"),
        }
    });
}

/// Whether this was the run that finished it.
async fn once(state: &AppState) -> anyhow::Result<bool> {
    // Before the question below: older servers learned one of the two later.
    roles(state).await?;
    if state.store.is_mended(PEOPLE_MENDED).await? {
        return Ok(false);
    }
    bots(state).await?;
    let is_done = state.discord_imports.fetch_better_pictures(state).await?;
    if is_done {
        state.store.mended(PEOPLE_MENDED).await?;
    }
    Ok(is_done)
}

/// A copy from Discord `with_pictures` asked for all of them itself, those of older copies too.
/// When not one came the next start tries again.
pub(super) async fn after_a_copy(state: &AppState, with_pictures: bool) -> anyhow::Result<()> {
    bots(state).await?;
    if with_pictures && state.store.has_a_full_size_picture().await? {
        state.store.mended(PEOPLE_MENDED).await?;
    }
    Ok(())
}

async fn bots(state: &AppState) -> anyhow::Result<()> {
    let store = &state.store;
    let bots = store.bots_taken_for_webhooks().await?;
    for bot in &bots {
        store.is_a_copied_bot(*bot).await?;
    }
    if !bots.is_empty() {
        state.hub.imported_people_changed();
    }
    Ok(())
}

/// Gives roles of older copies the exact colour Discord sent. One time only, at a start or before
/// the first new copy lays any, because nobody can tell an index that somebody chooses later from
/// one an older server gave.
pub(super) async fn roles(state: &AppState) -> anyhow::Result<()> {
    let store = &state.store;
    if store.is_mended(ROLES_EXACT).await? {
        return Ok(());
    }
    let knew_neutral = store.is_mended(ROLES_RECOLOURED).await?;
    for one in store.colours_of_copied_roles().await? {
        // Any other index is one somebody here chose, and stays.
        if !is_as_copied(&one, knew_neutral) {
            continue;
        }
        let exact = RoleColor::exact(one.sent.into());
        if store.recolour_copied_role(&one, exact).await? {
            state.hub.publish(Event::RoleChanged {
                role_id: one.role,
                change: None,
            });
        }
    }
    store.mended(ROLES_EXACT).await
}

/// Whether an older server gave the role this index. White, grey and black got the closest one
/// at first and the neutral one later.
fn is_as_copied(one: &CopiedColour, knew_neutral: bool) -> bool {
    let neutral = Some(NEUTRAL_ROLE_COLOR as i64);
    let is_neutral = RoleColor::exact(one.sent.into()).index() == neutral;
    let is_first = one.index == closest_as_before(one.sent);
    match is_neutral {
        true => Some(one.index) == neutral || is_first && !knew_neutral,
        false => is_first,
    }
}

/// How older servers chose, all parts of a colour weighing the same.
fn closest_as_before(rgb: u32) -> i64 {
    let part = |color: i64, shift: i64| color >> shift & 0xFF;
    let distance = |other: i64| -> i64 {
        [16, 8, 0]
            .iter()
            .map(|&shift| (part(rgb.into(), shift) - part(other, shift)).pow(2))
            .sum()
    };
    let closest = (0..NEUTRAL_ROLE_COLOR).min_by_key(|&index| distance(ROLE_PALETTE[index]));
    closest.unwrap_or(0) as i64
}

impl Imports {
    /// Fetches the pictures people had in the server itself, and all of them in full size. What
    /// cannot be had any more stays as it is. False when it has to be tried again later.
    async fn fetch_better_pictures(&self, state: &AppState) -> anyhow::Result<bool> {
        let store = &state.store;
        if is_copying(store).await? {
            tracing::info!("pictures of copied people wait for the copy that runs now");
            return Ok(false);
        }
        let Some(last) = store.last_copy_from_discord().await? else {
            return Ok(true);
        };
        let options: Options = serde_json::from_str(&last.options).unwrap_or_default();
        if !options.avatars {
            return Ok(true);
        }
        let config = &self.0.config;
        let files = Files::new(&config.file_origins)?;
        let cdn = config.cdn.trim_end_matches('/');
        let key = store.discord_key().await?;
        let (mut came, mut missing, mut failures) = (0, 0, 0);
        let mut after = None;
        while failures < FAILURES_IN_A_ROW {
            let people = store
                .imported_people_without_picture(after, PEOPLE_AT_ONCE)
                .await?;
            let Some(last) = people.last() else {
                break;
            };
            after = Some(last.0);
            if is_copying(store).await? {
                return Ok(false);
            }
            let blocked = store.blocked_people().await?;
            let wanted = people.into_iter().filter(|(_, id, wanted)| {
                // Slack's come from its export alone.
                wanted.contains('/') && !blocked.contains(&person_tag(&key, *id))
            });
            let mut fetched = futures_util::stream::iter(wanted)
                .map(|one| {
                    let files = &files;
                    async move { (picture_of(state, (files, cdn), &one).await, one) }
                })
                .buffer_unordered(PICTURES_AT_ONCE);
            let mut is_new = false;
            while failures < FAILURES_IN_A_ROW
                && let Some((answer, one)) = fetched.next().await
            {
                match answer? {
                    Ok(bytes) => {
                        (came, failures) = (came + 1, 0);
                        is_new |= store_picture(state, one, bytes).await?;
                    }
                    Err(ReadError::NotFound | ReadError::Forbidden) => {
                        (missing, failures) = (missing + 1, 0);
                    }
                    Err(_) => (missing, failures) = (missing + 1, failures + 1),
                }
            }
            if is_new {
                state.hub.imported_pictures_changed();
            }
        }
        if came + missing > 0 {
            tracing::info!(came, missing, "asked again for pictures of copied people");
        }
        // A store that refuses this server says the same as one where a picture is gone.
        Ok(failures < FAILURES_IN_A_ROW && (came > 0 || missing == 0))
    }
}

/// A copy that is not over fetches the pictures itself.
/// One that only waits for somebody to go on with it can do so for weeks.
async fn is_copying(store: &Store) -> anyhow::Result<bool> {
    let latest = store.latest_discord_import().await?;
    Ok(latest.is_some_and(|latest| latest.state == ImportState::Running))
}

/// The picture somebody had in the server, else their usual one.
async fn picture_of(
    state: &AppState,
    (files, cdn): (&Files, &str),
    (user, id, wanted): &(UserId, Snowflake, String),
) -> anyhow::Result<Result<Vec<u8>, ReadError>> {
    let answer = patiently(files, &format!("{cdn}/{}", picture_path(*id, wanted))).await;
    if !matches!(answer, Err(ReadError::NotFound)) {
        return Ok(answer);
    }
    Ok(
        match state.store.usual_picture_instead(*user, wanted).await? {
            Some(usual) => patiently(files, &format!("{cdn}/{usual}")).await,
            None => answer,
        },
    )
}

/// Once more when Discord asks to wait.
async fn patiently(files: &Files, address: &str) -> Result<Vec<u8>, ReadError> {
    let answer = fetch(files, address).await;
    let Err(ReadError::Busy(wait)) = answer else {
        return answer;
    };
    tokio::time::sleep(wait.min(WAITS_AT_MOST)).await;
    fetch(files, address).await
}

/// One that trickles in must not keep the others waiting.
async fn fetch(files: &Files, address: &str) -> Result<Vec<u8>, ReadError> {
    let fetched = async { whole(files.open(address).await?).await };
    let too_slow = |_| ReadError::Unavailable("the picture took too long".to_owned());
    tokio::time::timeout(ONE_PICTURE, fetched)
        .await
        .map_err(too_slow)?
}

async fn whole(stream: FileStream) -> Result<Vec<u8>, ReadError> {
    let mut parts = stream.bytes;
    let mut bytes = Vec::new();
    while let Some(part) = parts.next().await {
        bytes.extend(part.map_err(|err| ReadError::Unavailable(err.to_string()))?);
        if bytes.len() as u64 > PICTURE_MAX {
            return Err(ReadError::NotFound);
        }
    }
    Ok(bytes)
}

/// False when it is no picture, or nobody is copied under this account any more.
async fn store_picture(
    state: &AppState,
    (user, _, wanted): (UserId, Snowflake, String),
    bytes: Vec<u8>,
) -> anyhow::Result<bool> {
    let Ok(fitted) = fit_profile_image(bytes, AVATAR_SIDE).await else {
        return Ok(false);
    };
    let (store, media, name) = (&state.store, &state.media, user.to_string());
    let _guard = media.profile_guard().await;
    if !store.is_copied_person(user).await? {
        return Ok(false);
    }
    media.write_avatar(&name, fitted).await?;
    store.imported_picture_stored(user, &wanted).await?;
    // Their owner can have come in between, and gets nothing that was not theirs.
    let is_theirs = store.is_copied_person(user).await?;
    if !is_theirs {
        media.delete_avatar(&name).await?;
    }
    Ok(is_theirs)
}

#[cfg(test)]
mod tests {
    use uuid::Uuid;

    use super::*;
    use crate::ids::RoleId;

    #[test]
    fn only_an_index_an_older_server_gave_counts_as_untouched() {
        for (sent, index, before, after) in [
            (0xFF_FFFF, 8, true, false),
            (0xFF_FFFF, 10, true, true),
            (0xFF_FFFF, 3, false, false),
            (0xFF_0000, 6, true, true),
            (0xFF_0000, 10, false, false),
            (0x00_FFFF, 1, true, true),
            (0xC9_A227, 0, true, true),
        ] {
            let role = RoleId(Uuid::nil());
            let one = CopiedColour { role, index, sent };
            let said = (is_as_copied(&one, false), is_as_copied(&one, true));
            assert_eq!(said, (before, after), "{sent:x} as {index}");
        }
    }
}
