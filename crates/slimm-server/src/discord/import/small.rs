// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Short threads of a file, many in one write. A workspace has a thread for every tenth message
//! or so, and waiting for the disk after each took longer than everything else together.

use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord_reader::Cursor;

use super::job::{Job, Stop};
use super::walk::{self, PAGE, Read, Trouble};
use super::words;
use crate::ids::ChannelId;
use crate::store::discord_import::{ChannelRow, ChannelState, Page};

/// Others wait to write for as long as one group takes.
pub(super) const AT_ONCE: usize = 25;

/// Those that fit into one page and of which nothing is here yet, and all others.
pub(super) fn apart(job: &Job, open: Vec<ChannelRow>) -> (Vec<ChannelRow>, Vec<ChannelRow>) {
    let is_small = |channel: &ChannelRow| {
        channel.is_thread()
            && channel.state == ChannelState::Waiting
            && channel.before.is_none()
            && channel.channel_id.is_some()
            && (1..PAGE as i64 - 1).contains(&channel.expected)
    };
    match job.source.is_live() {
        true => (Vec::new(), open),
        false => open.into_iter().partition(is_small),
    }
}

struct Ready<'a> {
    channel: &'a ChannelRow,
    channel_id: ChannelId,
    oldest: Snowflake,
    read: Read,
}

/// The one page of a thread; `None` when there is less or more than was counted.
async fn whole<'a>(job: &Job, channel: &'a ChannelRow) -> Result<Option<Ready<'a>>, Trouble> {
    let Some(channel_id) = channel.channel_id else {
        return Ok(None);
    };
    let before = Cursor::Before(walk::newest_of(job, channel).await?.0 + 1);
    let page = words::page(job, (channel.snowflake, before), channel.expected as u64).await?;
    let oldest = page.iter().filter_map(|m| inbound::id(&m["id"])).min();
    let oldest = oldest.filter(|_| page.len() as i64 == channel.expected);
    Ok(oldest.map(|oldest| Ready {
        channel,
        channel_id,
        oldest,
        read: walk::read(job, &page),
    }))
}

pub(super) async fn copy(job: &Job, channels: &[ChannelRow]) -> Result<(), Stop> {
    let mut ready = Vec::with_capacity(channels.len());
    for channel in channels {
        match whole(job, channel).await? {
            Some(page) => ready.push(page),
            None => walk::one(job, channel).await?,
        }
    }
    write(job, &ready).await?;
    for page in &ready {
        let result = walk::pins(job, page.channel).await;
        walk::settle(job, page.channel, result).await?;
    }
    Ok(())
}

async fn write(job: &Job, ready: &[Ready<'_>]) -> anyhow::Result<()> {
    let _turn = job.writing.lock().await;
    let pages: Vec<_> = ready
        .iter()
        .map(
            |Ready {
                 channel,
                 channel_id,
                 oldest,
                 read,
             }| {
                let page = Page {
                    import: job.id,
                    key: &job.key,
                    guild: job.guild,
                    channel: channel.snowflake,
                    channel_id: *channel_id,
                    messages: &read.messages,
                    people: &read.people,
                    before: Some(*oldest),
                    is_last: true,
                    notes: &read.notes,
                    uneven: &read.uneven,
                };
                (page, walk::accounts(job, &read.messages))
            },
        )
        .collect();
    let pages: Vec<_> = pages.iter().map(|(page, known)| (page, known)).collect();
    let written = job.state.store.write_discord_pages(&pages).await?;
    for Ready { read, .. } in ready {
        walk::remember(job, &read.people, &written.people);
    }
    if ready
        .iter()
        .any(|page| page.read.messages.iter().any(|m| !m.files.is_empty()))
    {
        job.new_files.notify_waiters();
    }
    Ok(())
}
