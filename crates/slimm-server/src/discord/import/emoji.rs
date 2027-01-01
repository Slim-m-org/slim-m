// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji of other servers and stickers in copied messages. Discord's public file store hands
//! their pictures out by number and asks for no bot, so messages that were copied without them get
//! them later: by themselves, in small steps, and once per picture.

use std::collections::BTreeSet;
use std::time::Duration;

use futures_util::StreamExt;
use sha2::{Digest, Sha256};
use slimm_discord_reader::{Files, ReadError};

use crate::emoji::MAX_IMAGE_BYTES;
use crate::forward_events::publish_detached;
use crate::http::publish_reactions;
use crate::http::storage_room::{Incoming, reserve_room};
use crate::media::{self, MAX_EMOJI_SIDE, Motion};
use crate::sleep::work;
use crate::state::AppState;
use crate::store::DetachedForward;
use crate::store::discord_import::{CopiedEmojiRow, Fetched, GifSticker, StoredFile};
use crate::store::smaller::PICTURE_STEP;

/// Between two looks for what could not be fetched until now.
const LOOK_EVERY: Duration = Duration::from_secs(60 * 60);
/// Others wait to write for as long as one step takes, and everybody connected hears of each
/// message that changed.
const MESSAGES_AT_ONCE: i64 = 50;
const BETWEEN_STEPS: Duration = Duration::from_millis(20);
const BETWEEN_NEWS: Duration = Duration::from_millis(200);
pub(super) const PICTURES_AT_ONCE: usize = 4;
const WANTED_AT_ONCE: i64 = 200;
pub(super) const ONE_PICTURE: Duration = Duration::from_secs(60);
/// When Discord's file store wants to be left alone for longer than this in all, the next look
/// goes on.
pub(super) const LONGEST_REST: Duration = Duration::from_secs(5 * 60);
const COPY_WAITS: Duration = Duration::from_secs(5 * 60);
/// So many in a row without an answer mean that the file store is out of reach.
pub(super) const AWAY: usize = 3;

/// Looks for messages to mend now and every hour.
pub(super) fn spawn(state: AppState) {
    crate::blocking::detached(async move {
        loop {
            // First, or messages would have the server's own as those of another for a while.
            let once = state.clone();
            let done = work::spawn("discord_import", async move {
                super::expressions::mend_quietly(&once).await;
            });
            done.await.ok();
            let once = state.clone();
            let done = work::spawn("discord_import", async move { mend_quietly(&once).await });
            done.await.ok();
            tokio::time::sleep(LOOK_EVERY).await;
        }
    });
}

/// Looks for the emoji of a copy before it is called done. One with very many is not kept waiting
/// for all of them; the hourly look goes on.
pub(super) async fn after_a_copy(state: &AppState) {
    tokio::time::timeout(COPY_WAITS, mend_quietly(state))
        .await
        .ok();
}

/// [`mend`] for a caller with something better to do than to fail; the next look goes on.
async fn mend_quietly(state: &AppState) {
    if let Err(err) = mend(state).await {
        tracing::error!(error = %err, "emoji of copied messages were not all fetched; the next look goes on");
    }
}

/// Fetches what is missing, and writes the messages that have it anew. Any end in the middle
/// leaves the rest for the next time.
pub async fn mend(state: &AppState) -> anyhow::Result<()> {
    let _one_at_a_time = state.discord_imports.0.mending.lock().await;
    let store = &state.store;
    look_at_messages(state).await?;
    let pictures = Pictures::new(state)?;
    let mut rested = Duration::ZERO;
    loop {
        write_messages(state).await?;
        let wanted = store.wanted_copied_emoji(WANTED_AT_ONCE).await?;
        if wanted.is_empty() {
            break;
        }
        let refused = pictures.fetch(state, wanted).await?;
        store.count_copied_emoji().await?;
        state.hub.emoji_changed(false);
        match refused {
            None => {}
            Some(wait) => {
                rested += wait;
                if rested > LONGEST_REST {
                    break;
                }
                tokio::time::sleep(wait).await;
            }
        }
    }
    write_messages(state).await?;
    pictures.fetch_stickers(state).await?;
    store.count_copied_emoji().await
}

