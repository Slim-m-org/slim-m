// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Taking a copied server out again: channels, messages, roles, emoji, people and files. What
//! members wrote here or claimed as theirs stays, and so does whatever they need to see it.

use std::sync::Arc;
use std::time::Duration;

use slimm_discord::ids::Kind;

use super::{Imports, Refusal};
use crate::hub::Event;
use crate::ids::{EmojiId, UserId};
use crate::message_removed::RemovedMessages;
use crate::state::AppState;
use crate::store::discord_import::{Cleared, Copied, Removal, Removed};

/// Everybody connected hears of each message that goes from a channel that stays.
const BETWEEN_BLOCKS: Duration = Duration::from_millis(200);
/// Others wait to write for as long as one group of threads takes.
const THREADS_AT_ONCE: usize = 25;
/// Leaves room for them between two groups.
const BETWEEN_THREADS: Duration = Duration::from_millis(5);
const TRY_AGAIN_AFTER: Duration = Duration::from_secs(30);
/// How many names of what stayed are kept to be shown.
const NAMES_SHOWN: usize = 200;

impl Imports {
    /// Begins to remove the last copied server, whose name the administrator typed.
    pub async fn remove(&self, state: &AppState, by: UserId, name: &str) -> Result<(), Refusal> {
        // Held so that no copy is at its last step, and none begins meanwhile.
        let _stopping = self.0.stopping.lock().await;
        let _live = self.0.live.lock().await;
        let store = &state.store;
        let server = store.copied_discord_server().await?;
        let (guild, known, _) = server.ok_or(Refusal::Conflict("nothing copied is here"))?;
        if name.trim() != known.trim() {
            return Err(Refusal::Conflict(
                "that is not the name of the copied server",
            ));
        }
        let turn = self.turn_to_write(state).await?;
        let server = (guild, known.as_str());
        if !store.begin_discord_removal(turn, by, server).await? {
            return Err(Refusal::Conflict(
                "a copy is not finished, or it is being removed already",
            ));
        }
        super::tell::open_apps(state);
        spawn(state.clone());
        Ok(())
    }

    /// The removal that goes on, or the last one.
    pub async fn removal(&self, state: &AppState) -> anyhow::Result<Option<Removal>> {
        state.store.discord_removal().await
    }
}

/// Goes on until it is done; every step finds what is left.
pub(super) fn spawn(state: AppState) {
    crate::sleep::work::spawn("discord_import", async move {
        while let Err(err) = run(&state).await {
            tracing::error!(error = %err, "a copied Discord server is not removed yet, trying again");
            tokio::time::sleep(TRY_AGAIN_AFTER).await;
        }
    });
}

async fn run(state: &AppState) -> anyhow::Result<()> {
    let store = &state.store;
    let Some(removal) = store.discord_removal().await? else {
        return Ok(());
    };
    if removal.finished_at.is_some() {
        return Ok(());
    }
    state.discord_links.stop_for_removal(state).await?;
    // First, or words that somebody claimed would still pass for nobody's.
    super::sweep(state).await?;
    let mut done = removal.done.clone();
    let key = store.discord_key().await?;
    // Counted again from the start: a channel that stays is looked at again after a restart.
    (done.channels_kept, done.roles_kept) = (0, 0);
    done.kept.clear();
    reopen_start(state, removal.guild).await?;
    let copied = store.copied_discord_channels(removal.guild).await?;
    let threads = copied.partition_point(|channel| channel.is_thread);
    let left = threads_out(state, &key, &copied[..threads], &mut done).await?;
    for channel in left.iter().chain(&copied[threads..]) {
        let in_order = state.hub.channel_news().await;
        let is_closed = store.close_copied_channel(&key, channel.id).await?;
        if is_closed {
            crate::http::channel_is_gone(state, (channel.id, &[]), true, in_order).await;
            take_out(state, channel, &mut done).await?;
            done.channels += 1;
        } else {
            drop(in_order);
            empty(state, channel, &mut done).await?;
            store
                .keep_copied_channel(channel, removal.started_at)
                .await?;
            done.channels_kept += 1;
            keep_name(&mut done, format!("#{}", channel.name));
        }
        store.note_discord_removal(&done).await?;
    }
    spaces_and_roles(state, removal.guild, &mut done).await?;
    emoji(state, removal.guild, &mut done).await?;
    store.remove_copied_sounds(removal.guild).await?;
    store.note_discord_removal(&done).await?;
    people(state, removal.guild, &mut done).await?;
    store.count_copied_emoji().await?;
    crate::profile_sweep::drop_unused_post_pictures(store, &state.media).await?;
    store.note_discord_removal(&done).await?;
    super::banner::take_out(state, removal.guild).await?;
    store.end_discord_removal(removal.guild).await?;
    store.forget_discord_numbers();
    // Members' apps ask again whether there is still an old account to claim, and for the banner.
    state.hub.publish(Event::SpaceSettingsChanged);
    super::tell::open_apps(state);
    Ok(())
}

