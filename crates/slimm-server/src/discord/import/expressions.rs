// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The emoji, stickers and sounds of a copied Discord server, as emoji and sounds of the Space.
//! Discord's public file store hands them out by number and asks for no bot, so what a copy did
//! not get, or an older one never asked for, comes later by itself, each once.

use std::time::Duration;

use futures_util::StreamExt;
use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound;
use slimm_discord_reader::ReadError;

use super::emoji::{
    AWAY, LONGEST_REST, ONE_PICTURE, PICTURES_AT_ONCE, Pictures, keep, look_at_messages,
};
use super::files::no_room;
use super::job::{Job, Stop};
use super::patience::WaitingFor;
use super::people::refresh_book;
use crate::http::reaction_key;
use crate::media::{self, MAX_EMOJI_SIDE, Motion};
use crate::soundboard::{MAX_CLIP_BYTES, MAX_COPIED_CLIP_MS, duration};
use crate::state::AppState;
use crate::store::discord_import::{Expression, NOT_YET, NewEmoji, NewSound, Wanted, When};

/// How often a copy asks in all for what did not come; then the hourly look goes on.
const ROUNDS: u32 = 4;
/// Before the second round, and so much more before each other one.
const FIRST_WAIT: Duration = Duration::from_millis(300);
/// Asked to come back at once, it still has an end.
const SHORTEST_REST: Duration = Duration::from_secs(1);
/// Discord's number for a sticker that is a Lottie drawing, and for one that is a gif.
const LOTTIE: u64 = 3;
const GIF: u64 = 4;

const GONE: &str = "Discord does not have it any more";
const REFUSED: &str = "Discord does not provide its picture";
const TOO_LARGE: &str = "its file is too large";
const NO_PICTURE: &str = "its picture cannot be shown here";
const A_DRAWING: &str = "it is a Lottie animation, which cannot become an emoji";
const NO_SOUND: &str = "its file cannot be played here";
const TOO_LONG: &str = "it is longer than a sound may be here";

/// What came, and why the rest did not.
#[derive(Default)]
struct Brought {
    has_new_emoji: bool,
    pause: Option<Pause>,
}

enum Pause {
    /// Some, or the file store as a whole, could not be reached.
    Away,
    /// It wants to be left alone for so long.
    Rest(Duration),
    NoRoom,
}