/// Has every message that is waiting looked at, so that it is known which emoji stand where. An
/// emoji of the server that came before that would not get its reactions back.
pub(super) async fn look_at_messages(state: &AppState) -> anyhow::Result<()> {
    while state.store.walk_copied_messages().await? {
        tokio::time::sleep(BETWEEN_STEPS).await;
    }
    write_messages(state).await
}

async fn write_messages(state: &AppState) -> anyhow::Result<()> {
    let (store, hub) = (&state.store, &state.hub);
    while let Some(mended) = store.mend_copied_messages(MESSAGES_AT_ONCE).await? {
        if mended.edited.is_empty() && mended.reacted.is_empty() {
            tokio::time::sleep(BETWEEN_STEPS).await;
            continue;
        }
        hub.wait_for_publish_headroom().await;
        tell(state, &mended.edited).await?;
        for place in mended.reacted {
            if publish_reactions(state, place, None).await.is_err() {
                tracing::warn!("reactions that came back were not told of");
            }
        }
        tokio::time::sleep(BETWEEN_NEWS).await;
    }
    Ok(())
}

/// Tells open apps of messages that changed, but for those in threads: an app does not list them,
/// and one that hears of a channel it does not know asks for all of them again. Whoever opens the
/// thread reads it anew.
async fn tell(state: &AppState, changed: &[DetachedForward]) -> anyhow::Result<()> {
    let changed = state.store.outside_threads(changed).await?;
    publish_detached(&state.store, &state.hub, &changed).await;
    Ok(())
}

/// Discord's file store, asked without a bot.
pub(super) struct Pictures<'a> {
    files: Files,
    config: &'a slimm_discord_reader::Config,
}

/// A picture that was asked for.
enum Picture {
    Here(Vec<u8>, &'static str),
    /// There is none, or none that may be shown.
    None,
    Unreachable,
    Refused(Duration),
}

impl<'a> Pictures<'a> {
    pub(super) fn new(state: &'a AppState) -> anyhow::Result<Self> {
        let config = &state.discord_imports.0.config;
        Ok(Self {
            files: Files::new(&config.file_origins)?,
            config,
        })
    }

    /// Settles all of `wanted`, unless the file store asks to be left alone; for how long is
    /// returned then.
    async fn fetch(
        &self,
        state: &AppState,
        wanted: Vec<CopiedEmojiRow>,
    ) -> anyhow::Result<Option<Duration>> {
        let mut pictures = futures_util::stream::iter(wanted)
            .map(|emoji| async move { (self.of_emoji(&emoji).await, emoji) })
            .buffer_unordered(PICTURES_AT_ONCE);
        let mut unreachable = 0;
        while let Some((picture, emoji)) = pictures.next().await {
            unreachable = match picture {
                Picture::Unreachable => unreachable + 1,
                _ => 0,
            };
            match picture {
                Picture::Refused(wait) => return Ok(Some(wait)),
                Picture::None => {
                    state
                        .store
                        .settle_copied_emoji(&emoji, Fetched::Gone)
                        .await?
                }
                Picture::Unreachable => {
                    state
                        .store
                        .settle_copied_emoji(&emoji, Fetched::Later)
                        .await?;
                }
                Picture::Here(bytes, kind) => {
                    let name = format!("{}.img", emoji.name);
                    let kept = keep(state, (bytes, kind, &name), async |file| {
                        let file = Fetched::Kept(file);
                        state.store.settle_copied_emoji(&emoji, file).await
                    });
                    if kept.await?.is_none() {
                        return Ok(Some(LOOK_EVERY));
                    }
                }
            }
            if unreachable == AWAY {
                return Ok(Some(LOOK_EVERY));
            }
        }
        Ok(None)
    }

    async fn of_emoji(&self, emoji: &CopiedEmojiRow) -> Picture {
        let id = emoji.snowflake();
        // Only WebP moves whatever was uploaded; one that is said to move and does not is a still.
        let ends: &[&str] = match emoji.animated {
            true => &["webp?animated=true", "gif", "png"],
            false => &["png"],
        };
        let mut is_away = false;
        for end in ends {
            // One that moves is not made a still by a short fault.
            if is_away && *end == "png" && !emoji.is_stubborn() {
                break;
            }
            match self.picture(&format!("emojis/{id}.{end}")).await {
                Picture::None => {}
                Picture::Unreachable => is_away = true,
                other => return other,
            }
        }
        match is_away {
            true => Picture::Unreachable,
            false => Picture::None,
        }
    }

