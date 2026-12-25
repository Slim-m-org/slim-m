// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a Space begins with makes way for what was copied: its unused channel and empty sections.

use super::job::Job;
use crate::hub::Event;
use crate::ids::ChannelId;
use crate::store::discord_import::NewChannelRow;

/// Takes the unused channel this Space began with away once the copy has a text channel everybody
/// sees, and the empty starting sections once it has a channel of any kind that everybody sees.
/// A section is only shown to a member through a channel in it, so channels alone decide.
pub(super) async fn make_way(job: &Job, copied: &[NewChannelRow]) -> anyhow::Result<()> {
    let has_text = has_open_channel(job, copied, Some("text")).await?;
    if has_text {
        close_channel(job).await?;
    }
    if has_text || has_open_channel(job, copied, None).await? {
        close_sections(job).await?;
    }
    Ok(())
}

async fn has_open_channel(
    job: &Job,
    copied: &[NewChannelRow],
    kind: Option<&str>,
) -> anyhow::Result<bool> {
    let store = &job.state.store;
    let wanted = copied.iter().filter(|row| {
        kind.is_none_or(|kind| row.kind == kind) && !row.is_thread && row.private.is_none()
    });
    for row in wanted {
        let id = ChannelId(row.id);
        if store.channel(id).await?.is_some() && !store.channel_restricted(id).await? {
            return Ok(true);
        }
    }
    Ok(false)
}

async fn close_channel(job: &Job) -> anyhow::Result<()> {
    let store = &job.state.store;
    let in_order = job.state.hub.channel_news().await;
    if let Some(id) = store.close_starting_channel(job.guild).await? {
        crate::http::channel_is_gone(&job.state, (id, &[]), true, in_order).await;
        let why = "the empty channel this Space began with was removed";
        job.note("starting_channel", "general", why).await?;
    }
    Ok(())
}

async fn close_sections(job: &Job) -> anyhow::Result<()> {
    let closed = job.state.store.close_starting_sections(job.guild).await?;
    if closed.is_empty() {
        return Ok(());
    }
    job.state.hub.publish(Event::CategoryChanged);
    let why = "the empty section this Space began with was removed";
    for name in closed {
        job.note("starting_section", &name, why).await?;
    }
    Ok(())
}