enum Got {
    File(File),
    /// Asking again would change nothing.
    Never(&'static str),
    Gone,
    Later,
    Rest(Duration),
}

struct File {
    bytes: Vec<u8>,
    content_type: &'static str,
    form: Form,
}

enum Form {
    Picture { is_moving: bool },
    Sound { duration_ms: i64 },
}

/// Brings what is not here yet of the server that `job` copies.
pub(super) async fn of_a_copy(job: &Job) -> Result<(), Stop> {
    match bring_patiently(job).await? {
        Some(Pause::NoRoom) => Err(no_room()),
        _ => Ok(()),
    }
}

/// The same for what did not come at first. Files may have taken the room by now, which is no
/// reason to stop: the hourly look goes on.
pub(super) async fn once_more(job: &Job) -> Result<(), Stop> {
    bring_patiently(job).await?;
    Ok(())
}

/// What cannot be fetched holds up nothing for long; why it was left is returned.
async fn bring_patiently(job: &Job) -> anyhow::Result<Option<Pause>> {
    look_at_messages(&job.state).await?;
    let mut has_new_emoji = false;
    let mut rested = Duration::ZERO;
    let mut round = 1;
    let left = loop {
        let brought = bring(&job.state, (job.guild, &job.key), When::Now).await?;
        has_new_emoji |= brought.has_new_emoji;
        let (why, wait) = match brought.pause {
            Some(Pause::Rest(wait)) if rested + wait <= LONGEST_REST => {
                let wait = wait.max(SHORTEST_REST);
                rested += wait;
                (WaitingFor::Busy, wait)
            }
            Some(Pause::Away) if round < ROUNDS => {
                round += 1;
                (WaitingFor::Away, FIRST_WAIT * round)
            }
            left => break left,
        };
        let _waiting = job.patience.wait(why);
        tokio::time::sleep(wait).await;
    };
    if has_new_emoji {
        job.state.hub.emoji_changed(true);
    }
    refresh_book(job).await?;
    Ok(left)
}

/// [`mend`] for the hourly look, which goes on with whatever is left.
pub(super) async fn mend_quietly(state: &AppState) {
    if let Err(err) = mend(state).await {
        tracing::error!(error = %err, "emoji and sounds of a copied server were not all fetched; the next look goes on");
    }
}

/// Brings what is due of every server that was copied, and has the messages that had an emoji under
/// another name say so. Any end in the middle leaves the rest for the next time.
pub async fn mend(state: &AppState) -> anyhow::Result<()> {
    let _one_at_a_time = state.discord_imports.0.mending.lock().await;
    look_at_messages(state).await?;
    bring_what_is_due(state).await?;
    look_at_messages(state).await?;
    state.store.count_copied_emoji().await
}

async fn bring_what_is_due(state: &AppState) -> anyhow::Result<()> {
    let key = state.store.discord_key().await?;
    let mut rested = Duration::ZERO;
    for guild in state.store.guilds_with_expressions().await? {
        loop {
            let brought = bring(state, (guild, &key), When::Due).await?;
            if brought.has_new_emoji {
                state.hub.emoji_changed(true);
            }
            match brought.pause {
                Some(Pause::Rest(wait)) if rested + wait <= LONGEST_REST => {
                    let wait = wait.max(SHORTEST_REST);
                    rested += wait;
                    tokio::time::sleep(wait).await;
                }
                Some(Pause::NoRoom | Pause::Rest(_)) => return Ok(()),
                Some(Pause::Away) | None => break,
            }
        }
    }
    Ok(())
}

async fn bring(
    state: &AppState,
    (guild, key): (Snowflake, &[u8; 32]),
    when: When,
) -> anyhow::Result<Brought> {
    let store = &state.store;
    let pictures = Pictures::new(state)?;
    let mut brought = Brought::default();
    for kind in Expression::ALL {
        let wanted = store.wanted_expressions(guild, kind, when).await?;
        // Fetched together but placed by age, so that the same one always gets the number.
        let mut files = futures_util::stream::iter(wanted)
            .map(|wanted| async { (fetch(&pictures, &wanted).await, wanted) })
            .buffered(PICTURES_AT_ONCE);
        let mut away = 0;
        while let Some((got, wanted)) = files.next().await {
            away = if matches!(got, Got::Later) {
                away + 1
            } else {
                0
            };
            match got {
                Got::File(file) => match place(state, key, &wanted, file).await? {
                    Some(is_new) => brought.has_new_emoji |= is_new && kind != Expression::Sound,
                    None => {
                        brought.pause = Some(Pause::NoRoom);
                        return Ok(brought);
                    }
                },
                Got::Never(why) => store.miss_expression(&wanted, (why, true)).await?,
                // An address can be refused for a while with the same answer.
                Got::Gone => store.miss_expression(&wanted, (GONE, false)).await?,
                Got::Later => {
                    store.miss_expression(&wanted, (NOT_YET, false)).await?;
                    brought.pause = Some(Pause::Away);
                }
                Got::Rest(wait) => {
                    brought.pause = Some(Pause::Rest(wait));
                    return Ok(brought);
                }
            }
            // The other lists are asked for all the same: one can fail while the next does not.
            if away == AWAY {
                break;
            }
        }
    }
    Ok(brought)
}

/// Whether Discord says that it moves, which not every form of it does.
fn moves(wanted: &Wanted) -> bool {
    match wanted.kind {
        Expression::Emoji => wanted.raw["animated"].as_bool() == Some(true),
        Expression::Sticker => wanted.raw["format_type"].as_u64() == Some(GIF),
        Expression::Sound => false,
    }
}

/// Where the file store has it, the best first. Only WebP moves whatever was uploaded, and a size
/// makes a picture smaller that is too large as it is.
fn addresses(wanted: &Wanted) -> Vec<String> {
    let id = wanted.id;
    let ends: &[&str] = match wanted.kind {
        Expression::Sound => return vec![format!("soundboard-sounds/{id}")],
        Expression::Sticker if moves(wanted) => {
            return vec![format!("stickers/{id}.gif"), format!("stickers/{id}.png")];
        }
        Expression::Sticker => return vec![format!("stickers/{id}.png")],
        Expression::Emoji if moves(wanted) => &[
            "webp?animated=true",
            "gif",
            "webp?size=128&animated=true",
            "png",
            "png?size=128",
        ],
        Expression::Emoji => &["png", "webp", "png?size=128"],
    };
    ends.iter()
        .map(|end| format!("emojis/{id}.{end}"))
        .collect()
}

async fn fetch(files: &Pictures<'_>, wanted: &Wanted) -> Got {
    let is_drawing = wanted.raw["format_type"].as_u64() == Some(LOTTIE);
    if wanted.kind == Expression::Sticker && is_drawing {
        return Got::Never(A_DRAWING);
    }
    let (mut why, mut is_away) = (None, false);
    for path in addresses(wanted) {
        // One that moves is not made a still by a short fault.
        if is_away && moves(wanted) && path.contains(".png") && !wanted.is_stubborn() {
            break;
        }
        let whole = tokio::time::timeout(ONE_PICTURE, files.read(&path)).await;
        let problem = match whole {
            Ok(Ok(Some(bytes))) => match checked(wanted.kind, bytes) {
                Ok(file) => return Got::File(file),
                Err(why) => why,
            },
            Ok(Ok(None)) => TOO_LARGE,
            Ok(Err(ReadError::Refused { .. })) => REFUSED,
            Ok(Err(ReadError::NotFound)) => continue,
            Ok(Err(ReadError::Busy(wait))) => return Got::Rest(wait),
            Ok(Err(_)) | Err(_) => {
                is_away = true;
                continue;
            }
        };
        // Being refused in one form says less than what is wrong with another.
        why = why.filter(|before| *before != REFUSED).or(Some(problem));
    }
    if is_away {
        return Got::Later;
    }
    why.map_or(Got::Gone, Got::Never)
}

fn checked(kind: Expression, bytes: Vec<u8>) -> Result<File, &'static str> {
    let (content_type, form) = match kind {
        Expression::Sound => {
            if bytes.len() as u64 > MAX_CLIP_BYTES {
                return Err(TOO_LARGE);
            }
            let kinds = ["audio/mpeg", "audio/ogg", "audio/wav"];
            let content_type = media::sniff_content_type(&bytes).filter(|t| kinds.contains(t));
            let content_type = content_type.ok_or(NO_SOUND)?;
            let duration_ms = duration::of(&bytes, content_type).ok_or(NO_SOUND)?;
            if duration_ms > MAX_COPIED_CLIP_MS {
                return Err(TOO_LONG);
            }
            (content_type, Form::Sound { duration_ms })
        }
        Expression::Emoji | Expression::Sticker => {
            let header = media::check_image(&bytes, Motion::AnimatedAllowed, MAX_EMOJI_SIDE);
            let header = header.map_err(|_| NO_PICTURE)?;
            let is_moving = header.animated;
            (header.content_type, Form::Picture { is_moving })
        }
    };
    Ok(File {
        bytes,
        content_type,
        form,
    })
}

