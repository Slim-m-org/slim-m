// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The words of one message: what Discord has of it is made the same as what is here.

use std::time::{Duration, Instant};

use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord_reader::{ReadError, Upload, Webhook};
use tokio::sync::SemaphorePermit;

use super::echoes::Said;
use super::job::{Job, ROOM_KIB};
use super::letter::Letter;
use super::outbound::Done;
use super::world::{SEND_IN_THREADS, SEND_MESSAGES};
use super::{Trouble, answers, hooks, lost, rights, taken, threads};
use crate::ids::{ChannelId, MessageId};
use crate::store::discord_link::{LinkedChannel, Pair, PairState, ReplyState, Side, Waiting};
use crate::store::{AttachmentSummary, Message, now_ms};

/// So long one part may take with its files, however slowly they go.
const UPLOAD_MOST: Duration = Duration::from_secs(5 * 60);

/// Said by a problem of ours that the next try gets around.
const MOVED: &str = "a webhook was moved or deleted on Discord";

pub(super) async fn words(
    job: &Job,
    channel: ChannelId,
    waiting: &Waiting,
) -> Result<Done, Trouble> {
    let done = made_same(job, channel, waiting).await?;
    if matches!(done, Done::Told) {
        answers::settle(job, waiting.message).await?;
    }
    Ok(done)
}

async fn made_same(job: &Job, channel: ChannelId, waiting: &Waiting) -> Result<Done, Trouble> {
    let store = &job.state.store;
    let id = waiting.message;
    let Some(message) = store.message_including_deleted(id).await? else {
        return Ok(Done::Told);
    };
    let Some(linked) = store.discord_link_channel(channel).await? else {
        return Ok(Done::Told);
    };
    let is_live = store.message(id).await?.is_some();
    let from_there = job.number_of(id);
    if job.is_made_up(id) || (from_there.is_some() && is_live) {
        return Ok(Done::Told);
    }
    if !is_live {
        return taken::deleted(job, (&linked, waiting), (&message, from_there)).await;
    }
    let mut pairs = store.discord_pairs(id).await?;
    // What was to go before a crash, or came out in the wrong channel, goes whatever is closed.
    for pair in pairs.extract_if(.., |pair| pair.is_leaving) {
        taken::part(job, &pair).await?;
    }
    // Apart from that only deletes still go.
    if job.is_ending() {
        return Ok(Done::Told);
    }
    if pairs.iter().any(|pair| pair.state == PairState::Skipped) {
        return Ok(Done::Told);
    }
    let answer = store.discord_reply(id).await?;
    let is_wanted = match answer {
        Some(state) => state == ReplyState::Waiting && !answers::is_late(waiting),
        // What was said before the link is history, whoever edits it.
        None => linked.mode.carries_all() && message.seq.0 > linked.seq_from,
    };
    if pairs.is_empty() && !is_wanted {
        return Ok(Done::Told);
    }
    let is_open = rights::is_open_now(job, &linked, Side::Here).await?;
    // Nobody's rights there can be judged before the channel is made, and no is for good.
    if is_open && job.head_of(&linked).await?.is_none() {
        return Ok(Done::Wait);
    }
    let may_cross = is_open && may_write(job, &linked, (&message, pairs.is_empty())).await?;
    // It may have been closed and opened again since it was read, or opened by the look itself.
    if unmoved(job, &linked).await?.is_none() {
        return Ok(Done::Again);
    }
    if !may_cross || waiting.is_unsure {
        // Edits stop as well, but what is there already stays paired.
        match pairs.is_empty() {
            true if answer.is_some() => {}
            true => skip(job, id).await?,
            false => store.is_old_on_discord(id).await?,
        }
        return Ok(Done::Told);
    }
    let Some(linked) = threads::there(job, linked).await? else {
        return Ok(Done::Wait);
    };
    send(job, &linked, &message, pairs).await
}

/// The channel as it is now, when it still begins where it did and nobody changed who reads it.
async fn unmoved(job: &Job, was: &LinkedChannel) -> anyhow::Result<Option<LinkedChannel>> {
    let now = job.state.store.discord_link_channel(was.id).await?;
    Ok(now.filter(|now| (now.rules, now.seq_from) == (was.rules, was.seq_from)))
}

