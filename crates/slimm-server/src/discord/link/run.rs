// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A link while it runs: one line of events from Discord and everything beside it.

use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

use slimm_discord::inbound;
use slimm_discord_reader::{Event, Heard, Line, Missed, ReadError};
use tokio::task::JoinSet;

use super::job::Job;
use super::{
    Trouble, catch_up, channels, flood, hooks, hosted, inbound as events, notes, outbound, rights,
    sweep,
};
use crate::discord::import::hand::Stop;
use crate::store::discord_link::{Cursor, LinkState, Side};

const CONFIRM_EVERY: Duration = Duration::from_secs(60);
const RIGHTS_EVERY: Duration = Duration::from_secs(60);
const BLOCKED_EVERY: Duration = Duration::from_secs(5);
/// While a link ends, this often is looked whether anything is left.
const LEFT_EVERY: Duration = Duration::from_millis(500);
/// So many of what was set aside are tried again when rights moved.
const ASIDE_AT_ONCE: i64 = 20;
/// Every so many looks at who wants to be left out, names and accounts are read as well.
const BOOK_EVERY: u32 = 6;
/// Applied events are written down at the latest after this many.
const SAVE_EVERY: u32 = 32;
const TRIES: u32 = 5;
/// The gate's own event: the host changed something about the sync.
const SYNC_UPDATE: &str = "SYNC_UPDATE";

/// Runs until something ends it; the error says what.
pub(super) async fn run(job: Arc<Job>, line: Line) -> Trouble {
    let mut parts = JoinSet::new();
    macro_rules! part {
        ($run:expr) => {{
            let job = job.clone();
            parts.spawn(crate::blocking::boxed(async move { $run(&job).await }));
        }};
    }
    let ear = job.clone();
    parts.spawn(crate::blocking::boxed(
        async move { hear(&ear, line).await },
    ));
    let (listening, sending) = (job.clone(), job.clone());
    parts.spawn(crate::blocking::boxed(async move {
        outbound::listen(listening).await;
        Ok(())
    }));
    parts.spawn(crate::blocking::boxed(async move {
        outbound::run(sending).await
    }));
    part!(channels::run);
    part!(notes::run);
    part!(sweep::run);
    part!(flood::run);
    part!(hooks::watch);
    part!(until_carried_out);
    part!(watch_rights);
    part!(watch_people);
    part!(fetch_emoji);
    part!(fetch_files);
    part!(fetch_pictures);
    part!(hosted::tell_people);
    let watch = job.clone();
    parts.spawn(crate::blocking::boxed(async move { confirm(&watch).await }));
    let ended = async {
        loop {
            match parts.join_next().await {
                Some(Ok(Err(trouble))) => return trouble,
                Some(Ok(Ok(()))) => {}
                Some(Err(err)) => return Trouble::Here(err.into()),
                None => return Trouble::Here(anyhow::anyhow!("nothing of the link runs")),
            }
        }
    };
    tokio::select! {
        trouble = ended => trouble,
        end = job.source.end() => Trouble::There(ReadError::Ended(end)),
    }
}

/// Applies what Discord says, in its order, and remembers how far it came only afterwards.
async fn hear(job: &Arc<Job>, mut line: Line) -> Result<(), Trouble> {
    let store = &job.state.store;
    let mut cursor: Option<Cursor> = None;
    let mut unsaved = 0;
    loop {
        job.waiting.store(line.waiting(), Ordering::Relaxed);
        if line.waiting() == 0 {
            save(job, &cursor, &mut unsaved).await?;
            if let Some(cursor) = &cursor {
                line.has_stored(cursor.seq as u64);
            }
            job.is_hearing.store(false, Ordering::Relaxed);
            // Everything a resumed session held back is applied.
            if cursor.is_some() {
                go_live(job).await?;
            }
        }
        let Some(heard) = line.next().await else {
            return Err(anyhow::anyhow!("the live line to Discord is gone").into());
        };
        job.is_hearing.store(true, Ordering::Relaxed);
        match heard {
            // The word of the host is what counts, and it is asked for it.
            Heard::Shut => hosted::heard(job, None),
            Heard::Fresh {
                session,
                missed,
                may_write,
            } => {
                job.live.send_replace(false);
                *job.fresh_at.lock().expect("nothing panics under this lock") = Instant::now();
                if let Some(may_write) = may_write {
                    job.may_write.store(may_write, Ordering::Relaxed);
                    store.set_discord_link_may_write(job.id, may_write).await?;
                }
                store.set_discord_link_behind(job.id, true).await?;
                let changed = missed.as_ref().map(|it| it.channels.keys().copied());
                let changed = changed.map(Iterator::collect);
                store.restart_discord_link_sweep(changed).await?;
                let mut applying = job.applying.lock().await;
                catch_up_patiently(job, missed.as_ref()).await?;
                applying.tell_all();
                drop(applying);
                let now = Cursor {
                    session: session.id,
                    url: session.url,
                    seq: session.seq as i64,
                };
                store.heard_from_discord(job.id, &now).await?;
                store.set_discord_link_behind(job.id, false).await?;
                line.has_stored(now.seq as u64);
                cursor = Some(now);
                unsaved = 0;
                go_live(job).await?;
            }
            Heard::Said(seq, event, came) => {
                let now = match cursor.as_mut() {
                    Some(now) => now,
                    None => cursor.insert(resumed(job).await?),
                };
                now.seq = seq as i64;
                if let Some(event) = event.as_ref().filter(|event| event.name == SYNC_UPDATE) {
                    hosted::heard(job, Some(&event.data));
                } else if let Some(event) = event {
                    tracing::debug!(seq, name = event.name, "Discord said");
                    apply(job, (&event, came), now).await?;
                    tracing::debug!(seq, "applied");
                }
                unsaved += 1;
                if unsaved >= SAVE_EVERY {
                    save(job, &cursor, &mut unsaved).await?;
                }
            }
        }
    }
}