/// Before anything goes, so that the Space is never without a channel.
async fn reopen_start(state: &AppState, guild: i64) -> anyhow::Result<()> {
    let store = &state.store;
    // Before the channel, which goes back into its section.
    if store.reopen_starting_sections(guild).await? {
        state.hub.publish(Event::CategoryChanged);
    }
    let _in_order = state.hub.channel_news().await;
    let Some(id) = store.reopen_starting_channel(guild).await? else {
        return Ok(());
    };
    if let Some(channel) = store.channel(id).await? {
        let restricted = store.channel_restricted(id).await?;
        let news = Event::ChannelCreated(Arc::new(channel), restricted);
        state.hub.publish(news);
    }
    Ok(())
}

fn keep_name(done: &mut Removed, name: String) {
    if done.kept.len() < NAMES_SHOWN {
        done.kept.push(name);
    }
}

/// Threads that nobody here uses, many in one write: there can be a hundred thousand, and each
/// by itself waits for the disk several times. Returns those that need more care.
async fn threads_out(
    state: &AppState,
    key: &[u8; 32],
    mut threads: &[Copied],
    done: &mut Removed,
) -> anyhow::Result<Vec<Copied>> {
    let store = &state.store;
    let mut left = Vec::new();
    while !threads.is_empty() {
        let some = &threads[..threads.len().min(THREADS_AT_ONCE)];
        state.hub.wait_for_publish_headroom().await;
        let in_order = state.hub.channel_news().await;
        let taken = store.take_out_copied_threads(key, some).await;
        if taken.as_ref().is_err_and(is_still_named) {
            left.extend_from_slice(some);
            threads = &threads[some.len()..];
            continue;
        }
        let taken = taken?;
        for &channel_id in &taken.gone {
            crate::http::end_module_rooms(state, channel_id);
            state.hub.publish(Event::ChannelDeleted { channel_id });
        }
        drop(in_order);
        threads = &threads[taken.looked_at..];
        done.channels += taken.gone.len() as i64;
        cleared(state, taken.cleared, done).await?;
        left.extend(taken.left);
        tokio::time::sleep(BETWEEN_THREADS).await;
    }
    Ok(left)
}

/// Tells of messages that are gone and frees their files.
async fn cleared(state: &AppState, cleared: Cleared, done: &mut Removed) -> anyhow::Result<()> {
    done.messages += cleared.messages as i64;
    state.hub.wait_for_publish_headroom().await;
    RemovedMessages::out_of_sight(cleared.freed, cleared.cascade)
        .announce(&state.store, &state.hub, &state.media)
        .await;
    state.store.note_discord_removal(done).await
}

/// Everything of a channel nobody sees any more, and then the channel.
async fn take_out(state: &AppState, channel: &Copied, done: &mut Removed) -> anyhow::Result<()> {
    let store = &state.store;
    loop {
        let some = store.clear_copied_channel(channel.id).await?;
        if some.messages == 0 {
            break;
        }
        cleared(state, some, done).await?;
    }
    is_done(store.forget_copied_channel(channel).await, "a channel")?;
    Ok(())
}