/// Asked right before something leaves: waiting for Discord or for room can take minutes, and
/// what was deleted or closed meanwhile must not go.
async fn may_still_go(
    job: &Job,
    channel: &LinkedChannel,
    message: &Message,
) -> anyhow::Result<bool> {
    let now = job.state.store.message(message.id).await?;
    let is_same =
        now.is_some_and(|now| now.content == message.content && now.edited_at == message.edited_at);
    if !is_same || job.is_ending() {
        return Ok(false);
    }
    // Its mode can have changed as well, so the old copy of the row says nothing.
    let Some(now) = unmoved(job, channel).await? else {
        return Ok(false);
    };
    // Looking at the rights can find that it was closed meanwhile.
    Ok(rights::is_open_now(job, &now, Side::Here).await? && unmoved(job, &now).await?.is_some())
}

/// Never sent later either.
async fn skip(job: &Job, message: MessageId) -> anyhow::Result<()> {
    let nowhere = Pair {
        message,
        part: 0,
        snowflake: None,
        place: Snowflake(0),
        webhook: Snowflake(0),
        state: PairState::Skipped,
        at: 0,
        sent: None,
        mark: None,
        is_leaving: false,
    };
    job.state.store.sending_to_discord(&nowhere).await
}

async fn may_write(
    job: &Job,
    channel: &LinkedChannel,
    (message, is_new): (&Message, bool),
) -> Result<bool, Trouble> {
    let store = &job.state.store;
    let Some(author) = message.author_id else {
        return Ok(false);
    };
    let Some(writer) = job.writer_of(author).await? else {
        return Ok(false);
    };
    // Another bridge that brings back what the link just carried.
    if writer.is_program && is_new {
        let files = store.attachments_for_messages(&[message.id]).await?;
        let files = files
            .into_iter()
            .next()
            .map_or_else(Vec::new, |(_, files)| files);
        let said = Said::here(&message.content, &files);
        if job.repeats(channel.id, author.0, &said).await? {
            return Ok(false);
        }
    }
    if !job.carries_all && !answers::is_member(&writer) {
        return Ok(false);
    }
    let needed = match channel.parent {
        Some(_) => SEND_IN_THREADS,
        None => SEND_MESSAGES,
    };
    job.may_act_there(channel, (author, &writer), needed).await
}

async fn send(
    job: &Job,
    channel: &LinkedChannel,
    message: &Message,
    pairs: Vec<Pair>,
) -> Result<Done, Trouble> {
    let store = &job.state.store;
    let mut place = channel.snowflake.ok_or(ReadError::NotFound)?;
    let head = job.head_of(channel).await?.ok_or(ReadError::NotFound)?;
    let author = message.author_id.ok_or(ReadError::Forbidden)?;
    if let Some(lost) = store.discord_pair_on_its_way(place).await? {
        lost::settle(job, &lost).await?;
        if lost.message == message.id {
            // Look again at what is there now.
            return Ok(Done::Again);
        }
    }
    // Before the words are put together: what is deleted meanwhile never goes out.
    if pairs.is_empty() && rested(job, place).await {
        return Ok(Done::Again);
    }
    let Some(writer) = job.writer_of(author).await? else {
        return Ok(Done::Told);
    };
    let letter = job.letter(channel, message, (author, &writer)).await?;
    if letter.is_empty() && pairs.is_empty() {
        if job.carries_all {
            skip(job, message.id).await?;
        }
        return Ok(Done::Told);
    }
    let said = Said::here(&message.content, &letter.all_files);
    let names = [writer.name.as_str(), letter.name.as_str()];
    job.carried(channel.id, author.0, (&said, &names)).await?;
    for (n, part) in letter.parts.iter().enumerate() {
        let number = n as i64;
        // In a forum the first part opened a post, and the others go into that.
        if number == 1 && job.world(|world| world.is_forum(place)) {
            let first = store.discord_pairs(message.id).await?;
            place = first.first().map_or(place, |pair| pair.place);
        }
        match pairs.iter().find(|pair| pair.part == number) {
            Some(pair) if pair.sent.as_deref() == Some(&part.hash) => {}
            Some(pair) => edit(job, pair, (&letter, n)).await?,
            None => {
                let to = (head, place);
                if !post(job, (channel, to), message, (&letter, n)).await? {
                    return Ok(Done::Again);
                }
            }
        }
    }
    for pair in pairs.iter().filter(|p| p.part >= letter.parts.len() as i64) {
        taken::part(job, pair).await?;
    }
    Ok(Done::Told)
}

