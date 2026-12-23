// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Naming a thread, putting it away and locking it.

use axum::http::Method;
use serde::Deserialize;
use serde_json::json;
use slimm_discord::error::{self, FieldErrors};

use super::caller::Caller;
use super::threads::{Thread, check_name, check_rest, check_slow_mode};
use crate::discord::channel_extras::plain_name;
use crate::discord::extras::SentText;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::native::Native;
use crate::discord::view::is_archived;
use crate::http::admin_audit::thread_was_edited;
use crate::hub::Event;
use crate::permissions::Permissions;
use crate::store::now_ms;

/// The fields a thread has beside those of a channel, whose name and slow mode it shares.
#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Wanted {
    archived: Option<bool>,
    locked: Option<bool>,
    invitable: Option<bool>,
    auto_archive_duration: Option<i64>,
}

/// What a request says of a thread, wherever the field came from.
pub(super) struct Change<'a> {
    pub(super) name: Option<&'a str>,
    pub(super) slow_mode: Option<i64>,
    pub(super) own: &'a Wanted,
}

impl Change<'_> {
    fn check(&self) -> Answer<()> {
        let mut wrong = FieldErrors::default();
        if let Some(name) = self.name {
            check_name(&mut wrong, name);
        }
        check_rest(&mut wrong, self.own.auto_archive_duration);
        check_slow_mode(&mut wrong, self.slow_mode);
        Ok(wrong.done()?)
    }

    /// Whoever made the thread may name it, put it away and take it out; the rest is for those who
    /// manage threads. Anybody who writes there may take out one that is not locked.
    async fn allowed(&self, caller: &Caller, thread: &Thread) -> Answer<()> {
        let (store, bot) = (caller.view.store(), caller.view.bot());
        let held = store.permissions_in_channel(bot, thread.channel.id).await?;
        if store.manages_threads(bot, thread.channel.id).await? {
            return Ok(());
        }
        let own = self.own;
        let set_for_all = own.invitable.is_some() || own.auto_archive_duration.is_some();
        let for_managers =
            own.locked.is_some() || self.slow_mode.is_some() || thread.is_private() && set_for_all;
        let is_own = thread.shown.owner_id == Some(caller.view.ids().user(bot).await?);
        let only_out = own.archived == Some(false)
            && self.name.is_none()
            && own.invitable.is_none()
            && own.auto_archive_duration.is_none();
        let writes = held.contains(Permissions::SEND_MESSAGES);
        match !for_managers && (is_own || only_out) && writes {
            true => Ok(()),
            false => Err(error::MISSING_PERMISSIONS.into()),
        }
    }
}

pub(super) async fn edit(
    caller: &Caller,
    native: &Native,
    thread: &Thread,
    change: &Change<'_>,
) -> Answer<()> {
    change.check()?;
    change.allowed(caller, thread).await?;
    if is_archived(&thread.shown) && change.own.archived != Some(false) {
        let nothing = change.own.archived == Some(true);
        return match nothing {
            true => Ok(()),
            false => Err(error::THREAD_ARCHIVED.into()),
        };
    }
    let id = thread.channel.id;
    let mut body = json!({});
    // Only a channel of its own can have one.
    if let Some(seconds) = change.slow_mode.filter(|_| thread.is_private()) {
        body["slow_mode_seconds"] = json!(seconds);
    }
    let native_name = match (change.name, thread.is_private()) {
        (Some(name), true) => {
            let native_name = plain_name(name);
            body["name"] = json!(native_name);
            native_name
        }
        _ => thread.channel.name.clone(),
    };
    if body != json!({}) {
        let path = format!("/channels/{id}");
        let done = native.done(Method::PATCH, &path, Some(&body)).await;
        done.or_unknown(error::UNKNOWN_CHANNEL)?;
    }
    // In this order, so that one unlocked as it is put away needs no place in between.
    match change.own.archived {
        Some(true) => {
            keep(caller, thread, change, &native_name).await?;
            settings(caller, native, thread, change.own).await?;
        }
        _ => {
            settings(caller, native, thread, change.own).await?;
            keep(caller, thread, change, &native_name).await?;
        }
    }
    note(caller, thread, change).await?;
    // After everything is stored, for whoever is told of the thread reads it then.
    caller
        .discord
        .app
        .hub
        .publish(Event::ThreadChanged { channel_id: id });
    Ok(())
}

/// Locking and what is natively a channel's have their line from the native route.
async fn note(caller: &Caller, thread: &Thread, change: &Change<'_>) -> Answer<()> {
    let bot = caller.view.bot();
    let is_own = thread.shown.owner_id == Some(caller.view.ids().user(bot).await?);
    let mut fields = Vec::new();
    fields.extend(change.name.map(|_| "name"));
    fields.extend(change.own.archived.map(|_| "archived"));
    if !is_own && !thread.is_private() && !fields.is_empty() {
        let app = &caller.discord.app;
        thread_was_edited(app, (bot, thread.channel.id), (change.name, fields)).await;
    }
    Ok(())
}

async fn keep(
    caller: &Caller,
    thread: &Thread,
    change: &Change<'_>,
    native_name: &str,
) -> Answer<()> {
    let mut extras = caller.view.channel_extras(&thread.channel).await?;
    let extra = extras.thread.get_or_insert_default();
    if let Some(name) = change.name {
        extra.name = Some(SentText::new(name, native_name));
    }
    match change.own.archived {
        Some(true) => extra.archived_at = Some(now_ms()),
        Some(false) => extra.archived_at = None,
        None => {}
    }
    if change.own.auto_archive_duration.is_some() {
        extra.rest_minutes = change.own.auto_archive_duration;
    }
    let (store, kept) = (caller.view.store(), extras.write());
    let stored = store.set_thread_extras(thread.channel.id, thread.key(), kept.as_deref());
    stored.await?.map_err(|_| error::TOO_MANY_THREADS.into())
}

/// `locked` and who may bring in others, which are one native change.
async fn settings(caller: &Caller, native: &Native, thread: &Thread, own: &Wanted) -> Answer<()> {
    let id = thread.channel.id;
    let invitable = own.invitable.filter(|_| thread.is_private());
    let locked = match own.locked {
        Some(locked) => locked,
        None if invitable.is_none() => return Ok(()),
        None => caller.view.store().thread_is_locked(id).await?,
    };
    let body = json!({"locked": locked, "invitable": invitable});
    let path = format!("/channels/{id}/thread-lock");
    let done = native.done(Method::PUT, &path, Some(&body)).await;
    done.or_unknown(error::UNKNOWN_CHANNEL)
}
