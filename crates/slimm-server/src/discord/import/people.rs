// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Members with their roles and nicknames, bans, and the pictures of both people and emoji.

use futures_util::{StreamExt, TryStreamExt};
use serde_json::Value;
use sha2::{Digest, Sha256};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound::Person;
use slimm_discord::inbound_space::{Emoji, Guild, Member};
use slimm_discord_reader::ReadError;
use slimm_slack_reader::{NOT_STATED, WORKSPACE};

use super::book::KnownEmoji;
use super::files::no_room;
use super::job::{Job, Stop};
use super::map::person_row;
use crate::emoji::{AddError, MAX_IMAGE_BYTES, validate_image};
use crate::http::storage_room::{Incoming, reserve_room};
use crate::hub::{Event, Renumbered};
use crate::ids::UserId;
use crate::store::discord_import::{Origin, PersonRow, StoredFile, imported_name};
use crate::store::now_ms;

const LIST_PAGE: usize = 1000;
/// Pictures fetched at once; the file store has no limit of its own.
pub(super) const AT_ONCE: usize = 8;
const PICTURE_MAX: u64 = 8 * 1024 * 1024;

/// Loads who is known already, then reads members and bans.
pub(super) async fn copy(job: &Job) -> Result<(), Stop> {
    refresh_book(job).await?;
    let mut after = 0;
    loop {
        let page = match job.patiently(|| job.source.members(after)).await {
            Ok(page) => page,
            Err(ReadError::Forbidden | ReadError::Refused { .. }) => {
                job.note(
                    "not_read",
                    "members",
                    "the bot needs the Server Members switch in the developer portal",
                )
                .await?;
                break;
            }
            Err(err) => return Err(err.into()),
        };
        let members: Vec<Member> = page.iter().filter_map(Member::read).collect();
        after = members.iter().map(|m| m.person.id.0).max().unwrap_or(after);
        save(
            job,
            members
                .into_iter()
                .map(|m| member_row(job.origin, m))
                .collect(),
        )
        .await?;
        if page.len() < LIST_PAGE {
            break;
        }
    }
    bans(job).await?;
    refresh_book(job).await?;
    if job.state.store.number_linked_people(&job.key).await? > 0 {
        job.state.discord_renumbered(Renumbered::Person);
    }
    Ok(())
}

async fn bans(job: &Job) -> Result<(), Stop> {
    let mut after = 0;
    let mut count = 0;
    loop {
        let page = match job.patiently(|| job.source.bans(after)).await {
            Ok(page) => page,
            Err(ReadError::Forbidden) => {
                job.note("not_read", "bans", "the bot may not see them")
                    .await?;
                return Ok(());
            }
            Err(err) => return Err(err.into()),
        };
        let rows: Vec<PersonRow> = page.iter().filter_map(|b| ban_row(job.origin, b)).collect();
        after = rows.iter().map(|row| row.snowflake).max().unwrap_or(after);
        count += rows.len();
        save(job, rows).await?;
        if page.len() < LIST_PAGE {
            break;
        }
    }
    if count > 0 {
        job.note(
            "bans",
            "bans",
            &format!("{count} banned people cannot claim their account here"),
        )
        .await?;
    }
    Ok(())
}

fn ban_row(origin: Origin, value: &Value) -> Option<PersonRow> {
    let person = Person::read(&value["user"])?;
    let reason = value["reason"].as_str().unwrap_or("").to_owned();
    Some(PersonRow {
        banned: Some(reason),
        ..person_row(origin, &person)
    })
}

fn member_row(origin: Origin, mut member: Member) -> PersonRow {
    // What is empty is not kept, and so a missing one says that the export did not say.
    let stated = member.keep.remove(WORKSPACE);
    let stated = stated
        .and_then(|number| number.as_u64())
        .unwrap_or(NOT_STATED);
    let row = person_row(origin, &member.person);
    PersonRow {
        display_name: member.nick.clone().unwrap_or(row.display_name.clone()),
        workspace: (origin == Origin::Slack).then_some(stated),
        nickname: member.nick,
        joined_at: member.joined_ms,
        roles: Some(member.roles.iter().map(|role| role.0).collect()),
        keep: (!member.keep.is_empty()).then(|| Value::Object(member.keep).to_string()),
        ..row
    }
}

async fn save(job: &Job, rows: Vec<PersonRow>) -> anyhow::Result<()> {
    let rows: Vec<_> = {
        let book = job.book.read().expect("nothing panics under this lock");
        rows.into_iter()
            .filter(|row| !book.is_blocked(Snowflake(row.snowflake)))
            .collect()
    };
    for part in rows.chunks(100) {
        let _turn = job.writing.lock().await;
        let saved = job
            .state
            .store
            .save_imported_people(job.server(), part)
            .await?;
        let mut book = job.book.write().expect("nothing panics under this lock");
        for (id, account) in saved {
            book.accounts.insert(id, account);
            if let Some(row) = part.iter().find(|row| row.snowflake == id.0) {
                book.people.insert(id, row.display_name.clone());
            }
        }
    }
    Ok(())
}

