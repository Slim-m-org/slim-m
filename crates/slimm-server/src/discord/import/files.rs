// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files, several at once, streamed to disk and hung on messages that are there already.

use std::collections::HashSet;
use std::sync::Arc;

use slimm_discord::inbound::{self, From as Origin, Message};
use slimm_discord_reader::ReadError;
use tokio::sync::watch;
use tokio::task::JoinSet;

use super::job::{Job, Stop};
use crate::http::storage_room::{Incoming, reserve_room};
use crate::media::{self, StreamError};
use crate::store::discord_import::{OpenFile, StoredFile};

const AT_ONCE: usize = 16;
const BATCH: i64 = 64;
const TRIES: i64 = 3;

/// Fetches until `last` says that no more will be asked for and none is left.
pub(super) async fn copy(job: Arc<Job>, mut last: watch::Receiver<bool>) -> Result<(), Stop> {
    let mut busy = HashSet::new();
    let mut running: JoinSet<(i64, Result<(), Stop>)> = JoinSet::new();
    let mut after = 0;
    loop {
        let waiting = job.new_files.notified();
        let is_last = *last.borrow();
        let open = job.state.store.open_discord_files(after, BATCH).await?;
        let is_empty = open.is_empty();
        for file in open {
            after = file.id;
            if !busy.insert(file.id) {
                continue;
            }
            while running.len() >= AT_ONCE {
                finish(&mut running, &mut busy).await?;
            }
            let job = job.clone();
            running.spawn(async move { (file.id, one(&job, &file).await) });
        }
        if !is_empty {
            continue;
        }
        if !running.is_empty() {
            finish(&mut running, &mut busy).await?;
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

async fn finish(
    running: &mut JoinSet<(i64, Result<(), Stop>)>,
    busy: &mut HashSet<i64>,
) -> Result<(), Stop> {
    if let Some(done) = running.join_next().await {
        let (id, result) = done.map_err(anyhow::Error::from)?;
        busy.remove(&id);
        result?;
    }
    Ok(())
}

/// What went wrong with one file, and whether another try may help.
enum Failure {
    Again(String),
    Never(String),
    Stop(Stop),
}

impl From<ReadError> for Failure {
    fn from(err: ReadError) -> Self {
        match err {
            ReadError::Ended(_) | ReadError::Token => Self::Stop(err.into()),
            other => Self::Again(other.to_string()),
        }
    }
}

impl From<anyhow::Error> for Failure {
    fn from(err: anyhow::Error) -> Self {
        Self::Stop(err.into())
    }
}

async fn one(job: &Job, file: &OpenFile) -> Result<(), Stop> {
    let store = &job.state.store;
    let problem = match fetch(job, file).await {
        Ok(()) => return Ok(()),
        Err(Failure::Stop(stop)) => return Err(stop),
        Err(Failure::Never(why)) => Some(why),
        Err(Failure::Again(why)) => (file.tries + 1 >= TRIES).then_some(why),
    };
    if problem.is_none() {
        renew(job, file).await?;
    }
    store.fail_discord_file(file.id, problem.as_deref()).await?;
    Ok(())
}

async fn fetch(job: &Job, file: &OpenFile) -> Result<(), Failure> {
    let store = &job.state.store;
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
        Err(StreamError::Body) => return Err(Failure::Again("the transfer broke off".to_owned())),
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
            _ => Failure::Again(why.to_owned()),
        });
    }
    let size = pending.size() as i64;
    let content_type =
        media::attachment_content_type(crate::http::sniffable(pending.sniff_prefix()));
    let Ok(room) = reserve_room(&job.state, Incoming::on_volume(size), None).await else {
        pending.abandon().await.ok();
        return Err(Failure::Stop(Stop::Later(
            "this server has no room left for files".to_owned(),
        )));
    };
    let hex = pending.hex_id().to_owned();
    let sha256 = media::from_hex(&hex).expect("a hex id from sha256 is well-formed hex");
    let prepared = pending.prepare().await.map_err(anyhow::Error::from)?;
    let placing = job.state.media.blob_guard().await;
    prepared.commit().await.map_err(anyhow::Error::from)?;
    let stored = StoredFile {
        sha256: &sha256,
        size,
        content_type,
        filename: &file.filename,
    };
    let is_new = store.finish_discord_file(file.id, &stored).await?;
    drop(placing);
    drop(room);
    if !is_new {
        job.tally(
            "same_file_twice",
            "files",
            "a message had the same file twice and keeps it once",
        )
        .await?;
    }
    Ok(())
}

/// Reads the message again for addresses that have not run out.
async fn renew(job: &Job, file: &OpenFile) -> Result<(), Stop> {
    let Some(id) = slimm_discord::ids::Snowflake::from_uuid(file.message_id.0) else {
        return Ok(());
    };
    let value = match job.source.message(file.channel.0, id.0).await {
        Ok(value) => value,
        Err(err @ (ReadError::Ended(_) | ReadError::Token)) => return Err(err.into()),
        Err(_) => return Ok(()),
    };
    // Its files would be missing as well, and pass for gone.
    super::words::are_missing(job, std::slice::from_ref(&value)).await?;
    let Some(message) = Message::read(&value) else {
        return Ok(());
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
    job.state
        .store
        .renew_discord_files(file.message_id, &fresh)
        .await?;
    Ok(())
}
