// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server on Discord changes: its channels, roles, emoji and people. Rights never follow;
//! what they mean for a channel is decided in `rights`.

use std::collections::HashSet;

use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound;
use slimm_discord::inbound_space::{Channel, Place};
use slimm_discord_reader::{Cursor, ReadError};
use tokio::sync::MutexGuard;

use super::job::Job;
use super::{Trouble, channels, rights, threads};
use crate::admin_alerts::{AlertKind, Notifier};
use crate::arrange::Arrange as _;
use crate::http;
use crate::hub::{Event, RoleChange};
use crate::ids::{ChannelCategoryId, ChannelId, RoleId, UserId};
use crate::store::discord_import::written_at;
use crate::store::discord_link::Arming;
use crate::store::{CategoryUpdate, Removal, RoleChanges, now_ms};

/// An event about a new channel comes within this time.
const JUST_MADE_MS: i64 = 60 * 1000;

pub(super) async fn from_discord(job: &Job, name: &str, data: &Value) -> Result<(), Trouble> {
    match name {
        "CHANNEL_CREATE" | "CHANNEL_UPDATE" => channel(job, data).await,
        "THREAD_CREATE" | "THREAD_UPDATE" => thread(job, data).await,
        "THREAD_LIST_SYNC" => {
            for data in inbound::list(&data["threads"]) {
                thread(job, data).await?;
            }
            Ok(())
        }
        "CHANNEL_DELETE" | "THREAD_DELETE" => {
            let Some(id) = inbound::id(&data["id"]) else {
                return Ok(());
            };
            change(job, |world| world.channels.remove(&id));
            Ok(gone(job, id).await?)
        }
        "GUILD_UPDATE" => {
            change(job, |world| world.set_guild(data));
            job.moved();
            Ok(())
        }
        "GUILD_ROLE_CREATE" | "GUILD_ROLE_UPDATE" => Ok(role(job, &data["role"]).await?),
        "GUILD_ROLE_DELETE" => {
            change(job, |world| world.drop_role(&data["role_id"]));
            job.moved();
            Ok(())
        }
        "WEBHOOKS_UPDATE" => {
            if let Some(channel) = inbound::id(&data["channel_id"]) {
                job.hooks.changed(channel);
            }
            Ok(())
        }
        "GUILD_EMOJIS_UPDATE" => {
            change(job, |world| world.set_emoji(&data["emojis"]));
            job.new_emoji.notify_one();
            Ok(())
        }
        _ => Ok(person(job, name, data).await?),
    }
}

fn change<T>(job: &Job, act: impl FnOnce(&mut super::world::World) -> T) -> T {
    job.refused.forget();
    act(&mut job.world.write().expect("nothing panics under this lock"))
}

async fn person(job: &Job, name: &str, data: &Value) -> anyhow::Result<()> {
    let store = &job.state.store;
    let id = inbound::id(&data["user"]["id"]);
    match (name, id) {
        ("GUILD_MEMBER_ADD" | "GUILD_MEMBER_UPDATE", Some(id)) => {
            job.hears_of(id, Some(data)).await?;
            job.hand.save_member(data).await
        }
        ("GUILD_MEMBER_REMOVE", Some(id)) => {
            job.hears_of(id, None).await?;
            store.discord_person_left(id).await
        }
        ("GUILD_BAN_ADD", _) => banned(job, data, true).await,
        ("GUILD_BAN_REMOVE", Some(id)) => store.unban_discord_person(id).await,
        _ => Ok(()),
    }
}

/// Written down always, and followed only when it is news and the owner chose so.
async fn banned(job: &Job, ban: &Value, is_news: bool) -> anyhow::Result<()> {
    let Some(person) = inbound::id(&ban["user"]["id"]) else {
        return Ok(());
    };
    let store = &job.state.store;
    // Heard before: whoever was let in here again since then stays.
    if job.hand.is_blocked(person) || store.is_banned_on_discord(person).await? {
        return Ok(());
    }
    // Asked first, because whoever is banned there is nobody's account here any more.
    let member = job.hand.member(person);
    job.hand.save_ban(ban).await?;
    if let Some(member) = member.filter(|_| is_news && job.options().follow_bans) {
        follow_ban(job, member).await?;
    }
    // Last, so that a crash before this follows it once more.
    store.banned_on_discord(person).await
}

