// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files, several at once, streamed to disk, stored in groups and hung on messages that are there already.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::Duration;

use slimm_discord_reader::{FileStream, ReadError};
use tokio::sync::watch;
use tokio::task::JoinSet;
use tokio::time::Instant;

use super::job::{Job, Stop, tally};
use super::pace::Pace;
use super::patience::WaitingFor;
use super::problem::{DISCORD_AWAY, DISK_FULL, Problem};
use super::{files_that_fit, gifs, links, new_address};
use crate::http::attachments::announce_attachments;
use crate::http::storage_room::Incoming;
use crate::media::{
    self, PendingAttachment, PreparedAttachment, Reservation, StreamError, VideoSize,
};
use crate::smaller::{Looked, Room, Source, look_at, noted};
use crate::store::discord_import::{FileRow, LEFT_OUT, NO_NEW_ADDRESS, Note, OpenFile, StoredFile};
use crate::store::smaller::SmallerFile;
use crate::{blocking::boxed, video_sizes};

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
const SHUT_OUT: &str =
    "Discord is refusing more file downloads for now; continue later, nothing is lost";

/// Slack's answer to a link that ran out and to one that was withdrawn is the same.
const RAN_OUT: &str = "the link in the export has expired. Make a new export and copy again";

/// A fetched file, on disk under a name of its own.
struct Fetched {
    row: FileRow,
    file: PreparedAttachment,
    sha256: Vec<u8>,
    size: i64,
    content_type: &'static str,
    filename: String,
    small: Option<Small>,
    /// The step for pictures is done with it, and the one for videos may have it.
    is_seen: bool,
    /// Held until its row counts.
    room: Reservation,
}

/// The smaller file to store instead.
struct Small {
    file: PreparedAttachment,
    row: SmallerFile,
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
    /// Those and all that were since the lists were read, which may name a file that is here by now.
    seen: HashSet<i64>,
    pace: Pace,
    fetching: JoinSet<(i64, Instant, Result<Outcome, Stop>)>,
    ready: Vec<Fetched>,
    storing: JoinSet<Result<Vec<i64>, Stop>>,
    /// Nobody gives new addresses for old ones, so nobody is asked for more of them.
    pub is_renewal_shut: bool,
    /// Whether all messages are here, so that nothing more will be asked for.
    last: watch::Receiver<bool>,
}

