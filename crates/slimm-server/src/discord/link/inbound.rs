// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! From Discord to here. Applying anything twice changes nothing, so an event counts as heard
//! only after it was applied.

use std::time::Instant;

use serde_json::Value;
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord_reader::Event;
use uuid::Uuid;

use super::arrive::{self, Pings};
use super::echoes::{Said, WITHIN_MS};
use super::history::History;
use super::job::Job;
use super::{Trouble, brake, reacted, rights, server, threads};
use crate::http;
use crate::ids::{ChannelId, MessageId};
use crate::message_removed::RemovedMessages;
use crate::store::discord_import::written_at;
use crate::store::discord_link::{Cursor, Line, LinkedChannel, Pair, Side};
use crate::store::now_ms;

/// `came` says when the event arrived, unless Discord sent it again after a cut.
pub(super) async fn apply(
    job: &Job,
    (event, came): (&Event, Option<Instant>),
    cursor: &Cursor,
) -> Result<(), Trouble> {
    let data = &event.data;
    let place = inbound::id(&data["channel_id"]);
    match (event.name.as_str(), place) {
        ("MESSAGE_DELETE", Some(place)) => {
            if let Some(id) = inbound::id(&data["id"]) {
                delete(job, (place, id), false).await?;
            }
        }
        ("MESSAGE_DELETE_BULK", Some(place)) => {
            for id in inbound::list(&data["ids"]).iter().filter_map(inbound::id) {
                delete(job, (place, id), false).await?;
            }
        }
        // Only deletes that were held back still cross.
        _ if job.is_ending() => {}
        ("MESSAGE_CREATE", Some(place)) => said(job, place, data).await?,
        ("MESSAGE_UPDATE", Some(place)) => match open_channel(job, place).await? {
            Some(channel) => update(job, &channel, data).await?,
            None => stays_there(job, data).await?,
        },
        ("MESSAGE_REACTION_ADD" | "MESSAGE_REACTION_REMOVE", Some(place)) => {
            reacted::one(job, place, (event, came), cursor).await?;
        }
        ("MESSAGE_REACTION_REMOVE_ALL" | "MESSAGE_REACTION_REMOVE_EMOJI", Some(place)) => {
            reacted::clear(job, place, data).await?;
        }
        ("MESSAGE_POLL_VOTE_ADD" | "MESSAGE_POLL_VOTE_REMOVE", Some(place)) => {
            // Votes are counted by asking: an event that comes twice would count twice.
            note(job, place, inbound::id(&data["message_id"])).await?;
        }
        (name, _) => server::from_discord(job, name, data).await?,
    }
    Ok(())
}

/// A new message, which comes at once unless too many do.
async fn said(job: &Job, place: Snowflake, value: &Value) -> Result<(), Trouble> {
    let store = &job.state.store;
    let Some(id) = inbound::id(&value["id"]) else {
        return Ok(());
    };
    // Its channel is read as soon as it is known which one it is.
    let head = job.world(|world| world.head_of(place));
    if store.heard_unsettled((place, head), id).await? {
        return Ok(());
    }
    let Some(channel) = open_channel(job, place).await? else {
        if strays(job, place, value).await? {
            return Ok(());
        }
        // Not brought later either.
        match job.channel(place).await? {
            // What is before it is still to be read.
            Some(channel) if channel.behind_to.is_some() => {
                store.withhold_discord_message(channel.id, id).await?;
            }
            Some(channel) => store.withhold_discord_stretch(channel.id, (id, id)).await?,
            None => {}
        }
        return Ok(());
    };
    if is_ours(job, place, value).await? {
        if channel.behind_to.is_none() {
            store.discord_link_read_to(channel.id, id).await?;
        }
        return Ok(());
    }
    let is_behind = channel.behind_to.is_some();
    if !is_behind && job.inflow.take(channel.id, 1, Instant::now()) == 1 {
        return create(job, &channel, std::slice::from_ref(value)).await;
    }
    // Who may not speak now is not let in later, when that may be over.
    if !is_kept_out(job, &channel, value).await? {
        store.fall_behind_discord(channel.id, id).await?;
        job.fell_behind.notify_one();
    }
    Ok(())
}