async fn follow_ban(job: &Job, member: UserId) -> anyhow::Result<()> {
    let Some(by) = job.owner().await? else {
        return Ok(());
    };
    let removal = Removal {
        by,
        reason: Some("Banned on Discord"),
        may_return: false,
    };
    if !http::removed_by_discord(&job.state, member, removal).await? {
        let detail = "Somebody who may administer this Space was banned on Discord. They are still a member here.";
        Notifier::from_state(&job.state)
            .raise(AlertKind::DiscordLink, "ban", detail)
            .await;
    }
    Ok(())
}

/// A new role is made, and one with a new name gets it unless it was renamed here.
async fn role(job: &Job, data: &Value) -> anyhow::Result<()> {
    let Some(there) = inbound::id(&data["id"]) else {
        return Ok(());
    };
    let name_of = |world: &super::world::World| {
        let mut roles = world.guild.roles.iter();
        roles.find(|role| role.id == there).map(|r| r.name.clone())
    };
    let before = job.world(name_of);
    change(job, |world| world.set_role(data));
    let now = job.world(name_of);
    let store = &job.state.store;
    let id = RoleId(there.imported_uuid(Kind::Role, job.hand.key()));
    let guild = job.world(|world| world.guild.clone());
    job.hand.know_names(&guild, &[]);
    if job.hand.place_roles(&guild).await? {
        let change = store.role(id).await?;
        let change = change.map(|role| std::sync::Arc::new(RoleChange::created(&role)));
        job.state.hub.publish(Event::RoleChanged {
            role_id: id,
            change,
        });
    } else if let (Some(before), Some(now)) = (before, now)
        && before != now
        && let Some(here) = store.role(id).await?
        && here.name == before
    {
        let changes = RoleChanges {
            name: Some(&now),
            ..RoleChanges::default()
        };
        // Taken by another role here, it keeps its old name.
        if let Ok(Some(role)) = store.update_role(id, changes).await {
            let change = Some(std::sync::Arc::new(RoleChange::updated(&here, &role)));
            job.state.hub.publish(Event::RoleChanged {
                role_id: id,
                change,
            });
        }
    }
    job.moved();
    Ok(())
}

async fn channel(job: &Job, data: &Value) -> Result<(), Trouble> {
    let Some(mut now) = Channel::read(data) else {
        return Ok(());
    };
    let before = change(job, |world| {
        let before = world.channels.remove(&now.id);
        let last = before.as_ref().and_then(|before| before.last_message);
        now.last_message = now.last_message.max(last);
        world.channels.insert(now.id, now.clone());
        before
    });
    if now.place == Place::Category {
        category(job, before.as_ref(), &now).await?;
    } else {
        settle(job, &now, now_ms() - JUST_MADE_MS).await?;
    }
    // Before the next message is dealt with, which may have been said for fewer people.
    rights::look_at_one(job, now.id).await?;
    job.moved();
    Ok(())
}

async fn category(job: &Job, before: Option<&Channel>, now: &Channel) -> anyhow::Result<()> {
    let store = &job.state.store;
    let id = ChannelCategoryId(now.id.imported_uuid(Kind::Channel, job.hand.key()));
    let here = store.category(id).await?;
    let look = job.hand.look_of(now);
    match (here, before) {
        (Some(here), Some(before)) => {
            let old = job.hand.look_of(before);
            if old.name != look.name
                && here.name == old.name
                && rights::may_name_category(job, now.id, id).await?
            {
                let update = CategoryUpdate {
                    name: Some(&look.name),
                    ..CategoryUpdate::default()
                };
                if store.update_category(id, update).await.is_ok() {
                    job.state.hub.publish(Event::CategoryChanged);
                }
            }
        }
        (None, None) if !store.is_discord_channel_known(now.id).await? => {
            let guild = job.world(|world| world.guild.clone());
            job.hand
                .place(&guild, std::slice::from_ref(now), &[])
                .await?;
            job.state.hub.publish(Event::CategoryChanged);
        }
        _ => {}
    }
    Ok(())
}

