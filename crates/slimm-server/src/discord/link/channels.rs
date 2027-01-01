// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Names, topics and places of channels in both directions, and channels made or deleted here.
//! Discord allows two new names in ten minutes, so this waits in a line of its own.

use std::sync::Arc;
use std::time::Duration;

use serde_json::{Map, Value, json};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound_space::{Channel, Place};
use slimm_discord_reader::ReadError;

use super::job::Job;
use super::{Trouble, rights, unsettled};
use crate::hub::Event;
use crate::ids::ChannelId;
use crate::state::AppState;
use crate::store;
use crate::store::discord_link::{Arming, Base, LinkedChannel, Look, Side, Start, number_of};

const LOOK_EVERY: Duration = Duration::from_secs(60);

pub(super) fn agreed(look: Look) -> Base {
    Base {
        there: look.clone(),
        here: look,
    }
}

pub(super) fn look_here(channel: &store::Channel) -> Look {
    Look {
        name: channel.name.clone(),
        topic: channel.topic.clone(),
        category: channel.category_id.map(|category| category.0),
    }
}

/// Links every channel and thread of the copy that is not linked yet. What the two sides call
/// it now is where they agree, whatever happened to it before.
pub(super) async fn arm_all(job: &Job) -> anyhow::Result<Vec<ChannelId>> {
    let store = &job.state.store;
    let mut armings = Vec::new();
    for row in store.discord_channels_to_link(job.guild().0 as i64).await? {
        let Some(channel) = store.channel(row.id).await? else {
            continue;
        };
        let here = look_here(&channel);
        let there = job.world(|world| world.channels.get(&row.snowflake).cloned());
        let there = match there {
            Some(there) => job.hand.look_of(&there),
            None => here.clone(),
        };
        armings.push(Arming {
            id: row.id,
            snowflake: row.snowflake,
            parent: row.parent,
            base: Base { there, here },
        });
    }
    store.arm_discord_channels(&armings).await?;
    Ok(armings.into_iter().map(|arming| arming.id).collect())
}

/// Every open client hears of a new or changed channel.
pub(super) async fn announce(state: &AppState, id: ChannelId, is_new: bool) -> anyhow::Result<()> {
    let store = &state.store;
    // Read inside the turn, so that nobody's change since is told before this.
    let _in_order = state.hub.channel_news().await;
    let Some(channel) = store.channel(id).await? else {
        return Ok(());
    };
    let restricted = store.channel_restricted(id).await?;
    let channel = Arc::new(channel);
    state.hub.publish(match is_new {
        true => Event::ChannelCreated(channel, restricted),
        false => Event::ChannelUpdated(channel, restricted),
    });
    Ok(())
}

/// So many channels are told of at once, and then a moment later the next.
const TOLD_AT_ONCE: usize = 20;
const TOLD_EVERY: Duration = Duration::from_millis(100);

/// What the sync does with these channels changed, which is part of what clients know of them.
pub(super) fn tell_of(state: &AppState, channels: Vec<ChannelId>) {
    let state = state.clone();
    crate::sleep::work::spawn("news of synced channels", async move {
        for some in channels.chunks(TOLD_AT_ONCE) {
            for id in some {
                if let Err(err) = announce(&state, *id, false).await {
                    tracing::warn!(error = %err, "clients do not hear of a synced channel");
                }
            }
            tokio::time::sleep(TOLD_EVERY).await;
        }
    });
}

/// The channels of the link that a client lists.
pub(super) async fn listed(state: &AppState) -> anyhow::Result<Vec<ChannelId>> {
    let all = state.store.discord_link_channels().await?.into_iter();
    let heads = all.filter(|channel| channel.parent.is_none() && channel.snowflake.is_some());
    Ok(heads.map(|channel| channel.id).collect())
}