/// Words of ours that came out in a channel they were not meant for, because somebody moved the
/// webhook. The answer to the request says so as well, but a crash could swallow that.
async fn strays(job: &Job, place: Snowflake, value: &Value) -> anyhow::Result<bool> {
    let store = &job.state.store;
    let ids = (inbound::id(&value["id"]), inbound::id(&value["webhook_id"]));
    let (Some(id), Some(hook)) = ids else {
        return Ok(false);
    };
    if !job.hooks.is_ours(hook) {
        return Ok(false);
    }
    let head = job.world(|world| world.head_of(place));
    let on_its_way = store.discord_pair_through(hook).await?;
    let mut astray = on_its_way.iter().filter(|pair| {
        pair.place != place && pair.place != head && super::lost::is_it(pair, value)
    });
    let Some(pair) = astray.next() else {
        return Ok(false);
    };
    let part = (pair.message, pair.part);
    store.strayed_on_discord(part, (place, id)).await?;
    store.tell_discord(pair.message, Line::Words, false).await?;
    job.news_here.notify_one();
    Ok(true)
}

/// Words changed while the way in is closed, which is not made up for later.
async fn stays_there(job: &Job, value: &Value) -> anyhow::Result<()> {
    let store = &job.state.store;
    let edited = inbound::text(&value["edited_timestamp"]);
    let edited = edited.as_deref().and_then(slimm_discord::time::parse);
    if let (Some(there), Some(at)) = (inbound::id(&value["id"]), edited)
        && store.message(local(job, there).await?).await?.is_some()
    {
        store.withhold_discord_edit(there, at).await?;
    }
    Ok(())
}

/// The channel an event is about, when what is said there may appear here now.
pub(super) async fn open_channel(
    job: &Job,
    there: Snowflake,
) -> Result<Option<LinkedChannel>, Trouble> {
    let channel = match job.channel(there).await? {
        Some(channel) => Some(channel),
        None => threads::here(job, there).await?,
    };
    match channel {
        Some(channel) if rights::is_open_now(job, &channel, Side::Discord).await? => {
            // Opened this moment, it is not as it was read.
            Ok(match channel.closed_in {
                Some(_) => job.channel(there).await?,
                None => Some(channel),
            })
        }
        _ => Ok(None),
    }
}

pub(super) async fn note(
    job: &Job,
    place: Snowflake,
    message: Option<Snowflake>,
) -> anyhow::Result<()> {
    let Some(message) = message else {
        return Ok(());
    };
    if job.channel(place).await?.is_some() {
        let store = &job.state.store;
        store.note_from_discord(place, message, false).await?;
        job.noted.notify_one();
    }
    Ok(())
}

/// The message here that a number there stands for.
pub(super) async fn local(job: &Job, there: Snowflake) -> anyhow::Result<MessageId> {
    let ours = job.state.store.discord_pair_of(there).await?;
    Ok(ours.map_or_else(|| job.hand.message(there), |pair| pair.message))
}

/// Whether the link sent this message itself. One that is on its way gets its number here.
pub(super) async fn is_ours(job: &Job, place: Snowflake, value: &Value) -> anyhow::Result<bool> {
    let store = &job.state.store;
    let Some(id) = inbound::id(&value["id"]) else {
        return Ok(true);
    };
    if inbound::id(&value["author"]["id"]) == Some(job.bot) {
        return Ok(true);
    }
    let hook = inbound::id(&value["webhook_id"]);
    if !hook.is_some_and(|hook| job.hooks.is_ours(hook)) {
        return Ok(false);
    }
    if store.discord_pair_of(id).await?.is_some() {
        return Ok(true);
    }
    // A post in a forum was sent to the forum and arrives in its thread.
    let head = job.world(|world| world.head_of(place));
    for to in [place, head] {
        let on_its_way = store.discord_pair_on_its_way(to).await?;
        if let Some(pair) = on_its_way.filter(|pair| super::lost::is_it(pair, value)) {
            let part = (pair.message, pair.part);
            return store.sent_to_discord(part, (place, id)).await;
        }
    }
    // Else somebody who manages webhooks wrote through ours.
    strays(job, place, value).await
}

/// Whether the author is a member here who is timed out or banned.
async fn is_silenced_here(job: &Job, value: &Value) -> anyhow::Result<bool> {
    let author = inbound::id(&value["author"]["id"]);
    match author {
        Some(author) => job.is_silenced_here(author).await,
        None => Ok(false),
    }
}

