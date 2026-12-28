// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files, several at once, streamed to disk, stored in groups and hung on messages that are there already.

use std::collections::HashSet;
use std::sync::Arc;
use std::time::Duration;

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound::{self, From as Origin, Message};
use slimm_discord_reader::ReadError;
use tokio::sync::watch;
use tokio::task::JoinSet;
use tokio::time::Instant;

use super::job::{Job, Stop, tally};
use super::pace::Pace;
use super::patience::WaitingFor;
use super::problem::{DISCORD_AWAY, DISK_FULL, Problem};
use crate::http::storage_room::{Incoming, reserve_room};
use crate::media::{self, PreparedAttachment, Reservation, StreamError};
use crate::store::discord_import::{Note, OpenFile, StoredFile};

/// Files stored in one step, which waits for the disk once.
const STORED_AT_ONCE: usize = 32;
/// Fetched files that wait for their step; they are on disk, and closed.
const HELD_AT_MOST: usize = 64;
pub(super) const BATCH: i64 = 64;
const TRIES: i64 = 3;
/// Between two tries while Discord refuses every file and messages are still read.
const SHUT_OUT_REST: Duration = Duration::from_secs(60);
/// Nobody watches a copy that does nothing for longer than this.
pub(super) const LONGEST_REST: Duration = Duration::from_secs(5 * 60);
pub(super) const SHUT_OUT: &str =
    "Discord refuses to hand out more files for now; go on later, nothing is lost";

/// Slack's answer to a link that ran out and to one that was withdrawn is the same.
const RAN_OUT: &str = "the link in the export has expired. Make a new export and copy again";

/// A fetched file, on disk under a name of its own.
struct Fetched {
    id: i64,
    file: PreparedAttachment,
    sha256: Vec<u8>,
    size: i64,
    content_type: &'static str,
    filename: String,
    /// Held until its row counts.
    room: Reservation,
}

enum Outcome {
    Fetched(Box<Fetched>),
    /// Not this file's fault, so it is no try of its own.
    Refused(Duration),
    /// It got no whole answer in time.
    Slow,
    Failed,
}

/// What goes on at the same time.
pub(super) struct Files {
    pub job: Arc<Job>,
    /// Those of a number in here are not begun again.
    busy: HashSet<i64>,
    pace: Pace,
    fetching: JoinSet<(i64, Instant, Result<Outcome, Stop>)>,
    ready: Vec<Fetched>,
    storing: JoinSet<Result<Vec<i64>, Stop>>,
    /// Whether all messages are here, so that nothing more will be asked for.
    last: watch::Receiver<bool>,
}

/// Fetches until `last` says that no more will be asked for and none is left.
pub(super) async fn copy(job: Arc<Job>, mut last: watch::Receiver<bool>) -> Result<(), Stop> {
    let mut files = Files {
        job: job.clone(),
        busy: HashSet::new(),
        pace: Pace::default(),
        fetching: JoinSet::new(),
        ready: Vec::new(),
        storing: JoinSet::new(),
        last: last.clone(),
    };
    if job.options.files_that_fit {
        return super::files_that_fit::copy(&mut files, last).await;
    }
    let mut after = 0;
    loop {
        let waiting = job.new_files.notified();
        let is_last = *last.borrow();
        let open = job.state.store.open_discord_files(after, BATCH).await?;
        let is_empty = open.is_empty();
        for file in open {
            after = file.id;
            files.begin(file).await?;
            if files.is_shut_out() {
                // Not before all messages are here: this would end their reading as well.
                if *last.borrow() {
                    return Err(Stop::Later(Problem::new(DISCORD_AWAY, SHUT_OUT)));
                }
                let is_last = last.wait_for(|is_last| *is_last);
                tokio::time::timeout(SHUT_OUT_REST, is_last).await.ok();
            }
        }
        if !is_empty || files.step().await? {
            continue;
        }
        if after > 0 {
            // From the start once more: a file to be tried again kept its old number.
            after = 0;
            continue;
        }
        if is_last {
            return Ok(());
        }
        tokio::select! {
            () = waiting => {}
            changed = last.changed() => changed.map_err(anyhow::Error::from)?,
        }
    }
}

impl Files {
    pub fn is_shut_out(&self) -> bool {
        self.pace.is_shut_out()
    }

    pub async fn begin(&mut self, file: OpenFile) -> Result<(), Stop> {
        if !self.busy.insert(file.id) {
            return Ok(());
        }
        loop {
            let wait = self.pace.wait();
            let is_full =
                self.fetching.len() >= self.pace.at_once() || self.ready.len() >= HELD_AT_MOST;
            if !is_full && wait.is_none() {
                break;
            }
            if !self.step().await?
                && let Some(until) = wait
            {
                self.rest(until).await?;
            }
        }
        let job = self.job.clone();
        let began = Instant::now();
        self.fetching
            .spawn(async move { (file.id, began, one(&job, &file).await) });
        Ok(())
    }