/// The session the link was started with, which Discord went on with.
async fn resumed(job: &Job) -> anyhow::Result<Cursor> {
    let link = job.state.store.latest_discord_link().await?;
    let cursor = link.filter(|link| link.id == job.id).and_then(|l| l.cursor);
    cursor.ok_or_else(|| anyhow::anyhow!("Discord went on with a session nobody knows"))
}

async fn save(job: &Job, cursor: &Option<Cursor>, unsaved: &mut u32) -> anyhow::Result<()> {
    if let Some(cursor) = cursor.as_ref().filter(|_| *unsaved > 0) {
        job.state.store.heard_from_discord(job.id, cursor).await?;
        *unsaved = 0;
    }
    Ok(())
}

async fn go_live(job: &Job) -> anyhow::Result<()> {
    if !job.live.send_replace(true) {
        let store = &job.state.store;
        store
            .set_discord_link_state(job.id, LinkState::Running, None)
            .await?;
        store.hears_discord(job.id).await?;
        job.news_here.notify_one();
        job.moved();
    }
    Ok(())
}

async fn catch_up_patiently(job: &Arc<Job>, missed: Option<&Missed>) -> Result<(), Trouble> {
    let mut wait = Duration::from_secs(1);
    loop {
        match catch_up::run(job, missed).await {
            Err(Trouble::There(ReadError::Unavailable(why))) => {
                tracing::warn!(why, "reading what was missed on Discord waits");
                tokio::time::sleep(wait).await;
                wait = (wait * 2).min(Duration::from_secs(60));
            }
            other => return other,
        }
    }
}

/// One event that cannot be applied must not stop all that come after it, so after a few
/// tries its message is noted and read again later.
async fn apply(
    job: &Job,
    (event, came): (&Event, Option<Instant>),
    cursor: &Cursor,
) -> Result<(), Trouble> {
    let data = &event.data;
    let id = match event.name.as_str() {
        "MESSAGE_CREATE" | "MESSAGE_UPDATE" | "MESSAGE_DELETE" => inbound::id(&data["id"]),
        _ => inbound::id(&data["message_id"]),
    };
    let mut wait = Duration::from_millis(200);
    let mut tries = 0;
    loop {
        let mut applying = job.applying.lock().await;
        // Reactions have a way of their own, see `may_be_counted`.
        match (event.name.as_str(), id) {
            ("MESSAGE_UPDATE" | "MESSAGE_DELETE", Some(id)) => applying.tell(id),
            ("MESSAGE_DELETE_BULK", _) => {
                let ids = inbound::list(&data["ids"]).iter();
                ids.filter_map(inbound::id).for_each(|id| applying.tell(id));
            }
            _ => {}
        }
        let done = events::apply(job, (event, came), cursor).await;
        drop(applying);
        let trouble = match done {
            Ok(()) => return Ok(()),
            Err(Trouble::There(err @ (ReadError::Ended(_) | ReadError::Token))) => {
                return Err(err.into());
            }
            Err(trouble) => trouble,
        };
        tries += 1;
        tracing::warn!(error = %trouble, event = event.name, tries, "an event of Discord did not fit");
        if tries == TRIES {
            break;
        }
        tokio::time::sleep(wait).await;
        wait *= 3;
    }
    let many = match event.name.as_str() {
        "MESSAGE_DELETE_BULK" => inbound::list(&data["ids"]),
        _ => &[],
    };
    let is_gone = event.name == "MESSAGE_DELETE" || !many.is_empty();
    if let Some(place) = inbound::id(&data["channel_id"]) {
        for id in many.iter().filter_map(inbound::id).chain(id) {
            let store = &job.state.store;
            store.note_from_discord(place, id, is_gone).await?;
        }
    }
    Ok(())
}