async fn thread(job: &Job, data: &Value) -> Result<(), Trouble> {
    let Some(now) = Channel::read(data) else {
        return Ok(());
    };
    change(job, |world| match now.is_archived {
        // Its name and place stay known through the database; only the open ones are kept.
        true => world.channels.remove(&now.id),
        false => world.channels.insert(now.id, now.clone()),
    });
    if let Some(known) = job.channel(now.id).await? {
        channels::follow(job, &known, &now).await?;
    } else if !now.is_archived {
        threads::here(job, now.id).await?;
    }
    Ok(())
}

/// Brings one channel here in line with what it is called there, and makes a new one. One that
/// was made there before `new_since` was hidden from the bot until now.
async fn settle(job: &Job, now: &Channel, new_since: i64) -> Result<(), Trouble> {
    if !matches!(now.place, Place::Text | Place::Voice | Place::Forum) {
        return Ok(());
    }
    if let Some(known) = job.channel(now.id).await? {
        channels::follow(job, &known, now).await?;
        return Ok(());
    }
    let store = &job.state.store;
    match job.making.try_lock() {
        Ok(making) if !store.is_unsettled(now.id).await? => {
            bring(job, now, (new_since, making)).await
        }
        _ => {
            store.leave_unsettled(now.id, new_since).await?;
            // The one that is being made may be done by now, and nobody looks after it again.
            job.channels_moved.notify_one();
            Ok(())
        }
    }
}

/// Whether it was made since then, and not only hidden from the bot.
pub(super) fn is_new(now: &Channel, new_since: i64) -> bool {
    written_at(now.id) >= new_since
}

