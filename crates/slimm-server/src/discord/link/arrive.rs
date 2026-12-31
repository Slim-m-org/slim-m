// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tells everybody here about something that came from Discord, as if it was said here.

use std::sync::Arc;

use serde_json::Value;
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;

use super::job::Job;
use super::world::MENTION_EVERYONE;
use crate::http;
use crate::hub::{Event, MessageEvent};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::message_stored::{self, Reach, Shown};
use crate::permissions::Permissions;
use crate::read_announce::advance_and_announce;
use crate::store::now_ms;
use crate::thread_events::notify_reply;

/// What is older than this came after a gap, and nobody's phone rings for it.
const STILL_NEWS_MS: i64 = 10 * 60 * 1000;
const SUPPRESS_NOTIFICATIONS: u64 = 1 << 12;

/// Whom a message means here. What its words look like calls nobody: somebody there who writes
/// a name that a member has here did not mean them.
#[derive(Default)]
pub(super) struct Pings {
    pub reply: Option<UserId>,
    /// Members it names by their account there.
    pub named: Vec<UserId>,
    /// In whose name everybody or a role is pinged.
    pub mass: Option<UserId>,
    /// Its author sent it so that no phone rings.
    is_quiet: bool,
}

impl Pings {
    /// Discord says whom it woke there, and the rights here decide as well.
    pub async fn read(
        job: &Job,
        (channel, value): (ChannelId, &Value),
        author: Option<UserId>,
    ) -> anyhow::Result<Self> {
        let is_reply = value["message_reference"]["type"].as_i64().unwrap_or(0) == 0;
        let answered = inbound::id(&value["referenced_message"]["author"]["id"]);
        let woken = answered.filter(|id| {
            let mentions = inbound::list(&value["mentions"]).iter();
            mentions
                .into_iter()
                .any(|one| inbound::id(&one["id"]) == Some(*id))
        });
        // An answer to somebody here names the webhook there, so its author is looked up.
        let reply = match (is_reply, woken.and_then(|id| job.hand.member(id))) {
            (true, Some(member)) => Some(member),
            (true, None) => answered_here(job, value).await?,
            (false, _) => None,
        };
        let text = value["content"].as_str().unwrap_or("");
        let says_all = text.contains("@everyone") || text.contains("@here");
        let pinged_all = value["mention_everyone"] == true;
        let says_role = !inbound::list(&value["mention_roles"]).is_empty();
        let is_allowed = (pinged_all || says_role) && (!says_all || pinged_all);
        let mass = match (is_allowed, author) {
            (true, Some(author)) => may_ping_all(job, channel, value, author).await?,
            _ => None,
        };
        let is_named = |id: &Snowflake| {
            text.contains(&format!("<@{id}>")) || text.contains(&format!("<@!{id}>"))
        };
        let named = inbound::list(&value["mentions"]).iter();
        let named = named
            .filter_map(|one| inbound::id(&one["id"]))
            .filter(is_named)
            .filter_map(|id| job.hand.member(id));
        let meant: Vec<UserId> = named.clone().chain(reply).collect();
        let sees = match meant.is_empty() {
            true => Vec::new(),
            false => job.state.store.viewers_among(channel, &meant).await?,
        };
        let is_meant = |user: &UserId| Some(*user) != author && sees.contains(user);
        Ok(Self {
            reply: reply.filter(is_meant),
            named: named.filter(is_meant).collect(),
            mass,
            is_quiet: value["flags"].as_u64().unwrap_or(0) & SUPPRESS_NOTIFICATIONS != 0,
        })
    }

    /// Everybody it means by name or as the one it answers.
    pub fn members(&self) -> Vec<UserId> {
        let mut all = self.named.clone();
        all.extend(self.reply.filter(|reply| !self.named.contains(reply)));
        all
    }

    fn reach(&self, author: UserId) -> Reach {
        Reach {
            mass_authority: self.mass,
            reply_ping: self.reply,
            named: self.named.clone(),
            only: self.mass.is_none().then(|| self.members()),
            ..Reach::of(author)
        }
    }
}

/// A message from before the sync: it means whom it means, and nobody is told of it.
pub(super) async fn note_mentions(job: &Job, id: MessageId, pings: &Pings) -> anyhow::Result<()> {
    let store = &job.state.store;
    let Some(message) = store.message(id).await? else {
        return Ok(());
    };
    match message.author_id {
        Some(author) => http::resolve_mentions(&job.state, &message, &pings.reach(author)).await,
        None => Ok(()),
    }
}

async fn answered_here(job: &Job, value: &Value) -> anyhow::Result<Option<UserId>> {
    let Some(there) = inbound::id(&value["message_reference"]["message_id"]) else {
        return Ok(None);
    };
    let Some(pair) = job.state.store.discord_pair_of(there).await? else {
        return Ok(None);
    };
    job.state.store.reply_ping_candidate(pair.message).await
}