/// The messages of a channel that stays, but for those of members and of people who claimed theirs.
async fn empty(state: &AppState, channel: &Copied, done: &mut Removed) -> anyhow::Result<()> {
    let store = &state.store;
    let key = store.discord_key().await?;
    let mut after = i64::MIN;
    while let Some((last, found)) = store
        .unclaimed_copied_messages(&key, channel.id, after)
        .await?
    {
        after = last;
        for (id, has_thread) in found {
            if has_thread {
                for hex in store.blank_copied_message(channel.id, id).await? {
                    crate::blobs::release(store, &state.media, &hex).await;
                }
                continue;
            }
            state.hub.wait_for_publish_headroom().await;
            let gone = store.erase_discord_message(channel.id, id).await?;
            RemovedMessages::one((channel.id, id), gone)
                .announce(store, &state.hub, &state.media)
                .await;
            done.messages += 1;
        }
        store.note_discord_removal(done).await?;
        tokio::time::sleep(BETWEEN_BLOCKS).await;
    }
    Ok(())
}

async fn spaces_and_roles(state: &AppState, guild: i64, done: &mut Removed) -> anyhow::Result<()> {
    let store = &state.store;
    for category in store.empty_copied_categories(guild).await? {
        is_done(store.forget_copied_category(category).await, "a category")?;
    }
    state.hub.publish(Event::CategoryChanged);
    for (role, name, is_held) in store.copied_roles(guild).await? {
        if is_held {
            done.roles_kept += 1;
            keep_name(done, format!("@{name}"));
            continue;
        }
        if store.delete_role(role).await.is_ok() {
            store.forget_discord_number(Kind::Role, role.0).await?;
            done.roles += 1;
        }
    }
    state.hub.publish(Event::RoleChanged {
        role_id: store.imported_everyone_role().await?,
        change: None,
    });
    Ok(())
}

async fn emoji(state: &AppState, guild: i64, done: &mut Removed) -> anyhow::Result<()> {
    let store = &state.store;
    for (_, id, _) in store.discord_emoji(Some(guild)).await? {
        if store.delete_custom_emoji(EmojiId(id)).await?.is_some() {
            done.emoji += 1;
        }
        store.forget_discord_number(Kind::Emoji, id).await?;
    }
    Ok(())
}

async fn people(state: &AppState, guild: i64, done: &mut Removed) -> anyhow::Result<()> {
    let store = &state.store;
    let mut after = UserId(uuid::Uuid::nil());
    loop {
        let some = store.unneeded_copied_people(guild, after).await?;
        let Some(last) = some.last() else {
            return Ok(());
        };
        after = UserId(*last);
        let mut gone = Vec::new();
        if is_done(store.forget_copied_people(&some).await, "people")? {
            gone = some;
        } else {
            for one in some {
                if is_done(store.forget_copied_people(&[one]).await, "a person")? {
                    gone.push(one);
                }
            }
        }
        done.people += gone.len() as i64;
        let _guard = state.media.profile_guard().await;
        for user in gone {
            let user = UserId(user).to_string();
            state.media.delete_avatar(&user).await?;
        }
    }
}

/// Whether something else in the database still names what should go.
fn is_still_named(err: &anyhow::Error) -> bool {
    err.downcast_ref::<sqlx::Error>()
        .and_then(sqlx::Error::as_database_error)
        .is_some_and(sqlx::error::DatabaseError::is_foreign_key_violation)
}

/// Whether a step worked. One that never will, because something else in the database still names
/// what should go, is left out, or the removal would try it for ever. Nobody sees what stays then.
fn is_done(result: anyhow::Result<()>, what: &str) -> anyhow::Result<bool> {
    let Err(err) = result else { return Ok(true) };
    if !is_still_named(&err) {
        return Err(err);
    }
    tracing::error!(error = %err, what, "something copied from Discord stays, because something else still names it");
    Ok(false)
}