/// Ends the link once everything that was to be carried out before is.
async fn until_carried_out(job: &Job) -> Result<(), Trouble> {
    let mut is_ending = job.is_ending.subscribe();
    // The sender is this job's own, so it is never gone.
    let _ = is_ending.wait_for(|is_ending| *is_ending).await;
    loop {
        job.until_live().await;
        if job.state.store.left_before_the_end().await? == (0, 0) {
            return Err(Trouble::Finished);
        }
        job.news_here.notify_one();
        tokio::time::sleep(LEFT_EVERY).await;
    }
}

async fn watch_rights(job: &Job) -> Result<(), Trouble> {
    loop {
        job.until_live().await;
        rights::look_at_all(job).await?;
        let store = &job.state.store;
        if !store.holds_discord_deletes(job.id, Side::Here).await? {
            store.unpark_for_discord().await?;
            job.news_here.notify_one();
        }
        tokio::select! {
            () = job.rights_moved.notified() => {
                job.state.store.hurry_set_aside(ASIDE_AT_ONCE).await?;
            }
            () = tokio::time::sleep(RIGHTS_EVERY) => {}
        }
    }
}

async fn watch_people(job: &Job) -> Result<(), Trouble> {
    loop {
        for _ in 0..BOOK_EVERY {
            job.hand.refresh_blocked().await?;
            tokio::time::sleep(BLOCKED_EVERY).await;
        }
        job.hand.refresh_book().await?;
        // Who asked to be left out is known nowhere, also not here.
        for person in job.state.store.known_on_discord().await? {
            if job.hand.is_blocked(person) {
                job.state.store.forget_on_discord(person).await?;
            }
        }
    }
}

async fn confirm(job: &Job) -> Result<(), Trouble> {
    loop {
        tokio::time::sleep(CONFIRM_EVERY).await;
        // Out of reach is not a refusal.
        if let Err(err @ (ReadError::Ended(_) | ReadError::Token)) = job.source.confirm().await {
            return Err(err.into());
        }
        if *job.live.borrow() && !job.source.is_silent() {
            job.state.store.hears_discord(job.id).await?;
        }
    }
}

/// What a worker beside the messages came to: only an agreement that is over ends the link.
fn sorted(result: Result<(), Stop>) -> Result<(), Trouble> {
    match result {
        Ok(()) => Ok(()),
        Err(Stop::Ended(end)) => Err(ReadError::Ended(end).into()),
        Err(Stop::Token) => Err(ReadError::Token.into()),
        Err(Stop::Here) => Ok(()),
        Err(Stop::Later(why)) => {
            tracing::warn!(?why, "emoji or files of Discord wait");
            Ok(())
        }
    }
}

const AGAIN_AFTER: Duration = Duration::from_secs(30);

async fn fetch_emoji(job: &Job) -> Result<(), Trouble> {
    loop {
        job.new_emoji.notified().await;
        sorted(job.hand.copy_emoji().await)?;
    }
}

/// Never beside a running copy, which fetches the same files.
async fn fetch_files(job: &Job) -> Result<(), Trouble> {
    loop {
        let is_copying = job.is_copying().await?;
        if !is_copying {
            tokio::select! {
                result = job.hand.fetch_files() => sorted(result)?,
                () = until_copying(job) => {}
            }
        }
        tokio::time::sleep(AGAIN_AFTER).await;
    }
}

/// Beside a running copy it is the copy that fetches them.
async fn fetch_pictures(job: &Job) -> Result<(), Trouble> {
    loop {
        if !job.is_copying().await? {
            tokio::select! {
                result = job.hand.fetch_pictures() => sorted(result)?,
                () = until_copying(job) => {}
            }
        }
        tokio::time::sleep(AGAIN_AFTER).await;
    }
}

async fn until_copying(job: &Job) {
    loop {
        tokio::time::sleep(Duration::from_secs(5)).await;
        if job.is_copying().await.unwrap_or(false) {
            return;
        }
    }
}