/// Waits until Discord takes another message there; says whether that took any time.
async fn rested(job: &Job, place: Snowflake) -> bool {
    let rest = job.pace.rest(place, Instant::now());
    tokio::time::sleep(rest).await;
    !rest.is_zero()
}

async fn edit(job: &Job, pair: &Pair, (letter, n): (&Letter, usize)) -> Result<(), Trouble> {
    let store = &job.state.store;
    let Some(there) = pair.snowflake else {
        return Ok(());
    };
    // A webhook alone can change what it wrote, so without it the old words stay.
    let Some(hook) = job.hooks.find(pair.webhook) else {
        return Ok(store.is_old_on_discord(pair.message).await?);
    };
    let thread = taken::thread_for(job, &hook, pair.place);
    let body = letter.edit(n);
    let is_changed = match job.writer.edit((&hook, there.0), thread, &body).await {
        Ok(_) => true,
        // Deleted there: the event says so and deletes it here.
        Err(ReadError::NotFound) => !hooks::is_moved(job, &hook).await?,
        Err(ReadError::Webhook) => {
            job.hooks.gone(store, &hook).await?;
            false
        }
        Err(err) => return Err(err.into()),
    };
    if !is_changed {
        return Ok(store.is_old_on_discord(pair.message).await?);
    }
    let id = (pair.message, pair.part);
    store.edited_on_discord(id, &letter.parts[n].hash).await?;
    Ok(())
}

/// What a message takes of the room, in KiB. One that is larger than all of it goes alone.
fn room_of(files: &[AttachmentSummary]) -> u32 {
    let size: u64 = files.iter().map(|file| file.size.max(0) as u64).sum();
    size.div_ceil(1024).min(ROOM_KIB as u64) as u32
}

/// Room for these files in the memory all channels share, until they are sent.
async fn room_for<'a>(
    job: &'a Job,
    files: &[AttachmentSummary],
) -> anyhow::Result<SemaphorePermit<'a>> {
    Ok(job.room.acquire_many(room_of(files)).await?)
}

async fn uploads(job: &Job, files: &[AttachmentSummary]) -> anyhow::Result<Vec<Upload>> {
    let mut uploads = Vec::with_capacity(files.len());
    for file in files {
        let bytes = job.state.media.read_attachment(&file.id).await?;
        let mark = if file.spoiler { "SPOILER_" } else { "" };
        uploads.push(Upload {
            name: format!("{mark}{}", file.filename),
            bytes: bytes.into(),
        });
    }
    Ok(uploads)
}

