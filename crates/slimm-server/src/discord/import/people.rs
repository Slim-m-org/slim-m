// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Members with their roles and nicknames, bans, and the pictures of both people and emoji.

use std::time::Duration;

use futures_util::StreamExt;
use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound::Person;
use slimm_discord::inbound_space::{Emoji, Guild, Member};
use slimm_discord_reader::{FileStream, ReadError};
use slimm_slack_reader::{NOT_STATED, WORKSPACE};

use super::book::KnownEmoji;
use super::emoji::keep;
use super::expressions;
use super::files::no_room;
use super::job::{Job, Stop};
use super::map::person_row;
use super::pictures::{Look, Picture, fitted};
use super::structure::keep_list;
use crate::arrange::Arrange as _;
use crate::emoji::MAX_IMAGE_BYTES;
use crate::hub::{Event, Renumbered};
use crate::ids::UserId;
use crate::media::{MAX_EMOJI_SIDE, Motion, check_image};
use crate::store::discord_import::{NewEmoji, Origin, PersonRow, imported_name};
use crate::store::now_ms;

const LIST_PAGE: usize = 1000;
/// Pictures fetched at once; the file store has no limit of its own.
pub(super) const AT_ONCE: usize = 8;
pub(super) const PICTURE_MAX: u64 = 8 * 1024 * 1024;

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

pub(super) fn ban_row(origin: Origin, value: &Value) -> Option<PersonRow> {
    let person = Person::read(&value["user"])?;
    let reason = value["reason"].as_str().unwrap_or("").to_owned();
    Some(PersonRow {
        banned: Some(reason),
        ..person_row(origin, &person)
    })
}