    /// Waits as long as Discord asked, but once all messages are here not for longer than anybody
    /// would believe that the copy still runs.
    async fn rest(&mut self, until: Instant) -> Result<(), Stop> {
        if !*self.last.borrow() {
            let is_last = self.last.wait_for(|is_last| *is_last);
            tokio::time::timeout_at(until, is_last).await.ok();
        } else if until > Instant::now() + LONGEST_REST {
            return Err(Stop::Later(Problem::new(DISCORD_AWAY, SHUT_OUT)));
        } else {
            let _waiting = self.job.patience.wait(WaitingFor::Busy);
            tokio::time::sleep_until(until).await;
        }
        Ok(())
    }

    /// Waits until something is over. False when nothing goes on.
    pub async fn step(&mut self) -> Result<bool, Stop> {
        if self.storing.is_empty() && !self.ready.is_empty() {
            let some = self.ready.len().min(STORED_AT_ONCE);
            let some: Vec<Fetched> = self.ready.drain(..some).collect();
            let job = self.job.clone();
            self.storing.spawn(async move { store(&job, some).await });
        }
        tokio::select! {
            Some(done) = self.fetching.join_next() => {
                let (id, began, outcome) = done.map_err(anyhow::Error::from)?;
                self.fetched(id, began, outcome?);
            }
            Some(done) = self.storing.join_next() => {
                for id in done.map_err(anyhow::Error::from)?? {
                    self.busy.remove(&id);
                }
            }
            else => return Ok(false),
        }
        Ok(true)
    }

    fn fetched(&mut self, id: i64, began: Instant, outcome: Outcome) {
        match outcome {
            Outcome::Fetched(file) => {
                self.pace.went_well();
                self.job.patience.heard();
                self.ready.push(*file);
                return;
            }
            Outcome::Refused(wait) => self.pace.refused(began, wait),
            Outcome::Slow => _ = self.pace.slow_down(began),
            Outcome::Failed => {}
        }
        self.busy.remove(&id);
    }
}

/// Gives fetched files their names, waits until those are on disk, and then writes their rows.
async fn store(job: &Job, files: Vec<Fetched>) -> Result<Vec<i64>, Stop> {
    let ids: Vec<i64> = files.iter().map(|file| file.id).collect();
    let (mut rows, mut placed, mut rooms) = (Vec::new(), Vec::new(), Vec::new());
    for file in files {
        rows.push((
            file.id,
            file.sha256,
            file.size,
            file.content_type,
            file.filename,
        ));
        placed.push(file.file);
        rooms.push(file.room);
    }
    let rows: Vec<(i64, StoredFile)> = rows
        .iter()
        .map(|(id, sha256, size, content_type, filename)| {
            let file = StoredFile {
                sha256,
                size: *size,
                content_type,
                filename,
            };
            (*id, file)
        })
        .collect();
    let placing = job.state.media.blob_guard().await;
    media::together::commit_together(placed)
        .await
        .map_err(anyhow::Error::from)?;
    let twice = job
        .state
        .store
        .finish_discord_files(&rows, job.origin)
        .await?;
    drop(placing);
    drop(rooms);
    if twice > 0 {
        let what = "a message had the same file twice and keeps it once";
        let note = Note {
            count: twice,
            ..tally("same_file_twice", "files", what)
        };
        job.state.store.note_discord_import(job.id, &[note]).await?;
    }
    Ok(ids)
}

/// What went wrong with one file, and whether another try may help.
enum Failure {
    Refused(Duration),
    Slow(String),
    Again(String),
    Never(String),
    Stop(Stop),
}

impl From<ReadError> for Failure {
    fn from(err: ReadError) -> Self {
        match err {
            ReadError::Ended(_) | ReadError::Token => Self::Stop(err.into()),
            ReadError::Busy(wait) => Self::Refused(wait),
            ReadError::Unavailable(_) => Self::Slow(err.to_string()),
            other => Self::Again(other.to_string()),
        }
    }
}

impl From<anyhow::Error> for Failure {
    fn from(err: anyhow::Error) -> Self {
        Self::Stop(err.into())
    }
}