/// Sends one part. False when something changed while it waited, and nothing went.
async fn post(
    job: &Job,
    (channel, (head, place)): (&LinkedChannel, (Snowflake, Snowflake)),
    message: &Message,
    (letter, n): (&Letter, usize),
) -> Result<bool, Trouble> {
    let store = &job.state.store;
    let part = n as i64;
    // A webhook belongs to a channel; its threads are named in the request.
    let thread = (head != place).then_some(place.0);
    // The later parts of a long text.
    while rested(job, place).await {}
    let hook = job.hooks.next((store, &job.writer), head).await?;
    let is_forum = job.world(|world| world.is_forum(place));
    // A post in a forum arrives in a place of its own, so nothing in the answer tells.
    if is_forum && hooks::is_moved(job, &hook).await? {
        return Err(ReadError::Unavailable(MOVED.to_owned()).into());
    }
    let mut body = letter.body(n);
    if is_forum {
        body["thread_name"] = letter.title.clone().into();
    }
    let files: &[_] = if n == 0 { &letter.files } else { &[] };
    let room = room_for(job, files).await?;
    let files = uploads(job, files).await?;
    if !may_still_go(job, channel, message).await? {
        return Ok(false);
    }
    let message = message.id;
    let pair = Pair {
        message,
        part,
        snowflake: None,
        place,
        webhook: Snowflake(hook.id),
        state: PairState::Sending,
        at: now_ms(),
        sent: Some(letter.parts[n].hash.clone()),
        mark: Some(lost::mark_of(&letter.name, &letter.parts[n].content)),
        is_leaving: false,
    };
    store.sending_to_discord(&pair).await?;
    let sending = job.writer.post(&hook, thread, (&body, &files));
    let answer = tokio::time::timeout(UPLOAD_MOST, sending).await;
    // Discord counts from when it arrived. Counting earlier would ask too early ever after.
    job.pace.spend(place, Instant::now());
    let has_files = !files.is_empty();
    // Finding out what became of it takes a while, and others wait for the room.
    drop((files, room));
    let answer = answer.unwrap_or_else(|_| {
        Err(ReadError::Unavailable(
            "Discord took too long to accept it".to_owned(),
        ))
    });
    match answer {
        Ok(posted) => {
            let (at, there) = arrived_at(&posted).ok_or(ReadError::NotFound)?;
            if at != place && !is_forum {
                return Err(astray(job, (&hook, &pair), (at, there)).await);
            }
            store.sent_to_discord((message, part), (at, there)).await?;
            Ok(true)
        }
        Err(ReadError::Unavailable(why)) => {
            let pair = Pair {
                at: now_ms(),
                ..pair
            };
            let Some(there) = lost::settle(job, &pair).await? else {
                return Err(ReadError::Unavailable(why).into());
            };
            let found = store.discord_pair_of(there).await?;
            match found.is_some_and(|pair| pair.is_leaving) {
                true => Err(ReadError::Unavailable(MOVED.to_owned()).into()),
                false => Ok(true),
            }
        }
        Err(err) => {
            // Refused for certain, so nothing is there.
            store.forget_discord_pair((message, part)).await?;
            let is_too_large = matches!(
                err,
                ReadError::Refused { status: 413, .. } | ReadError::Refused { code: 40_005, .. }
            );
            if is_too_large && has_files {
                job.takes_less(&letter.files);
            }
            let is_gone = match err {
                ReadError::Webhook => {
                    job.hooks.gone(store, &hook).await?;
                    true
                }
                // The channel is not there, or a thread is not one of this webhook's channel.
                ReadError::NotFound => hooks::is_moved(job, &hook).await?,
                _ => false,
            };
            Err(match is_gone {
                true => ReadError::Unavailable(MOVED.to_owned()).into(),
                false => err.into(),
            })
        }
    }
}

/// It came out in another channel, where others may read it. It is taken back at once, and
/// goes again through another webhook.
async fn astray(
    job: &Job,
    (hook, pair): (&Webhook, &Pair),
    (at, there): (Snowflake, Snowflake),
) -> Trouble {
    let id = (pair.message, pair.part);
    let store = &job.state.store;
    let done = async {
        store.strayed_on_discord(id, (at, there)).await?;
        let stray = Pair {
            place: at,
            snowflake: Some(there),
            ..pair.clone()
        };
        let taken = taken::part(job, &stray).await;
        hooks::moved_away(job, hook).await?;
        taken
    };
    match done.await {
        Ok(()) => ReadError::Unavailable(MOVED.to_owned()).into(),
        Err(trouble) => trouble,
    }
}

/// The channel or thread a posted message is in, and its number.
fn arrived_at(posted: &serde_json::Value) -> Option<(Snowflake, Snowflake)> {
    Some((
        inbound::id(&posted["channel_id"])?,
        inbound::id(&posted["id"])?,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file(size: i64) -> AttachmentSummary {
        AttachmentSummary {
            id: String::new(),
            filename: "a.bin".to_owned(),
            content_type: String::new(),
            size,
            spoiler: false,
            original: None,
            voice: None,
            transcript: None,
            video: None,
            gif: None,
        }
    }

    /// More than there is would wait for ever.
    #[test]
    fn no_message_asks_for_more_room_than_there_is() {
        assert_eq!(room_of(&[]), 0);
        assert_eq!(room_of(&[file(1), file(2048)]), 3);
        assert_eq!(room_of(&[file(1 << 40)]) as usize, ROOM_KIB);
    }
}