/// What each side should look like now: field by field, and Discord wins where both changed.
fn merged(base: &Base, there: &Look, here: &Look) -> (Look, Look) {
    fn one<T: Clone + PartialEq>(base: (&T, &T), there: &T, here: &T) -> (T, T) {
        if there != base.0 {
            (there.clone(), there.clone())
        } else if here != base.1 {
            (here.clone(), here.clone())
        } else {
            (there.clone(), here.clone())
        }
    }
    let name = one((&base.there.name, &base.here.name), &there.name, &here.name);
    let topic = one(
        (&base.there.topic, &base.here.topic),
        &there.topic,
        &here.topic,
    );
    let category = one(
        (&base.there.category, &base.here.category),
        &there.category,
        &here.category,
    );
    let look = |name, topic, category| Look {
        name,
        topic,
        category,
    };
    (
        look(name.0, topic.0, category.0),
        look(name.1, topic.1, category.1),
    )
}

/// Takes over what changed there. What changed here goes the other way in [`run`].
pub(super) async fn follow(job: &Job, linked: &LinkedChannel, now: &Channel) -> anyhow::Result<()> {
    let is_renaming = {
        let all = job.renaming.lock().expect("nothing panics under this lock");
        all.contains(&now.id)
    };
    // The answer is on its way, and the two are compared then.
    if is_renaming {
        return Ok(());
    }
    let there = job.hand.look_of(now);
    if there == linked.base.there || !rights::may_be_named(job, linked).await? {
        return Ok(());
    }
    let store = &job.state.store;
    let Some(channel) = store.channel(linked.id).await? else {
        return Ok(());
    };
    let here = look_here(&channel);
    let (_, mut wanted) = merged(&linked.base, &there, &here);
    if let Some(category) = wanted.category.filter(|_| wanted.category != here.category)
        && store
            .category(crate::ids::ChannelCategoryId(category))
            .await?
            .is_none()
    {
        wanted.category = here.category;
    }
    if wanted != here && store.follow_discord_channel(linked.id, &wanted).await? {
        announce(&job.state, linked.id, false).await?;
    }
    // What only changed here is still to be told, so the side here is left as it was for that.
    let old = &linked.base;
    let base = Base {
        here: Look {
            name: match there.name != old.there.name {
                true => wanted.name.clone(),
                false => old.here.name.clone(),
            },
            topic: match there.topic != old.there.topic {
                true => wanted.topic.clone(),
                false => old.here.topic.clone(),
            },
            category: match there.category != old.there.category {
                true => wanted.category,
                false => old.here.category,
            },
        },
        there,
    };
    store.set_discord_link_base(linked.id, &base).await
}

/// Letters and digits only: Discord writes a text channel's name in its own way.
fn plain(name: &str) -> String {
    let letters = name.chars().filter(|c| c.is_alphanumeric());
    letters.flat_map(char::to_lowercase).collect()
}

/// Whether a new channel there is the one this side is just making, or made before a crash.
pub(super) async fn meets_one_from_here(job: &Job, now: &Channel) -> anyhow::Result<bool> {
    let store = &job.state.store;
    let name = plain(&now.name);
    for linked in store.discord_link_channels().await? {
        // One that few may read here is not that channel, whatever it is called.
        if linked.snowflake.is_some() || linked.parent.is_some() || linked.is_shut {
            continue;
        }
        let Some(channel) = store.channel(linked.id).await? else {
            continue;
        };
        let is_voice = channel.kind == "voice";
        if plain(&channel.name) == name && is_voice == (now.place == Place::Voice) {
            pair(job, &channel, now).await?;
            return Ok(true);
        }
    }
    Ok(false)
}

async fn pair(job: &Job, channel: &store::Channel, now: &Channel) -> anyhow::Result<()> {
    let base = Base {
        there: job.hand.look_of(now),
        here: look_here(channel),
    };
    let store = &job.state.store;
    store
        .pair_discord_channel(channel.id, now.id, &base)
        .await?;
    let readers = job.world(|world| world.reach.readers(&now.rules));
    job.hand
        .know_channel(channel.id, (now.id, now.id), readers)
        .await?;
    job.news_here.notify_one();
    Ok(())
}

pub(super) async fn run(job: &Job) -> Result<(), Trouble> {
    loop {
        tokio::select! {
            () = job.channels_moved.notified() => {}
            () = tokio::time::sleep(LOOK_EVERY) => {}
        }
        match round(job).await {
            Ok(()) => {}
            Err(Trouble::There(err @ (ReadError::Ended(_) | ReadError::Token))) => {
                return Err(err.into());
            }
            Err(Trouble::There(err)) => {
                tracing::warn!(error = %err, "a channel could not be changed on Discord yet");
            }
            Err(here) => return Err(here),
        }
    }
}