/// Everything the text and authors of a message are looked up in.
pub(super) async fn refresh_book(job: &Job) -> anyhow::Result<()> {
    let store = &job.state.store;
    let known = store.discord_people_names().await?;
    let accounts = store.imported_people_by_id().await?;
    let blocked = store.blocked_people().await?;
    let mut emoji = store.discord_emoji(None).await?;
    if job.origin == Origin::Slack {
        // An export has no pictures of a workspace's emoji, so one of the same name here is used.
        let own = store.list_custom_emoji().await?.into_iter();
        emoji.extend(own.filter_map(|one| {
            let id = uuid::Uuid::parse_str(&one.id).ok()?;
            Some((slimm_slack_reader::own_emoji(&one.name), id, one.name))
        }));
    }
    let mut book = job.book.write().expect("nothing panics under this lock");
    book.accounts = accounts;
    book.blocked = blocked;
    for (id, name, member) in known {
        if let Some(member) = member {
            book.members.insert(id, member);
        }
        book.people.insert(id, name);
    }
    for (id, emoji, name) in emoji {
        book.emoji.insert(id, KnownEmoji { id: emoji, name });
    }
    Ok(())
}

/// Hears of people who asked to be left out while the copy runs.
pub(super) async fn refresh_blocked(job: &Job) -> anyhow::Result<()> {
    let blocked = job.state.store.blocked_people().await?;
    let mut book = job.book.write().expect("nothing panics under this lock");
    book.blocked = blocked;
    Ok(())
}

/// The server's own emoji, before the messages that react with them.
pub(super) async fn emoji(job: &Job) -> Result<(), Stop> {
    let raw = job.patiently(|| job.source.guild()).await?;
    let Some(guild) = Guild::read(&raw) else {
        return Ok(());
    };
    let mut missing: Vec<Emoji> = {
        let book = job.book.read().expect("nothing panics under this lock");
        guild
            .emoji
            .into_iter()
            .filter(|e| !book.emoji.contains_key(&e.id))
            .collect()
    };
    // Fetched together but placed by age, so that the same one always gets the number.
    missing.sort_by_key(|emoji| emoji.id);
    let mut pictures = futures_util::stream::iter(missing)
        .map(|emoji| async move {
            let end = if emoji.animated { "gif" } else { "png" };
            let path = format!("emojis/{}.{end}", emoji.id);
            (picture(job, &path, MAX_IMAGE_BYTES).await, emoji)
        })
        .buffered(AT_ONCE);
    let mut added = false;
    while let Some((fetched, emoji)) = pictures.next().await {
        let left_out = match fetched? {
            Ok(bytes) => place_emoji(job, &emoji, bytes).await?,
            Err(why) => Some(why),
        };
        match left_out {
            Some(why) => job.note("emoji_left_out", &emoji.name, &why).await?,
            None => added = true,
        }
    }
    if added {
        job.state.hub.emoji_changed(true);
    }
    refresh_book(job).await?;
    Ok(())
}

const AT_LIMIT: &str = "the Space is at its custom emoji limit";

/// `None` when it is here now, else why it is not.
async fn place_emoji(job: &Job, emoji: &Emoji, bytes: Vec<u8>) -> Result<Option<String>, Stop> {
    if job.state.store.custom_emoji_room().await? == Some(0) {
        return Ok(Some(AT_LIMIT.to_owned()));
    }
    let sha256 = Sha256::digest(&bytes).to_vec();
    // Two names that differ in case alone, or one the Space has already, get a number.
    for n in 1..100 {
        let name = if n == 1 {
            emoji.name.clone()
        } else {
            format!("{}_{n}", emoji.name)
        };
        let image = match validate_image(&name, bytes.clone()) {
            Ok(image) => image,
            Err(AddError::BuiltinName) => continue,
            Err(err) => return Ok(Some(format!("it cannot be an emoji here: {err:?}"))),
        };
        let file = StoredFile {
            sha256: &sha256,
            size: bytes.len() as i64,
            content_type: image.content_type,
            filename: &format!("{}.img", image.name),
        };
        let size = Incoming::unwritten(bytes.len() as i64);
        let Ok(_room) = reserve_room(&job.state, size, None).await else {
            return Err(no_room());
        };
        let placing = job.state.media.blob_guard().await;
        job.state
            .media
            .write_attachment(&crate::media::to_hex(&sha256), image.bytes)
            .await
            .map_err(anyhow::Error::from)?;
        let id = emoji.id.imported_uuid(Kind::Emoji, &job.key);
        let placed = job
            .state
            .store
            .place_discord_emoji((job.guild, emoji.id), id, &image.name, &file)
            .await?;
        drop(placing);
        if placed {
            if image.name != emoji.name.to_ascii_lowercase() {
                job.note("emoji_renamed", &emoji.name, &image.name).await?;
            }
            return Ok(None);
        }
        // The last place may have gone while this one was being written.
        if job.state.store.custom_emoji_room().await? == Some(0) {
            return Ok(Some(AT_LIMIT.to_owned()));
        }
    }
    Ok(Some("every name for it is taken".to_owned()))
}