/// Fetches until `last` says that no more will be asked for and none is left.
pub(super) async fn copy(job: Arc<Job>, mut last: watch::Receiver<bool>) -> Result<(), Stop> {
    let mut files = Files {
        job: job.clone(),
        busy: HashSet::new(),
        seen: HashSet::new(),
        pace: Pace::default(),
        fetching: JoinSet::new(),
        ready: Vec::new(),
        storing: JoinSet::new(),
        is_renewal_shut: false,
        last: last.clone(),
    };
    if job.options.files_that_fit {
        return files_that_fit::copy(&mut files, last).await;
    }
    let mut after = 0;
    loop {
        let waiting = job.new_files.notified();
        let is_last = *last.borrow();
        files.before_new_lists();
        let open = job
            .state
            .store
            .open_discord_files(after, BATCH, false)
            .await?;
        let is_empty = open.is_empty();
        let gifs = job.state.store.open_discord_gifs(BATCH).await?;
        // Gifs come first and once more in their order, where they are passed over.
        let gifs = gifs.into_iter().map(move |gif| (after, gif));
        for (place, file) in gifs.chain(open.into_iter().map(|file| (file.id, file))) {
            after = place;
            files.begin(file).await?;
            if files.is_shut_out() {
                // Not before all messages are here: this would end their reading as well.
                if *last.borrow() {
                    files.or_shut_out()?;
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
            return links::copy(&mut files).await;
        }
        // A copy brings these last of all, a sync as they come.
        if job.is_sync {
            links::copy(&mut files).await?;
        }
        job.activity.files_rest();
        tokio::select! {
            () = waiting => {}
            changed = last.changed() => changed.map_err(anyhow::Error::from)?,
        }
    }
}

impl Files {
    fn is_shut_out(&self) -> bool {
        self.pace.is_shut_out()
    }

    /// The stop for a copy that has nothing left to do but files.
    pub fn or_shut_out(&self) -> Result<(), Stop> {
        match self.is_shut_out() {
            true => Err(Stop::Later(Problem::new(DISCORD_AWAY, SHUT_OUT))),
            false => Ok(()),
        }
    }

    /// To be called before files are listed, so that none of the lists is begun twice.
    pub fn before_new_lists(&mut self) {
        self.seen.clone_from(&self.busy);
    }

    pub async fn begin(&mut self, file: OpenFile) -> Result<(), Stop> {
        if !self.seen.insert(file.id) {
            return Ok(());
        }
        self.busy.insert(file.id);
        self.job.activity.files_go_on();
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
        self.fetching.spawn(boxed(
            async move { (file.id, began, one(&job, &file).await) },
        ));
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
            self.storing.spawn(boxed(store(self.job.clone(), some)));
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
async fn store(job: Arc<Job>, files: Vec<Fetched>) -> Result<Vec<i64>, Stop> {
    let ids: Vec<i64> = files.iter().map(|file| file.row.id).collect();
    let (mut rows, mut placed, mut rooms) = (Vec::new(), Vec::new(), Vec::new());
    // Whether the first of the same bytes is stored smaller; the others follow it.
    let mut decided: HashMap<Vec<u8>, bool> = HashMap::new();
    let (store, media) = (&job.state.store, &job.state.media);
    let placing = media.blob_guard().await;
    for file in files {
        let before = decided.get(&file.sha256).copied();
        // Whatever form the bytes were stored in by an earlier copy or an upload stays.
        let is_new = before.is_none() && store.stored_forms(&file.sha256).await?.is_none();
        let mut row = StoredFile {
            sha256: file.sha256,
            size: file.size,
            content_type: file.content_type.to_owned(),
            filename: file.filename,
            full_size: 0,
            small_sha256: None,
            is_seen: is_new && file.is_seen,
        };
        match file.small.filter(|_| is_new) {
            Some(small) => {
                let hex = media::to_hex(&row.sha256);
                media.clear_small(&hex).await.map_err(anyhow::Error::from)?;
                (row.full_size, row.size) = (row.size, small.row.size);
                row.content_type = small.row.content_type.to_owned();
                row.small_sha256 = Some(small.row.sha256);
                placed.push(small.file);
            }
            None if before == Some(true) => {}
            None => placed.push(file.file),
        }
        if before.is_none() {
            decided.insert(row.sha256.clone(), row.full_size > 0);
        }
        rows.push((file.row, row));
        rooms.push(file.room);
    }
    media::together::commit_together(placed)
        .await
        .map_err(anyhow::Error::from)?;
    let mut videos = Vec::new();
    for (_, row) in &rows {
        if let Some(size) = video_sizes::look_at_new(media, &row.sha256, &row.content_type).await {
            videos.push((row.sha256.as_slice(), size));
        }
    }
    hang(&job, &rows, &videos).await?;
    drop(placing);
    drop(rooms);
    Ok(ids)
}

/// Writes the rows of files whose bytes are in place, and counts them.
pub(super) async fn hang(
    job: &Job,
    rows: &[(FileRow, StoredFile)],
    videos: &[(&[u8], Option<VideoSize>)],
) -> anyhow::Result<()> {
    let store = &job.state.store;
    let small = rows.iter().filter(|(_, row)| row.full_size > 0);
    let saved: Vec<i64> = small.map(|(_, row)| row.full_size - row.size).collect();
    let notes = super::report::smaller(saved.len() as i64, saved.iter().sum());
    let notes = (job.id, notes.as_slice());
    let twice = store
        .finish_discord_files(job.guild_column(), rows, videos, job.origin, notes)
        .await?;
    // What they take on disk, which the room left is counted in.
    let bytes = rows.iter().map(|(_, file)| file.size).sum();
    job.activity.files_came(rows.len() as i64, bytes);
    if twice > 0 {
        let what = "a message had the same file twice and keeps it once";
        let note = Note {
            count: twice,
            ..tally("same_file_twice", "files", what)
        };
        store.note_discord_import(job.id, &[note]).await?;
    }
    // Messages of a sync are on screen before their files are here.
    if job.is_sync {
        let messages: HashSet<_> = rows.iter().map(|(row, _)| row.message_id).collect();
        for id in messages {
            store.file_came_from_discord(id).await?;
            announce_attachments(&job.state, id).await?;
        }
    }
    Ok(())
}

/// What went wrong with one file, and whether another try may help.
pub(super) enum Failure {
    Refused(Duration),
    Slow(String),
    Again(String),
    Never(String),
    /// For one of this size, in a copy that brings only what there is room for.
    NoRoom(i64),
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
    let fetched = fetch(job, file).await.map_err(|failure| match failure {
        // One broken gif elsewhere is no sign that Discord is slow with files.
        Failure::Slow(why) if file.gif.is_some() => Failure::Again(why),
        failure => failure,
    });
    let is_too_large = matches!(fetched, Err(Failure::NoRoom(_)));
    let (problem, outcome) = match fetched {
        Ok(fetched) => return Ok(Outcome::Fetched(Box::new(fetched))),
        Err(Failure::Stop(stop)) => return Err(stop),
        Err(Failure::Refused(wait)) => return Ok(Outcome::Refused(wait)),
        Err(Failure::Never(why)) => (Some(why), Outcome::Failed),
        // Judged again by its real size, once nothing else is on its way.
        Err(Failure::NoRoom(size)) => {
            store.know_discord_file_size(file.row(), size).await?;
            (is_last.then(|| LEFT_OUT.to_owned()), Outcome::Failed)
        }
        Err(Failure::Slow(why)) => (is_last.then_some(why), Outcome::Slow),
        // It is on Discord still, so the message does not say that it is lost.
        Err(Failure::Again(_)) if file.has_run_out => {
            let is_other = !is_last && new_address::look(job, file).await?;
            let why = (!is_other).then(|| NO_NEW_ADDRESS.to_owned());
            (why, Outcome::Failed)
        }
        Err(Failure::Again(why)) if job.source.is_live() => {
            (is_last.then_some(why), Outcome::Failed)
        }
        // An export says the same every time, unless this address is from an earlier one.
        Err(Failure::Again(why)) => {
            let is_other = !is_last && new_address::look(job, file).await?;
            let is_shut = why == ReadError::Forbidden.to_string();
            let why = if is_shut { RAN_OUT.to_owned() } else { why };
            ((!is_other).then_some(why), Outcome::Failed)
        }
    };
    // The addresses of a gif do not run out.
    let is_looked_for = is_too_large || file.gif.is_some() || file.has_run_out;
    if problem.is_none() && job.source.is_live() && !is_looked_for {
        new_address::look(job, file).await?;
    }
    store
        .fail_discord_file(file.row(), problem.as_deref(), job.origin)
        .await?;
    Ok(outcome)
}

/// A gif that Discord has no copy of comes from its own service, in the same try.
async fn open(job: &Job, file: &OpenFile) -> Result<FileStream, Failure> {
    let source = &job.source;
    let elsewhere = file.gif.as_ref().and_then(|gif| gif.elsewhere.clone());
    // Discord may have no copy at all, and then the only address is that of the service.
    if elsewhere.as_ref() != Some(&file.address) {
        let first = match file.address.contains("://") {
            true => source.file(file.address.clone()).await,
            false => source.picture(file.address.clone()).await,
        };
        match first.map_err(Failure::from) {
            Err(Failure::Again(_) | Failure::Slow(_)) if elsewhere.is_some() => {}
            first => return first,
        }
    }
    let there = source.file(elsewhere.unwrap_or_default()).await;
    there.map_err(|err| match Failure::from(err) {
        Failure::Stop(stop) => Failure::Stop(stop),
        // Whatever another service answers must not slow down what Discord gives.
        _ => Failure::Again("the service it is from does not hand it out".to_owned()),
    })
}

async fn fetch(job: &Job, file: &OpenFile) -> Result<Fetched, Failure> {
    let stream = open(job, file).await?;
    let most = match file.gif {
        Some(_) => gifs::MOST_BYTES.min(job.state.media.max_attachment_bytes()),
        None => job.state.media.max_attachment_bytes(),
    };
    if stream.length.is_some_and(|length| length > most) {
        return Err(Failure::Never(
            "it is larger than this server accepts".to_owned(),
        ));
    }
    let claimed = files_that_fit::claim(job, file, stream.length).await?;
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
    if file.gif.is_some() && !is_moving(content_type) {
        pending.abandon().await.ok();
        return Err(Failure::Again("it is not a gif".to_owned()));
    }
    let room = match claimed {
        Some(room) => Ok(room),
        None => files_that_fit::reserve(job, file, (Incoming::on_volume(size), size)).await,
    };
    let room = match room {
        Ok(room) => room,
        Err(failure) => {
            pending.abandon().await.ok();
            return Err(failure);
        }
    };
    let hex = pending.hex_id().to_owned();
    let sha256 = media::from_hex(&hex).expect("a hex id from sha256 is well-formed hex");
    let (small, mut is_seen) = match job.options.optimize_files {
        true => smaller(job, &pending, &sha256).await?,
        false => (None, false),
    };
    // A seen video is made smaller after the copy, which was only said when a transcoder is there.
    is_seen &= job.state.video_transcoder.is_set() || !content_type.starts_with("video/");
    let prepared = pending.prepare().await.map_err(anyhow::Error::from)?;
    prepared.sync().await.map_err(anyhow::Error::from)?;
    Ok(Fetched {
        row: file.row(),
        file: prepared,
        sha256,
        size,
        content_type,
        filename: file.filename.clone(),
        small,
        is_seen,
        room,
    })
}

/// The smaller file of a fetched picture, and whether it was looked at. Whatever goes wrong here
/// leaves the picture as it was sent.
async fn smaller(
    job: &Job,
    pending: &PendingAttachment,
    sha256: &[u8],
) -> anyhow::Result<(Option<Small>, bool)> {
    let (store, media) = (&job.state.store, &job.state.media);
    if store.stored_forms(sha256).await?.is_some() {
        return Ok((None, false));
    }
    let metadata = store.media_compression().await?.metadata;
    let (source, size) = (Source::Sent(pending.received()), pending.size());
    let made = async {
        let looking = look_at(media, source, size, metadata, Room::InLine);
        anyhow::Ok(match noted(store, sha256, looking).await? {
            Looked::Smaller(small) => {
                let file = small.file.ready_as_small_of(pending.hex_id()).await?;
                let row = small.row;
                (Some(Small { file, row }), true)
            }
            Looked::Stays => (None, true),
            Looked::TooLarge | Looked::Busy => (None, false),
        })
    };
    Ok(made.await.unwrap_or_else(|err| {
        tracing::warn!(error = %err, "a copied picture could not be made smaller and stays as it is");
        (None, false)
    }))
}

fn is_moving(content_type: &str) -> bool {
    content_type.starts_with("video/") || matches!(content_type, "image/gif" | "image/webp")
}

/// The stop for a server whose storage limit is reached: the copy waits and can be started again.
pub(super) fn no_room() -> Stop {
    Stop::Later(Problem::new(
        DISK_FULL,
        "this server has no room left for files",
    ))
}