pub(super) fn member_row(origin: Origin, mut member: Member) -> PersonRow {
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

pub(super) async fn save(job: &Job, rows: Vec<PersonRow>) -> anyhow::Result<()> {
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
    let elsewhere = store.copied_emoji_rows().await?.into_iter();
    let mut book = job.book.write().expect("nothing panics under this lock");
    book.emoji_elsewhere = elsewhere.map(|one| (one.snowflake(), one)).collect();
    book.accounts = accounts;
    book.blocked = blocked;
    // Somebody may have unlinked their account.
    book.members.clear();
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

/// The server's own emoji, before the messages that react with them. Stickers and sounds come with
/// them, since the files of messages may take all the room there is.
pub(super) async fn emoji(job: &Job) -> Result<(), Stop> {
    if job.source.is_live() {
        let store = &job.state.store;
        store.want_expressions_again(job.guild).await?;
        keep_list(job, "soundboard-sounds").await?;
        return expressions::of_a_copy(job).await;
    }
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
    missing.arrange_by_key(|emoji| emoji.id);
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

/// `None` when it is here now, else why it is not.
async fn place_emoji(job: &Job, emoji: &Emoji, bytes: Vec<u8>) -> Result<Option<String>, Stop> {
    let header = match check_image(&bytes, Motion::AnimatedAllowed, MAX_EMOJI_SIDE) {
        Ok(header) => header,
        Err(err) => return Ok(Some(format!("it cannot be an emoji here: {err:?}"))),
    };
    let name = format!("{}.img", emoji.name);
    let kept = keep(
        &job.state,
        (bytes, header.content_type, &name),
        async |file| {
            let new = NewEmoji {
                guild: job.guild,
                kind: None,
                number: emoji.id,
                id: emoji.id.imported_uuid(Kind::Emoji, &job.key),
                name: &emoji.name,
                file: &file,
                is_moving: header.animated,
            };
            job.state.store.place_copied_emoji(&new).await
        },
    );
    let placed = kept.await?.ok_or_else(no_room)?;
    if let Some(name) = placed.filter(|name| *name != emoji.name.to_ascii_lowercase()) {
        job.note("emoji_renamed", &emoji.name, &name).await?;
    }
    Ok(None)
}

/// A small picture whole, or why there is none.
pub(super) async fn picture(
    job: &Job,
    path: &str,
    most: u64,
) -> Result<Result<Vec<u8>, String>, Stop> {
    let answer = job.patiently(|| job.source.picture(path.to_owned())).await;
    whole(answer, most).await
}

pub(super) async fn whole(
    answer: Result<FileStream, ReadError>,
    most: u64,
) -> Result<Result<Vec<u8>, String>, Stop> {
    let stream = match answer {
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
    super::banner::copy(job, &guild).await?;
    job.state.hub.publish(Event::SpaceSettingsChanged);
    Ok(())
}

/// Pictures of everybody who wrote or is a member. When Discord refuses, for how long it does.
pub(super) async fn avatars(job: &Job, look: &mut Look) -> Result<Option<Duration>, Stop> {
    let mut after = None;
    let mut is_new = false;
    let mut refused = None;
    while refused.is_none() {
        let store = &job.state.store;
        let people = store.imported_people_without_picture(after, 200).await?;
        let Some(last) = people.last() else {
            break;
        };
        after = Some(last.0);
        let mut wanted: Vec<Avatar> = people.into_iter().map(Avatar::of).collect();
        {
            // Whoever asked to be left out is still listed until everything of theirs is gone.
            let book = job.book.read().expect("nothing panics under this lock");
            wanted.retain(|one| look.wants(&one.path) && !book.is_blocked(one.of));
        }
        let is_patient = look.is_last;
        let mut fetched = futures_util::stream::iter(wanted)
            .map(|one| async move {
                let picture = picture_of(job, &one, is_patient).await;
                (one, picture)
            })
            .buffer_unordered(look.at_once());
        while let Some((one, picture)) = fetched.next().await {
            match picture? {
                Picture::Here(bytes) => is_new |= one.store(job, bytes).await?,
                Picture::Missing if look.did_not_come(one.path) => {
                    job.tally("avatars", "avatars", NOT_FETCHED).await?;
                }
                Picture::Missing => {}
                Picture::Later(wait) => {
                    refused = Some(wait);
                    break;
                }
            }
        }
    }
    if is_new {
        job.state.hub.imported_pictures_changed();
    }
    Ok(refused)
}

pub(super) const NOT_FETCHED: &str = "pictures that could not be fetched";

struct Avatar {
    user: UserId,
    of: Snowflake,
    hash: String,
    path: String,
}

/// Where the picture `imported_people_without_picture` names is. Slack's has no path of its own.
pub(super) fn picture_path(id: Snowflake, wanted: &str) -> String {
    match wanted.contains('/') {
        true => wanted.to_owned(),
        false => format!("avatars/{id}/{wanted}.png"),
    }
}

/// The picture they chose for the server, else their usual one.
async fn picture_of(job: &Job, one: &Avatar, is_patient: bool) -> Result<Picture, Stop> {
    let picture = fitted(job, &one.path, is_patient).await?;
    if !matches!(picture, Picture::Missing) {
        return Ok(picture);
    }
    let store = &job.state.store;
    match store.usual_picture_instead(one.user, &one.hash).await? {
        Some(usual) => fitted(job, &usual, is_patient).await,
        None => Ok(picture),
    }
}

impl Avatar {
    fn of((user, of, hash): (UserId, Snowflake, String)) -> Self {
        let path = picture_path(of, &hash);
        Self {
            user,
            of,
            hash,
            path,
        }
    }

    /// False when the person was removed or claimed their account while the picture was fetched.
    async fn store(&self, job: &Job, bytes: Vec<u8>) -> Result<bool, Stop> {
        let (media, name) = (&job.state.media, self.user.to_string());
        let _guard = media.profile_guard().await;
        media
            .write_avatar(&name, bytes)
            .await
            .map_err(anyhow::Error::from)?;
        let store = &job.state.store;
        let is_wanted = store.imported_picture_stored(self.user, &self.hash).await?;
        if !is_wanted {
            media
                .delete_avatar(&name)
                .await
                .map_err(anyhow::Error::from)?;
        }
        Ok(is_wanted)
    }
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