/// Whether an edit made at `at` may cross. Discord lets people change old words while they may
/// say nothing new, so whoever is barred on either side could speak like that. What they changed
/// then stays there, also when it is over; the next edit brings the words as they are by then.
async fn may_edit(
    job: &Job,
    (channel, value): (&LinkedChannel, &Value),
    (there, at): (Snowflake, i64),
) -> Result<bool, Trouble> {
    let store = &job.state.store;
    if at < channel.open_since || store.is_discord_edit_withheld(there, at).await? {
        return Ok(false);
    }
    let author = inbound::id(&value["author"]["id"]).filter(|_| value["webhook_id"].is_null());
    let is_barred = match author {
        Some(author) => {
            is_silenced_here(job, value).await? || job.is_timed_out_there(author).await?
        }
        None => false,
    };
    if is_barred {
        store.withhold_discord_edit(there, at).await?;
    }
    Ok(!is_barred)
}

/// Whether a message stays on Discord for who wrote it, now and for good.
async fn is_kept_out(job: &Job, channel: &LinkedChannel, value: &Value) -> anyhow::Result<bool> {
    let store = &job.state.store;
    let there = inbound::id(&value["id"]).unwrap_or_default();
    if store.is_discord_message_withheld(channel.id, there).await? {
        return Ok(true);
    }
    let is_program = value["author"]["bot"] == true || !value["webhook_id"].is_null();
    let is_echo = is_program
        && job
            .repeats(channel.id, author_of(value), &Said::there(value))
            .await?;
    let is_out = is_echo || is_silenced_here(job, value).await?;
    if is_out {
        store.withhold_discord_message(channel.id, there).await?;
    }
    Ok(is_out)
}

fn author_of(value: &Value) -> Uuid {
    let id = inbound::id(&value["author"]["id"]).unwrap_or_default();
    Uuid::from_u128(u128::from(id.0))
}

/// So that another bridge which brings it back is noticed.
async fn remember(job: &Job, channel: ChannelId, value: &Value) -> anyhow::Result<()> {
    let author = &value["author"];
    let names = [
        &value["member"]["nick"],
        &author["global_name"],
        &author["username"],
    ];
    let names: Vec<_> = names.into_iter().filter_map(Value::as_str).collect();
    job.carried(channel, author_of(value), (&Said::there(value), &names))
        .await
}

/// Messages of one channel, oldest first.
pub(super) async fn create(
    job: &Job,
    channel: &LinkedChannel,
    values: &[Value],
) -> Result<(), Trouble> {
    let store = &job.state.store;
    let place = channel.snowflake.unwrap_or_default();
    let mut foreign = Vec::new();
    for value in values {
        if is_ours(job, place, value).await? || is_kept_out(job, channel, value).await? {
            continue;
        }
        if is_news(value) {
            remember(job, channel.id, value).await?;
        }
        foreign.push(value.clone());
    }
    let newest = values
        .iter()
        .filter_map(|value| inbound::id(&value["id"]))
        .max();
    let page = job.hand.read(&foreign);
    let mut authors = job.hand.accounts(&page.messages);
    let arrived = store
        .append_from_discord(
            (job.guild(), job.hand.key()),
            (place, channel.id),
            (&page.messages, &page.people),
            &authors,
        )
        .await?;
    job.hand.remember(&page.people, &arrived.people);
    let has_new_person = arrived
        .people
        .iter()
        .any(|(there, _)| !authors.contains_key(there));
    if has_new_person || page.messages.iter().any(|m| m.shown_with.is_some()) {
        job.hand.has_new_faces();
    }
    authors.extend(arrived.people.iter().copied());
    let mut history = History::default();
    for (id, seq) in &arrived.messages {
        let message = page.messages.iter().find(|message| message.id == id.0);
        let Some(message) = message else { continue };
        let value = foreign
            .iter()
            .find(|value| inbound::id(&value["id"]) == Some(message.snowflake));
        let author = message
            .author
            .and_then(|author| authors.get(&author).copied());
        let pings = match value {
            Some(value) => Pings::read(job, (channel.id, value), author).await?,
            None => Pings::default(),
        };
        if message.created_at < job.began {
            history.add(job, (*id, *seq), &pings).await?;
        } else {
            arrive::announce(job, channel.id, *id, &pings).await?;
        }
    }
    history.settle(job, channel.id).await?;
    if page
        .messages
        .iter()
        .any(|message| !message.files.is_empty())
    {
        job.hand.has_new_files();
    }
    if let Some(newest) = newest {
        store.discord_link_read_to(channel.id, newest).await?;
    }
    Ok(())
}

/// What is older is read after a gap, and no bridge brings that back now.
fn is_news(value: &Value) -> bool {
    let at = inbound::id(&value["id"]).map(written_at);
    at.is_some_and(|at| now_ms() - at < WITHIN_MS)
}

