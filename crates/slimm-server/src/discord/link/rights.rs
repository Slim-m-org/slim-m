// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Closes a direction of a channel while more people would read there than where it was said.

use std::collections::HashMap;
use std::sync::atomic::Ordering;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

use slimm_discord::ids::Snowflake;

use super::channels;
use super::job::Job;
use super::readers::Both;
use super::world::MANAGE_WEBHOOKS;
use crate::admin_alerts::{AlertKind, Notifier};
use crate::ids::ChannelCategoryId;
use crate::store::discord_link::{LinkedChannel, Side, Sight};

const UNSEEN: &str = "the bot does not see this channel on Discord";
const MORE_HERE: &str = "more people can read this channel here than on Discord";
const NO_WEBHOOKS: &str = "the bot needs Manage Webhooks in this channel on Discord";
const MORE_THERE: &str = "more people can read this channel on Discord than here";

/// Whether what `from` says in a channel may cross now, by the rights as they are now.
pub(super) async fn is_open_now(
    job: &Job,
    channel: &LinkedChannel,
    from: Side,
) -> anyhow::Result<bool> {
    let is_wanted = match from {
        Side::Discord => channel.mode.comes_in(),
        Side::Here => channel.mode.goes_out(),
    };
    if !is_wanted {
        return Ok(false);
    }
    let head = match channel.parent {
        Some(parent) => job.state.store.discord_link_channel(parent).await?,
        None => Some(channel.clone()),
    };
    match head {
        // It is still to be made there, and what is said for fewer people never waits for that.
        Some(head) if head.snowflake.is_none() => {
            Ok(!head.is_shut && !job.state.store.channel_restricted(head.id).await?)
        }
        Some(head) => Ok(look(job, &head, from).await?.is_none()),
        None => Ok(false),
    }
}

/// Whether the name and topic it has on Discord may appear here, whatever its mode is.
pub(super) async fn may_be_named(job: &Job, channel: &LinkedChannel) -> anyhow::Result<bool> {
    let head = match channel.parent {
        Some(parent) => job.state.store.discord_link_channel(parent).await?,
        None => Some(channel.clone()),
    };
    match head {
        Some(head) => Ok(look(job, &head, Side::Discord).await?.is_none()),
        None => Ok(false),
    }
}

/// The same for a category.
pub(super) async fn may_name_category(
    job: &Job,
    there: Snowflake,
    here: ChannelCategoryId,
) -> anyhow::Result<bool> {
    let Some(named) = people_named(job, there) else {
        return Ok(false);
    };
    let sight = job
        .state
        .store
        .discord_sight_of_category(here, &named)
        .await?;
    Ok(is_open(job, (there, &sight), Side::Discord))
}

/// Every channel, both ways, after something moved. Threads follow their channel.
pub(super) async fn look_at_all(job: &Job) -> anyhow::Result<()> {
    for channel in job.state.store.discord_link_channels().await? {
        if channel.parent.is_none() && channel.snowflake.is_some() {
            let why = look(job, &channel, Side::Discord).await?;
            look(job, &channel, Side::Here).await?;
            if why.is_none() && channel.closed_in.is_some() {
                named_since(job, &channel).await?;
            }
        }
    }
    Ok(())
}

/// It was opened a moment ago, and may have got another name there while it was closed.
async fn named_since(job: &Job, was: &LinkedChannel) -> anyhow::Result<()> {
    let linked = job.state.store.discord_link_channel(was.id).await?;
    let now = was.snowflake;
    let now = now.and_then(|there| job.world(|world| world.channels.get(&there).cloned()));
    match (linked, now) {
        (Some(linked), Some(now)) => channels::follow(job, &linked, &now).await,
        _ => Ok(()),
    }
}

/// One channel of Discord, right after its rules changed.
pub(super) async fn look_at_one(job: &Job, there: Snowflake) -> anyhow::Result<()> {
    if let Some(channel) = job.channel(there).await? {
        look(job, &channel, Side::Discord).await?;
        look(job, &channel, Side::Here).await?;
    }
    Ok(())
}

/// Channels in which Discord refused what its own rules seem to allow. That holds for a while,
/// or until something about them changes on either side.
#[derive(Default)]
pub(super) struct Refused(Mutex<HashMap<Snowflake, Instant>>);

const REFUSED_FOR: Duration = Duration::from_secs(10 * 60);

impl Refused {
    fn channels(&self) -> MutexGuard<'_, HashMap<Snowflake, Instant>> {
        self.0.lock().expect("nothing panics under this lock")
    }

    fn holds(&self, channel: Snowflake) -> bool {
        let at = self.channels().get(&channel).copied();
        at.is_some_and(|at| at.elapsed() < REFUSED_FOR)
    }

    pub fn forget(&self) {
        self.channels().clear();
    }
}

