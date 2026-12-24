// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Naming a thread, putting it away and locking it.

use std::sync::Arc;

use serde::Deserialize;
use slimm_discord::error::{self, FieldErrors};

use super::caller::Caller;
use super::threads::{Thread, check_name, check_rest, check_slow_mode};
use crate::discord::channel_extras::{ChannelExtras, plain_name};
use crate::discord::extras::SentText;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::view::is_archived;
use crate::http::admin_audit::thread_was_edited;
use crate::http::private_threads::may_be_called;
use crate::hub::Event;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::{Store, ThreadPatch, Turn, now_ms};

/// The fields a thread has beside those of a channel, whose name and slow mode it shares.
#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Wanted {
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    archived: Option<bool>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    locked: Option<bool>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    invitable: Option<bool>,
    #[serde(deserialize_with = "slimm_discord::loose::cut_number")]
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
    async fn allowed(
        &self,
        store: &Store,
        bot: UserId,
        (thread, is_own): (&Thread, bool),
    ) -> Answer<()> {
        let held = store.permissions_in_channel(bot, thread.channel.id).await?;
        if store.manages_threads(bot, thread.channel.id).await? {
            return Ok(());
        }
        let own = self.own;
        let set_for_all = own.invitable.is_some() || own.auto_archive_duration.is_some();
        let for_managers =
            own.locked.is_some() || self.slow_mode.is_some() || thread.is_private() && set_for_all;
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

pub(super) async fn edit(caller: &Caller, thread: &Thread, change: &Change<'_>) -> Answer<()> {
    change.check()?;
    let bot = caller.view.bot();
    let is_own = thread.shown.owner_id == Some(caller.view.ids().user(bot).await?);
    let judged = (thread, is_own);
    change.allowed(caller.view.store(), bot, judged).await?;
    if is_archived(&thread.shown) && change.own.archived != Some(false) {
        let nothing = change.own.archived == Some(true);
        return match nothing {
            true => Ok(()),
            false => Err(error::THREAD_ARCHIVED.into()),
        };
    }
    let own = change.own;
    let native_name = change.name.map(plain_name);
    // Only one that is private has them natively.
    let is_private = thread.is_private();
    let named = native_name.as_deref().filter(|_| is_private);
    if named.is_some_and(|name| !may_be_called(name)) {
        let said = "This name cannot be shown.";
        return Err(FieldErrors::one("name", "BASE_TYPE_BAD", said).into());
    }
    let app = &caller.discord.app;
    let _in_order = app.hub.channel_news().await;
    // From before the rest is read, so that of two changes at once neither undoes the other.
    let turn = app.store.turn().await?;
    change.allowed(turn.store(), bot, judged).await?;
    let extras = turn.store().discord_channel_extras(thread.key()).await?;
    let mut extras = ChannelExtras::read(extras.as_deref());
    keep(&mut extras, change, named.unwrap_or(&thread.channel.name));
    let extras = extras.write();
    let patch = ThreadPatch {
        name: named,
        slow_mode_seconds: change.slow_mode.filter(|_| is_private),
        locked: own.locked,
        invitable: own.invitable.filter(|_| is_private),
        extras: Some((thread.key(), extras.as_deref())),
    };
    store_all(caller, thread, turn, patch).await?;
    note(caller, judged, change, &patch).await
}

fn keep(extras: &mut ChannelExtras, change: &Change<'_>, native_name: &str) {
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
}

/// All of it or, when it would open the thread again and there is no place, nothing.
async fn store_all(
    caller: &Caller,
    thread: &Thread,
    turn: Turn,
    patch: ThreadPatch<'_>,
) -> Answer<()> {
    let (id, app) = (thread.channel.id, &caller.discord.app);
    let stored = app.store.edit_thread(turn, id, patch).await?;
    stored?;
    // Only then, for whoever is told of the thread reads it.
    if patch.name.is_some() || patch.slow_mode_seconds.is_some() {
        let now = app.store.channel(id).await?;
        let now = now.or_unknown(error::UNKNOWN_CHANNEL)?;
        app.hub.publish(Event::ChannelUpdated(Arc::new(now), true));
    }
    app.hub.publish(Event::ThreadChanged { channel_id: id });
    Ok(())
}

/// The same lines in the admin log as for a person who does it over this server's own routes, and
/// one for a public thread that is not the bot's own.
async fn note(
    caller: &Caller,
    (thread, is_own): (&Thread, bool),
    change: &Change<'_>,
    patch: &ThreadPatch<'_>,
) -> Answer<()> {
    let bot = caller.view.bot();
    let of_others = !is_own && !thread.is_private();
    let said = |fields: [(&'static str, bool); 2]| -> Vec<&'static str> {
        let said = fields.into_iter().filter(|(_, said)| *said);
        said.map(|(field, _)| field).collect()
    };
    let (own, name) = (change.own, patch.name.or(change.name));
    let native = said([
        ("name", patch.name.is_some()),
        ("slow_mode_seconds", patch.slow_mode_seconds.is_some()),
    ]);
    let lock = said([
        ("invitable", patch.invitable.is_some()),
        ("locked", patch.locked.is_some()),
    ]);
    let others = said([
        ("name", of_others && change.name.is_some()),
        ("archived", of_others && own.archived.is_some()),
    ]);
    let (app, act) = (&caller.discord.app, (bot, thread.channel.id));
    thread_was_edited(app, act, "channel.update", (patch.name, native)).await;
    thread_was_edited(app, act, "channel.thread_lock", (None, lock)).await;
    thread_was_edited(app, act, "channel.thread_edit", (name, others)).await;
    Ok(())
}