/// New words, cards or a pin. Discord sends the whole message.
pub(super) async fn update(
    job: &Job,
    channel: &LinkedChannel,
    value: &Value,
) -> Result<(), Trouble> {
    let store = &job.state.store;
    let place = channel.snowflake.unwrap_or_default();
    let Some(there) = inbound::id(&value["id"]) else {
        return Ok(());
    };
    if value["author"].is_null() || value["content"].is_null() {
        return Ok(note(job, place, Some(there)).await?);
    }
    let id = local(job, there).await?;
    if !is_ours(job, place, value).await? {
        let page = job.hand.read(std::slice::from_ref(value));
        let Some(message) = page.messages.first() else {
            return Ok(());
        };
        if store.known_messages(&[message.id]).await?.is_empty() {
            if !store.is_discord_channel_walked(place).await? {
                store.note_from_discord(place, there, false).await?;
            }
            return Ok(());
        }
        let may_cross = match message.edited_at {
            Some(at) => may_edit(job, (channel, value), (there, at)).await?,
            None => true,
        };
        if may_cross
            && let Some(edited) = store
                .edit_from_discord(job.hand.key(), channel.id, message)
                .await?
        {
            arrive::announce_edit(job, channel.id, id, edited.seq).await?;
            if let Some(freed) = edited.freed {
                http::attachments::announce_attachments(&job.state, id).await?;
                for hex in freed {
                    crate::blobs::release(store, &job.state.media, &hex).await;
                }
            }
        }
    }
    if let Some(is_pinned) = value["pinned"].as_bool() {
        pin(job, (channel.id, id), is_pinned).await?;
    }
    Ok(())
}

pub(super) async fn pin(
    job: &Job,
    (channel, message): (ChannelId, MessageId),
    is_pinned: bool,
) -> anyhow::Result<()> {
    let store = &job.state.store;
    if store.is_pinned(message).await? != is_pinned
        && store
            .pin_from_discord((channel, message), is_pinned)
            .await?
    {
        arrive::announce_pin(job, (channel, message), is_pinned).await;
    }
    Ok(())
}

/// Deletes cross whatever the rights and the direction of a channel say: they only take
/// something away. `is_free` when an administrator let this one go.
pub(super) async fn delete(
    job: &Job,
    (place, there): (Snowflake, Snowflake),
    is_free: bool,
) -> Result<(), Trouble> {
    let store = &job.state.store;
    let ours = store.discord_pair_of(there).await?;
    if let Some(pair) = ours.as_ref().filter(|pair| pair.is_leaving) {
        // The link takes this one back itself, and the message lives on.
        return Ok(store.is_gone_from_discord(pair).await?);
    }
    if store.is_kept_from_discord(there).await? {
        return Ok(());
    }
    let Some(channel) = job.channel(place).await? else {
        return Ok(());
    };
    let id = ours
        .as_ref()
        .map_or_else(|| job.hand.message(there), |pair| pair.message);
    let Some(message) = store.message(id).await? else {
        if let Some(pair) = &ours {
            return Ok(others_too(job, pair).await?);
        }
        let is_unknown = store.message_including_deleted(id).await?.is_none();
        if is_unknown && !store.is_discord_channel_walked(place).await? {
            store.note_from_discord(place, there, true).await?;
        }
        return Ok(());
    };
    if !is_free && !brake::admit(job, Side::Discord, id).await? {
        store.note_from_discord(place, there, true).await?;
        return Ok(());
    }
    let key = ours.is_none().then_some(job.hand.key());
    let at = (message.channel_id, id);
    let outcome = store.delete_from_discord(key, at).await?;
    let state = &job.state;
    RemovedMessages::one((channel.id, id), outcome)
        .announce(store, &state.hub, &state.media)
        .await;
    if let Some(pair) = &ours {
        others_too(job, pair).await?;
    }
    Ok(())
}

/// A long text is several messages there. One of them is gone, so the others have to go as well,
/// in the line of everything that goes there.
async fn others_too(job: &Job, gone: &Pair) -> anyhow::Result<()> {
    let store = &job.state.store;
    let all = store.discord_pairs(gone.message).await?;
    if all.iter().any(|pair| pair.part != gone.part) {
        store.tell_discord(gone.message, Line::Words, true).await?;
        job.news_here.notify_one();
    }
    store.is_gone_from_discord(gone).await
}