/// Whether it is new here; `None` when this server has no room for its file.
async fn place(
    state: &AppState,
    key: &[u8; 32],
    wanted: &Wanted,
    file: File,
) -> anyhow::Result<Option<bool>> {
    let store = &state.store;
    let (guild, number, name) = (wanted.guild, wanted.id, wanted.name());
    let end = match file.form {
        Form::Picture { .. } => "img",
        Form::Sound { .. } => "clip",
    };
    let filename = format!("{name}.{end}");
    let stored = (file.bytes, file.content_type, filename.as_str());
    let kept = keep(state, stored, async |stored| match file.form {
        Form::Picture { is_moving } => {
            let new = NewEmoji {
                guild,
                kind: Some(wanted.kind),
                number,
                id: number.imported_uuid(Kind::Emoji, key),
                name,
                file: &stored,
                is_moving,
            };
            store.place_copied_emoji(&new).await
        }
        Form::Sound { duration_ms } => {
            let standard = wanted.raw["emoji_name"].as_str().and_then(reaction_key);
            let new = NewSound {
                guild,
                number,
                id: number.imported_uuid(Kind::Sound, key),
                name,
                file: &stored,
                duration_ms,
                volume: volume(&wanted.raw),
                custom_emoji: inbound::id(&wanted.raw["emoji_id"]),
                emoji: standard.as_deref(),
            };
            store.place_copied_sound(&new).await
        }
    });
    Ok(kept.await?.map(|name| name.is_some()))
}

fn volume(raw: &Value) -> f64 {
    raw["volume"].as_f64().unwrap_or(1.0).clamp(0.0, 1.0)
}