async fn round(job: &Job) -> Result<(), Trouble> {
    let store = &job.state.store;
    if job.is_ending() {
        return Ok(());
    }
    // Those of a process that died, or of a round that did not get this far.
    unsettled::settle(job).await?;
    for linked in store.deleted_link_channels().await? {
        if let Some(there) = linked
            .snowflake
            .filter(|_| job.carries_all && job.options().follow_channel_deletes)
        {
            match job.writer.remove_channel(there.0).await {
                Ok(()) | Err(ReadError::NotFound | ReadError::Forbidden) => {}
                Err(err) => return Err(err.into()),
            }
        }
        store.unlink_discord_channel(linked.id).await?;
    }
    if !job.carries_all {
        return Ok(());
    }
    for (id, made_at) in store.channels_new_to_discord(job.since).await? {
        // Its news is on the way and wakes this again. Without it, it looks closed for a while.
        if job.heard().is_to_come(id, made_at) {
            continue;
        }
        // One that is being brought from there just now.
        if number_of(id.0, Kind::Channel, job.hand.key()).is_some() {
            continue;
        }
        if let Some(channel) = store.channel(id).await? {
            let base = agreed(look_here(&channel));
            // One that is not for everybody here would have to bring its rules along.
            let start = match store.channel_restricted(id).await? {
                true => Start::Closed,
                false if job.heard().was_always_open(id) => Start::First,
                false => Start::Newest,
            };
            store.expect_discord_channel(id, &base, start).await?;
        }
    }
    for linked in store.discord_link_channels().await? {
        match linked.snowflake {
            None if linked.parent.is_none() => {
                let made = make(job, &linked).await;
                unsettled::settle(job).await?;
                made?;
            }
            Some(there) if linked.parent.is_none() => tell(job, &linked, there).await?,
            _ => {}
        }
    }
    Ok(())
}

fn parent_there(job: &Job, look: &Look) -> Option<Snowflake> {
    let id = look.category?;
    number_of(id, Kind::Channel, job.hand.key())
}

async fn make(job: &Job, linked: &LinkedChannel) -> Result<(), Trouble> {
    let store = &job.state.store;
    let Some(channel) = store.channel(linked.id).await? else {
        return Ok(());
    };
    if store.channel_restricted(linked.id).await? {
        return Ok(());
    }
    let _one = job.making.lock().await;
    // Open for everybody since a moment ago: what was said before that is not sent.
    if linked.is_shut {
        store
            .open_discord_link_channel(linked.id, Side::Here)
            .await?;
    }
    // One of a crash before its number was written down is there already.
    for value in job.source.channels().await? {
        if let Some(there) = Channel::read(&value).filter(|there| there.place != Place::Category)
            && job.channel(there.id).await?.is_none()
            && !store.is_discord_channel_known(there.id).await?
            && meets_one_from_here(job, &there).await?
        {
            return Ok(());
        }
    }
    // Discord may have taken long to answer.
    if store.channel_restricted(linked.id).await? {
        return Ok(());
    }
    let look = look_here(&channel);
    let topic = job.topic_there(look.topic.as_deref()).await?;
    let about = json!({
        "name": look.name,
        "type": if channel.kind == "voice" { 2 } else { 0 },
        "topic": (look.topic.is_some() && channel.kind != "voice").then_some(topic),
        "parent_id": parent_there(job, &look).map(|id| id.to_string()),
    });
    let made = match job.writer.make_channel(&about).await {
        Ok(made) => made,
        Err(ReadError::Forbidden) => {
            let why = "the bot needs Manage Channels to make this channel on Discord";
            store.set_discord_link_problem(linked.id, Some(why)).await?;
            return Ok(());
        }
        Err(err) => return Err(err.into()),
    };
    let Some(made) = Channel::read(&made) else {
        return Ok(());
    };
    // Its event can have come before this answer, and paired it.
    if job.channel(made.id).await?.is_none() {
        pair(job, &channel, &made).await?;
    }
    job.world
        .write()
        .expect("nothing panics under this lock")
        .channels
        .entry(made.id)
        .or_insert(made);
    job.rights_moved.notify_one();
    store.set_discord_link_problem(linked.id, None).await?;
    Ok(())
}