async fn one(job: &Job, file: &OpenFile) -> Result<Outcome, Stop> {
    let store = &job.state.store;
    let is_last = file.tries + 1 >= TRIES;
    let (problem, outcome) = match fetch(job, file).await {
        Ok(fetched) => return Ok(Outcome::Fetched(Box::new(fetched))),
        Err(Failure::Stop(stop)) => return Err(stop),
        Err(Failure::Refused(wait)) => return Ok(Outcome::Refused(wait)),
        Err(Failure::Never(why)) => (Some(why), Outcome::Failed),
        Err(Failure::Slow(why)) => (is_last.then_some(why), Outcome::Slow),
        Err(Failure::Again(why)) if job.source.is_live() => {
            (is_last.then_some(why), Outcome::Failed)
        }
        // An export says the same every time, unless this address is from an earlier one.
        Err(Failure::Again(why)) => {
            let is_other = !is_last && renew(job, file).await?;
            let is_shut = why == ReadError::Forbidden.to_string();
            let why = if is_shut { RAN_OUT.to_owned() } else { why };
            ((!is_other).then_some(why), Outcome::Failed)
        }
    };
    if problem.is_none() && job.source.is_live() {
        renew(job, file).await?;
    }
    store
        .fail_discord_file(file.id, problem.as_deref(), job.origin)
        .await?;
    Ok(outcome)
}

async fn fetch(job: &Job, file: &OpenFile) -> Result<Fetched, Failure> {
    let source = &job.source;
    let stream = match file.address.contains("://") {
        true => source.file(file.address.clone()).await?,
        false => source.picture(file.address.clone()).await?,
    };
    let most = job.state.media.max_attachment_bytes();
    if stream.length.is_some_and(|length| length > most) {
        return Err(Failure::Never(
            "it is larger than this server accepts".to_owned(),
        ));
    }
    let pending = match job.state.media.stream_attachment(stream.bytes, most).await {
        Ok(pending) => pending,
        Err(StreamError::TooLarge) => {
            return Err(Failure::Never(
                "it is larger than this server accepts".to_owned(),
            ));
        }
        Err(StreamError::Body) => return Err(Failure::Slow("the transfer broke off".to_owned())),
        Err(StreamError::Io(err)) => return Err(anyhow::Error::from(err).into()),
    };
    // An empty file has nothing to store, but its name still belongs to the message.
    if pending.size() == 0 || stream.length.is_some_and(|length| length != pending.size()) {
        let why = if pending.size() == 0 {
            "it is empty"
        } else {
            "the transfer broke off"
        };
        pending.abandon().await.ok();
        return Err(match why {
            "it is empty" => Failure::Never(why.to_owned()),
            _ => Failure::Slow(why.to_owned()),
        });
    }
    let size = pending.size() as i64;
    let content_type =
        media::attachment_content_type(crate::http::sniffable(pending.sniff_prefix()));
    let Ok(room) = reserve_room(&job.state, Incoming::on_volume(size), None).await else {
        pending.abandon().await.ok();
        return Err(Failure::Stop(no_room()));
    };
    let hex = pending.hex_id().to_owned();
    let sha256 = media::from_hex(&hex).expect("a hex id from sha256 is well-formed hex");
    let prepared = pending.prepare().await.map_err(anyhow::Error::from)?;
    prepared.sync().await.map_err(anyhow::Error::from)?;
    Ok(Fetched {
        id: file.id,
        file: prepared,
        sha256,
        size,
        content_type,
        filename: file.filename.clone(),
        room,
    })
}

/// Reads the message again for addresses that have not run out. Whether there is another one.
async fn renew(job: &Job, file: &OpenFile) -> Result<bool, Stop> {
    let Some(id) = Snowflake::imported_from(file.message_id.0, Kind::Message, &job.key) else {
        return Ok(false);
    };
    let value = match job.source.message(file.channel.0, id.0).await {
        Ok(value) => value,
        Err(err @ (ReadError::Ended(_) | ReadError::Token)) => return Err(err.into()),
        Err(_) => return Ok(false),
    };
    // Its files would be missing as well, and pass for gone.
    super::words::are_missing(job, std::slice::from_ref(&value)).await?;
    let Some(message) = Message::read(&value) else {
        return Ok(false);
    };
    let uploads = message
        .files
        .into_iter()
        .filter_map(|file| match file.from {
            Origin::Address(address) => Some((file.id, address)),
            Origin::Sticker(_) => None,
        });
    let pictures = inbound::list(&value["embeds"])
        .iter()
        .flat_map(|embed| [&embed["image"]["url"], &embed["thumbnail"]["url"]])
        .filter_map(|url| super::map::uploaded(url.as_str()?))
        .map(|file| (file.snowflake, file.address));
    let fresh: Vec<_> = uploads.chain(pictures).collect();
    if fresh.iter().any(|(_, address)| *address == file.address) {
        return Ok(false);
    }
    job.state
        .store
        .renew_discord_files(file.message_id, &fresh)
        .await?;
    Ok(true)
}

/// The stop for a server whose storage limit is reached: the copy waits and can be started again.
pub(super) fn no_room() -> Stop {
    Stop::Later(Problem::new(
        DISK_FULL,
        "this server has no room left for files",
    ))
}