/// The same for one that may be new here. `making` is held, so that it is none the link is just
/// making.
pub(super) async fn bring(
    job: &Job,
    now: &Channel,
    (new_since, making): (i64, MutexGuard<'_, ()>),
) -> Result<(), Trouble> {
    if let Some(known) = job.channel(now.id).await? {
        channels::follow(job, &known, now).await?;
        return Ok(());
    }
    if channels::meets_one_from_here(job, now).await? {
        return Ok(());
    }
    drop(making);
    if job.state.store.is_discord_channel_known(now.id).await? {
        // A later copy brought it, or it was left out on purpose, or is deleted here.
        for id in channels::arm_all(job).await? {
            if let Some(linked) = job.state.store.discord_link_channel(id).await? {
                super::catch_up::of_one(job, &linked, None).await?;
            }
        }
        return Ok(());
    }
    let (guild, all) = job.world(|world| {
        let parent = now.parent.and_then(|parent| world.channels.get(&parent));
        let all: Vec<_> = parent.into_iter().chain([now]).cloned().collect();
        (world.guild.clone(), all)
    });
    let is_new = is_new(now, new_since);
    job.hand.place(&guild, &all, &[]).await?;
    job.hand.know_names(&guild, &[now.id]);
    let id = ChannelId(now.id.imported_uuid(Kind::Channel, job.hand.key()));
    if let Some(channel) = job.state.store.channel(id).await? {
        let arming = Arming {
            id,
            snowflake: now.id,
            parent: None,
            // Half of it can be older than its name there, which must not look like a change here.
            base: channels::agreed(channels::look_here(&channel)),
        };
        job.state.store.arm_discord_channels(&[arming]).await?;
        if !is_new {
            // The bot sees it only since now, and nobody here was meant to read its past.
            job.state.store.begin_discord_channel_now(id).await?;
        }
        channels::announce(&job.state, id, true).await?;
        if let Some(linked) = job.channel(now.id).await? {
            channels::follow(job, &linked, now).await?;
        }
    }
    Ok(())
}

/// A channel or thread that is no more there.
async fn gone(job: &Job, there: Snowflake) -> anyhow::Result<()> {
    let Some(channel) = job.channel(there).await? else {
        return Ok(());
    };
    let store = &job.state.store;
    store.unlink_discord_channel(channel.id).await?;
    if job.options().follow_channel_deletes {
        let in_order = job.state.hub.channel_news().await;
        let private = store.private_threads_under(channel.id).await?;
        // The last channel of a Space cannot be deleted, and stays.
        if let Ok(is_news) = store.delete_channel(channel.id).await {
            http::channel_is_gone(&job.state, (channel.id, &private), is_news, in_order).await;
        }
    }
    Ok(())
}

/// Everything that may have changed while nobody listened.
pub(super) async fn settle_all(job: &Job) -> Result<(), Trouble> {
    let (guild, mut channels) = job.world(|world| {
        let channels = world
            .channels
            .values()
            .filter(|channel| !channel.is_thread());
        let channels: Vec<Channel> = channels.cloned().collect();
        (world.guild.clone(), channels)
    });
    channels.arrange_by_key(|channel| (channel.place != Place::Category, channel.position));
    let ids: Vec<Snowflake> = channels.iter().map(|channel| channel.id).collect();
    job.hand.know_names(&guild, &ids);
    job.state.store.forget_unsettled().await?;
    if job.hand.place_roles(&guild).await? {
        job.state.hub.publish(Event::RoleChanged {
            role_id: RoleId(guild.id.imported_uuid(Kind::Role, job.hand.key())),
            change: None,
        });
    }
    let link = job.state.store.latest_discord_link().await?;
    let heard_at = link.and_then(|link| link.heard_at).unwrap_or(job.since);
    for channel in &channels {
        match channel.place {
            Place::Category => category(job, None, channel).await?,
            _ => settle(job, channel, heard_at).await?,
        }
    }
    for linked in job.state.store.discord_link_channels().await? {
        let Some(there) = linked.snowflake.filter(|there| !ids.contains(there)) else {
            continue;
        };
        // Not in the list is not enough to call it deleted.
        if linked.parent.is_none()
            && matches!(
                job.source.page(there.0, Cursor::Newest, u64::MAX).await,
                Err(ReadError::NotFound)
            )
        {
            gone(job, there).await?;
        }
    }
    bans(job).await?;
    job.new_emoji.notify_one();
    Ok(())
}

/// Compares the whole list of bans with what is known. What stood in it before the link began
/// is no news, and who is not in it any more was let back in.
async fn bans(job: &Job) -> Result<(), Trouble> {
    // They matter for who is written to there, and to whoever wants them followed here.
    let is_wanted = job.carries_all || job.options().follow_bans;
    if job.is_hosted || !is_wanted {
        return Ok(());
    }
    let store = &job.state.store;
    let notifier = Notifier::from_state(&job.state);
    let mut all = Vec::new();
    let mut after = 0;
    loop {
        let page = match job.source.bans(after).await {
            Ok(page) => page,
            Err(ReadError::Forbidden | ReadError::NotFound) => {
                let detail = "The bot may not read the list of bans on Discord. Bans made while Discord sync was not running are unknown. Give it the permission Ban Members there.";
                notifier.raise(AlertKind::DiscordLink, "bans", detail).await;
                return Ok(());
            }
            Err(err) => return Err(err.into()),
        };
        let ids = page
            .iter()
            .filter_map(|ban| inbound::id(&ban["user"]["id"]));
        let Some(last) = ids.max() else { break };
        after = last.0;
        all.extend(page);
    }
    notifier.resolve(AlertKind::DiscordLink, "bans").await;
    let link = store.latest_discord_link().await?;
    let is_news = link.is_some_and(|link| link.knows_bans);
    for ban in &all {
        banned(job, ban, is_news).await?;
    }
    let banned: HashSet<_> = all
        .iter()
        .filter_map(|ban| inbound::id(&ban["user"]["id"]))
        .collect();
    for person in store.all_banned_on_discord().await? {
        if !banned.contains(&person) {
            store.unban_discord_person(person).await?;
        }
    }
    Ok(store.knows_discord_bans(job.id).await?)
}