/// Discord refused to let the bot write there.
pub(super) async fn may_not_write(job: &Job, channel: &LinkedChannel) -> anyhow::Result<()> {
    let head = channel.parent.unwrap_or(channel.id);
    if let Some(head) = job.state.store.discord_link_channel(head).await? {
        if let Some(there) = head.snowflake {
            job.refused.channels().insert(there, Instant::now());
        }
        write_down(job, (&head, Side::Here), Some(NO_WEBHOOKS)).await?;
    }
    Ok(())
}

/// Why the direction is closed, if it is. What is new is written down and told.
async fn look(job: &Job, head: &LinkedChannel, from: Side) -> anyhow::Result<Option<&'static str>> {
    let why = why_closed(job, head, from).await?;
    write_down(job, (head, from), why).await?;
    // Only now: a crash before this leaves the doubt, and that is the safe side.
    if from == Side::Here {
        let store = &job.state.store;
        store.compared_discord_rules(head.id, head.rules).await?;
    }
    Ok(why)
}

async fn write_down(
    job: &Job,
    (head, from): (&LinkedChannel, Side),
    why: Option<&'static str>,
) -> anyhow::Result<()> {
    // One that was closed before it was made there has no reason written down.
    let (before, was_shut) = match from {
        Side::Discord => (&head.closed_in, false),
        Side::Here => (&head.closed_out, head.is_shut),
    };
    if before.as_deref() == why && (why.is_some() || !was_shut) {
        return Ok(());
    }
    let store = &job.state.store;
    let is_news = match why {
        Some(why) => store.close_discord_link_channel(head.id, from, why).await?,
        None => store.open_discord_link_channel(head.id, from).await?,
    };
    if is_news {
        // What the sync does with a channel is part of what clients know of it.
        channels::announce(&job.state, head.id, false).await?;
    }
    // The list of channels says that no answers can go there; it needs no alarm for each.
    let is_told = is_news && (job.carries_all || from == Side::Discord);
    let channel = store.channel(head.id).await?;
    if let Some(channel) = channel.filter(|_| is_told) {
        let way = match from {
            Side::Discord => "from Discord",
            Side::Here => "to Discord",
        };
        let subject = format!("#{} {way}", channel.name);
        let notifier = Notifier::from_state(&job.state);
        match why {
            Some(why) => {
                let detail = format!("Nothing is carried {way} in #{}: {why}.", channel.name);
                notifier
                    .raise(AlertKind::DiscordLink, &subject, &detail)
                    .await;
            }
            None => notifier.resolve(AlertKind::DiscordLink, &subject).await,
        }
    }
    Ok(())
}

/// The people that the rules of a channel there speak of. `None` when the bot does not see it.
fn people_named(job: &Job, there: Snowflake) -> Option<Vec<Snowflake>> {
    job.world(|world| {
        let channel = world.channels.get(&there)?;
        let people = channel.rules.iter().filter(|rule| !rule.is_role);
        Some(people.map(|rule| rule.target).collect())
    })
}

fn is_open(job: &Job, (there, here): (Snowflake, &Sight), from: Side) -> bool {
    job.world(|world| {
        Both {
            reach: &world.reach,
            roles_there: &world.roles,
            rules: world.rules(there),
            guild: job.guild(),
            here,
            key: job.hand.key(),
        }
        .is_open(from)
    })
}

async fn why_closed(
    job: &Job,
    head: &LinkedChannel,
    from: Side,
) -> anyhow::Result<Option<&'static str>> {
    let Some(there) = head.snowflake else {
        // Not made there yet: nothing goes before it is.
        return Ok(None);
    };
    let Some(named) = people_named(job, there) else {
        return Ok(Some(UNSEEN));
    };
    // Whoever sends an answer there knows who reads it; what matters is whether the bot can.
    if from == Side::Here && !job.carries_all {
        let is_able = job.may_write.load(Ordering::Relaxed)
            && !job.refused.holds(there)
            && job.world(|world| world.bot_may(there, MANAGE_WEBHOOKS));
        return Ok((!is_able).then_some(NO_WEBHOOKS));
    }
    let sight = job.state.store.discord_sight(head.id, &named).await?;
    Ok(match (is_open(job, (there, &sight), from), from) {
        (true, _) => None,
        (false, Side::Discord) => Some(MORE_HERE),
        (false, Side::Here) => Some(MORE_THERE),
    })
}