async fn may_ping_all(
    job: &Job,
    channel: ChannelId,
    value: &Value,
    author: UserId,
) -> anyhow::Result<Option<UserId>> {
    let store = &job.state.store;
    let here = Permissions::MENTION_EVERYONE;
    let there = inbound::id(&value["author"]["id"]);
    if there.and_then(|id| job.hand.member(id)).is_some() {
        let may = store.has_permission(author, channel, here).await?;
        return Ok(may.then_some(author));
    }
    // Who has no account here is judged by the roles that came with the copy.
    let roles: Vec<_> = inbound::list(&value["member"]["roles"])
        .iter()
        .filter_map(inbound::id)
        .collect();
    let may_there =
        job.world(|world| world.reach.rights(there, &roles, &[]) & MENTION_EVERYONE != 0);
    let sight = store.discord_sight(channel, &[]).await?;
    let as_here =
        |role: &Snowflake| role.imported_uuid(slimm_discord::ids::Kind::Role, job.hand.key());
    let held: Vec<_> = roles.iter().map(as_here).collect();
    let may = may_there && sight.rights(None, &held).contains(here);
    match may {
        true => job.owner().await,
        false => Ok(None),
    }
}

/// Lets a message appear in every open client, and wakes whom it means.
pub(super) async fn announce(
    job: &Job,
    channel: ChannelId,
    id: MessageId,
    pings: &Pings,
) -> anyhow::Result<()> {
    let (store, hub) = (&job.state.store, &job.state.hub);
    let Some(message) = store.message(id).await? else {
        return Ok(());
    };
    let ids = [id];
    let files = store.attachments_for_messages(&ids).await?.into_iter();
    let forwards = store.forwards_for_messages(&ids).await?.into_iter();
    let cards = store.embeds_for_messages(&ids).await?.into_iter();
    let buttons = store.components_for_messages(&ids).await?.into_iter();
    // Nobody's own view: a poll's votes are the same for everybody who did not vote here.
    let nobody = UserId(uuid::Uuid::nil());
    let shown = Shown {
        attachments: files.flat_map(|(_, all)| all).collect(),
        forwarded: forwards.map(|(_, one)| one).next(),
        poll: store.poll_for_message(id, nobody).await?,
        embeds: cards.flat_map(|(_, all)| all).collect(),
        components: buttons.flat_map(|(_, all)| all).collect(),
        ..Shown::default()
    };
    hub.wait_for_publish_headroom().await;
    let Some(author) = message.author_id else {
        message_stored::show(hub, message, shown);
        return Ok(());
    };
    let reach = pings.reach(author);
    http::resolve_mentions(&job.state, &message, &reach).await?;
    if pings.is_quiet || now_ms() - message.created_at >= STILL_NEWS_MS {
        message_stored::show(hub, message, shown);
        notify_reply(store, hub, channel).await;
        return Ok(());
    }
    if store.is_member(author).await? {
        // Whoever writes on Discord has read what is here up to that.
        let read = advance_and_announce(store, hub, author, channel, message.seq.0).await;
        if let Err(err) = read {
            tracing::warn!(error = %err, "a read marker did not follow a message from Discord");
        }
    }
    // Whoever wants to be told of every message is told of this one too.
    let reach = Reach {
        only: None,
        ..reach
    };
    let told = (store, hub, &job.state.push);
    message_stored::announce(told, message, shown, reach).await;
    Ok(())
}

/// Other words, or other cards.
pub(super) async fn announce_edit(
    job: &Job,
    channel: ChannelId,
    id: MessageId,
    op_seq: i64,
) -> anyhow::Result<()> {
    let store = &job.state.store;
    let Some(message) = store.message(id).await? else {
        return Ok(());
    };
    let forwarded = store.forwards_for_messages(&[id]).await?.into_iter().next();
    let embeds = store.embeds_for_messages(&[id]).await?.into_iter().next();
    let hub = &job.state.hub;
    hub.wait_for_publish_headroom().await;
    hub.publish(Event::Message(MessageEvent::Edited {
        message: Arc::new(message),
        op_seq,
        forwarded: forwarded.map(|(_, summary)| Arc::new(summary)),
        call: None,
        lookups: Arc::default(),
    }));
    hub.publish(Event::Message(MessageEvent::EmbedsChanged {
        channel_id: channel,
        message_id: id,
        embeds: Arc::new(embeds.map(|(_, all)| all).unwrap_or_default()),
    }));
    Ok(())
}

pub(super) async fn announce_pin(
    job: &Job,
    (channel, message): (ChannelId, MessageId),
    is_on: bool,
) {
    let event = match is_on {
        true => MessageEvent::Pinned {
            channel_id: channel,
            message_id: message,
            pinned_by: None,
            pinned_at: now_ms(),
        },
        false => MessageEvent::Unpinned {
            channel_id: channel,
            message_id: message,
        },
    };
    job.state.hub.publish(Event::Message(event));
}

pub(super) async fn announce_votes(
    job: &Job,
    channel: ChannelId,
    message: MessageId,
) -> anyhow::Result<()> {
    if let Some(outcome) = job.state.store.poll_outcome(message).await? {
        job.state
            .hub
            .publish(Event::Message(MessageEvent::PollVoted {
                channel_id: channel,
                message_id: message,
                options: outcome.tally,
                runoff: outcome.runoff,
                version: outcome.version,
                cast: None,
                ended_at: None,
            }));
    }
    Ok(())
}