    /// Gif stickers were asked for in the wrong place once, and their messages say that they are
    /// lost.
    async fn fetch_stickers(&self, state: &AppState) -> anyhow::Result<()> {
        let store = &state.store;
        let (mut after, mut unreachable) = (0, 0);
        let mut mended = BTreeSet::new();
        while let Some(sticker) = store.lost_gif_sticker(after).await? {
            after = sticker.id;
            match self.picture(&sticker.address).await {
                Picture::Refused(_) => break,
                Picture::Unreachable => {
                    store.lose_gif_sticker(&sticker, false).await?;
                    unreachable += 1;
                    if unreachable == AWAY {
                        break;
                    }
                }
                Picture::None => store.lose_gif_sticker(&sticker, true).await?,
                Picture::Here(bytes, kind) => {
                    if !hang(state, &sticker, (bytes, kind)).await? {
                        break;
                    }
                    mended.insert(sticker.guild_id);
                }
            }
            tokio::time::sleep(BETWEEN_STEPS).await;
        }
        for guild in mended {
            super::report::count_lost_files_anew(store, guild).await?;
        }
        Ok(())
    }

    async fn picture(&self, path: &str) -> Picture {
        let whole = tokio::time::timeout(ONE_PICTURE, self.read(path)).await;
        let bytes = match whole {
            Ok(Ok(Some(bytes))) => bytes,
            // Asked for as a kind it does not have, it is refused.
            Ok(Ok(None) | Err(ReadError::NotFound | ReadError::Refused { .. })) => {
                return Picture::None;
            }
            Ok(Err(ReadError::Busy(wait))) => return Picture::Refused(wait),
            Ok(Err(_)) | Err(_) => return Picture::Unreachable,
        };
        match media::check_image(&bytes, Motion::AnimatedAllowed, MAX_EMOJI_SIDE) {
            Ok(header) => Picture::Here(bytes, header.content_type),
            Err(_) => Picture::None,
        }
    }

    /// `None` for one that is too large.
    pub(super) async fn read(&self, path: &str) -> Result<Option<Vec<u8>>, ReadError> {
        let mut stream = self.files.open(&self.config.picture(path)).await?;
        let mut bytes = Vec::new();
        while let Some(part) = stream.bytes.next().await {
            bytes.extend(part.map_err(|err| ReadError::Unavailable(err.to_string()))?);
            if bytes.len() as u64 > MAX_IMAGE_BYTES {
                return Ok(None);
            }
        }
        Ok(Some(bytes))
    }
}

/// Stores a file, and has `written` write its row while nobody takes the file for unused. `None`
/// when there is no room for it.
pub(super) async fn keep<T>(
    state: &AppState,
    (bytes, content_type, filename): (Vec<u8>, &'static str, &str),
    written: impl AsyncFnOnce(StoredFile) -> anyhow::Result<T>,
) -> anyhow::Result<Option<T>> {
    let size = bytes.len() as i64;
    let Ok(_room) = reserve_room(state, Incoming::unwritten(size), None).await else {
        return Ok(None);
    };
    let sha256 = Sha256::digest(&bytes).to_vec();
    let _placing = state.media.blob_guard().await;
    let hex = media::to_hex(&sha256);
    state.media.write_attachment(&hex, bytes).await?;
    let file = StoredFile {
        sha256: sha256.clone(),
        size,
        content_type: content_type.to_owned(),
        filename: filename.to_owned(),
        full_size: 0,
        small_sha256: None,
        is_seen: false,
    };
    let kept = written(file).await?;
    // An emoji stays as Discord had it, on the messages that carry it as a sticker too.
    let store = &state.store;
    store.note_looked_at(&sha256, PICTURE_STEP).await?;
    Ok(Some(kept))
}

async fn hang(
    state: &AppState,
    sticker: &GifSticker,
    (bytes, kind): (Vec<u8>, &'static str),
) -> anyhow::Result<bool> {
    let store = &state.store;
    let kept = keep(state, (bytes, kind, &sticker.filename), async |file| {
        store.find_gif_sticker(sticker, file).await
    });
    if kept.await?.is_none() {
        return Ok(false);
    }
    if let Some(edited) = store.tell_gif_sticker(sticker).await? {
        state.hub.wait_for_publish_headroom().await;
        tell(state, &[edited]).await?;
    }
    Ok(true)
}