/// A small picture whole, or why there is none.
async fn picture(job: &Job, path: &str, most: u64) -> Result<Result<Vec<u8>, String>, Stop> {
    let stream = match job.patiently(|| job.source.picture(path.to_owned())).await {
        Ok(stream) => stream,
        Err(err @ (ReadError::Ended(_) | ReadError::Token)) => return Err(err.into()),
        Err(err) => return Ok(Err(err.to_string())),
    };
    let mut bytes = Vec::new();
    let mut parts = stream.bytes;
    while let Some(part) = parts.next().await {
        match part {
            Ok(part) => bytes.extend(part),
            Err(err) => return Ok(Err(err.to_string())),
        }
        if bytes.len() as u64 > most {
            return Ok(Err("the picture is too large".to_owned()));
        }
    }
    Ok(Ok(bytes))
}

/// Name and picture of the Space, for an admin who wants the server's own.
pub(super) async fn identity(job: &Job) -> Result<(), Stop> {
    let raw = job.patiently(|| job.source.guild()).await?;
    let Some(guild) = Guild::read(&raw) else {
        return Ok(());
    };
    let store = &job.state.store;
    let name: String = guild
        .name
        .trim()
        .chars()
        .take(crate::limits::MAX_NAME_CHARS)
        .collect();
    if !name.is_empty() {
        store.set_deployment_name(&name).await?;
    }
    if let Some(icon) = &guild.icon {
        match picture(
            job,
            &format!("icons/{}/{icon}.png?size=512", guild.id),
            PICTURE_MAX,
        )
        .await?
        {
            Ok(bytes) => {
                match crate::media::fit_profile_image(bytes, crate::media::AVATAR_SIDE).await {
                    Ok(fitted) => {
                        let _guard = job.state.media.profile_guard().await;
                        job.state
                            .media
                            .write_space_icon(fitted)
                            .await
                            .map_err(anyhow::Error::from)?;
                        store.set_space_icon(Some(now_ms())).await?;
                    }
                    Err(_) => {
                        job.note(
                            "picture",
                            "server",
                            "the icon is no picture this server can read",
                        )
                        .await?
                    }
                }
            }
            Err(why) => job.note("picture", "server", &why).await?,
        }
    }
    job.state.hub.publish(Event::SpaceSettingsChanged);
    Ok(())
}

/// Pictures of everybody who wrote or is a member, last of all.
pub(super) async fn avatars(job: &Job) -> Result<(), Stop> {
    let mut after = None;
    loop {
        let people = job
            .state
            .store
            .imported_people_without_picture(after, 200)
            .await?;
        let Some(last) = people.last() else {
            return Ok(());
        };
        after = Some(last.0);
        futures_util::stream::iter(people)
            .map(|(user, id, avatar)| avatar_of(job, user, id, avatar))
            .buffer_unordered(AT_ONCE)
            .try_collect::<()>()
            .await?;
    }
}

/// A profile picture in the size they have here; `None` when there is none to be had.
pub(super) async fn fitted(job: &Job, path: &str) -> Result<Option<Vec<u8>>, Stop> {
    let Ok(bytes) = picture(job, path, PICTURE_MAX).await? else {
        return Ok(None);
    };
    let fitted = crate::media::fit_profile_image(bytes, crate::media::AVATAR_SIDE).await;
    Ok(fitted.ok())
}

async fn avatar_of(job: &Job, user: UserId, id: Snowflake, avatar: String) -> Result<(), Stop> {
    let path = format!("avatars/{id}/{avatar}.png?size=256");
    let Some(fitted) = fitted(job, &path).await? else {
        return Ok(job
            .tally("avatars", "avatars", "pictures that could not be fetched")
            .await?);
    };
    let guard = job.state.media.profile_guard().await;
    job.state
        .media
        .write_avatar(&user.to_string(), fitted)
        .await
        .map_err(anyhow::Error::from)?;
    drop(guard);
    job.state
        .store
        .imported_picture_stored(user, &avatar)
        .await?;
    Ok(())
}

/// Somebody known by a number alone, until a message or list names them.
pub(super) fn unnamed(origin: Origin, id: Snowflake) -> PersonRow {
    PersonRow {
        origin,
        snowflake: id.0,
        username: imported_name(origin, &id.to_string(), None),
        display_name: format!("{} user", origin.name()),
        ..PersonRow::default()
    }
}