/// Sends a name, topic or place that changed here.
async fn tell(job: &Job, linked: &LinkedChannel, there: Snowflake) -> Result<(), Trouble> {
    let store = &job.state.store;
    let Some(channel) = store.channel(linked.id).await? else {
        return Ok(());
    };
    let here = look_here(&channel);
    if here == linked.base.here {
        return Ok(());
    }
    let (wanted, _) = merged(&linked.base, &linked.base.there, &here);
    let about = difference(job, &linked.base.there, &wanted).await?;
    let mut base = Base {
        here,
        ..linked.base.clone()
    };
    if !about.is_empty() {
        let _renaming = Renaming::of(job, there);
        match job
            .writer
            .change_channel(there.0, &Value::Object(about))
            .await
        {
            Ok(now) => {
                if let Some(now) = Channel::read(&now) {
                    base.there = job.hand.look_of(&now);
                }
            }
            Err(ReadError::Forbidden) => {
                let why = "the bot needs Manage Channels to change this channel on Discord";
                store.set_discord_link_problem(linked.id, Some(why)).await?;
            }
            // Discord does not take it, and will not take it next time.
            Err(ReadError::Refused { .. } | ReadError::NotFound) => {}
            Err(err) => return Err(err.into()),
        }
    }
    store.set_discord_link_base(linked.id, &base).await?;
    // Somebody there may have changed it again while this was on its way.
    let now = job.world(|world| world.channels.get(&there).cloned());
    if let (Some(now), Some(linked)) = (now, store.discord_link_channel(linked.id).await?) {
        follow(job, &linked, &now).await?;
    }
    Ok(())
}

async fn difference(job: &Job, there: &Look, wanted: &Look) -> Result<Map<String, Value>, Trouble> {
    let mut about = Map::new();
    if there.name != wanted.name {
        about.insert("name".to_owned(), json!(wanted.name));
    }
    if there.topic != wanted.topic {
        let topic = job.topic_there(wanted.topic.as_deref()).await?;
        about.insert("topic".to_owned(), json!(topic));
    }
    // A category that was made here is not there.
    let parent = parent_there(job, wanted);
    if there.category != wanted.category && (parent.is_some() || wanted.category.is_none()) {
        let parent = parent.map(|id| id.to_string());
        about.insert("parent_id".to_owned(), json!(parent));
    }
    Ok(about)
}

/// While this is held, news of the channel are not compared with what is known.
struct Renaming<'a>(&'a Job, Snowflake);

impl<'a> Renaming<'a> {
    fn of(job: &'a Job, there: Snowflake) -> Self {
        let mut all = job.renaming.lock().expect("nothing panics under this lock");
        all.insert(there);
        Self(job, there)
    }
}

impl Drop for Renaming<'_> {
    fn drop(&mut self) {
        if let Ok(mut all) = self.0.renaming.lock() {
            all.remove(&self.1);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn look(name: &str, topic: &str) -> Look {
        Look {
            name: name.to_owned(),
            topic: Some(topic.to_owned()),
            category: None,
        }
    }

    #[test]
    fn each_field_goes_its_own_way_and_discord_wins() {
        let base = Base {
            there: look("my-room", "a"),
            here: look("My Room", "a"),
        };
        let same = merged(&base, &base.there, &base.here);
        assert_eq!(same, (base.there.clone(), base.here.clone()));
        let (there, here) = merged(&base, &look("my-room", "b"), &look("Hall", "a"));
        assert_eq!((there, here), (look("Hall", "b"), look("Hall", "b")));
        let (there, here) = merged(&base, &look("den", "a"), &look("Hall", "a"));
        assert_eq!((there, here), (look("den", "a"), look("den", "a")));
    }

    #[test]
    fn a_name_is_found_again_however_discord_writes_it() {
        assert_eq!(plain("My  Room!"), plain("my-room"));
        assert_ne!(plain("room 1"), plain("room-2"));
    }
}
