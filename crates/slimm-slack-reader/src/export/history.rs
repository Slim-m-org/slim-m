// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One channel's messages, day by day: looked at on a blocking thread and written in batches.

use std::fs::File;
use std::sync::Arc;
use std::sync::atomic::Ordering;

use serde_json::Value;
use sqlx::SqlitePool;
use tokio::sync::mpsc;

use super::{
    BYTES_AT_ONCE, Counted, DAYS_AT_ONCE, LARGEST_MESSAGE, MESSAGES_AT_ONCE, Reading, blocking,
};
use crate::Broken;
use crate::elements::{self, Ending, Part};
use crate::index::{self, Writer};
use crate::message::{self, LeftOut, Link, Said};
use crate::roster::Channel;
use crate::summary::Summary;
use crate::words::Names;
use crate::zip::{self, Entry};

/// Some messages of a channel, and what was left out among them.
#[derive(Default)]
struct Batch {
    said: Vec<Said>,
    links: Vec<Link>,
    system: u64,
    earlier: u64,
    unreadable: u64,
    files: u64,
    files_gone: u64,
}

impl Batch {
    fn take(&mut self, part: &Part, channel: &str, names: &Names) {
        let Part::Value(value) = part else {
            self.unreadable += 1;
            return;
        };
        match message::read(value, channel, names) {
            Ok((said, beside)) => {
                let files = said.last().and_then(|said| said.body.get("attachments"));
                self.files += files.and_then(Value::as_array).map_or(0, Vec::len) as u64;
                self.files_gone += beside.files_gone;
                self.links.extend(beside.links);
                self.said.extend(said);
            }
            Err(LeftOut::System) => self.system += 1,
            Err(LeftOut::Earlier) => self.earlier += 1,
            Err(LeftOut::Unreadable) => self.unreadable += 1,
        }
    }
}

pub(super) async fn history(
    reading: &Reading,
    (file, pool, prefix): (&Arc<File>, &SqlitePool, &str),
    channel: &Channel,
    names: &Arc<Names>,
    summary: &mut Summary,
) -> Result<(), Broken> {
    let mut writer = Writer::new(pool, &channel.id, channel.named.number);
    // The folder has the channel's name, and its id where the name cannot be one.
    let own = channel.has_folder.then_some(channel.named.name.as_str());
    let mut folders: Vec<&str> = own.into_iter().chain([channel.id.as_str()]).collect();
    folders.dedup();
    for folder in folders {
        let folder = match prefix {
            "" => folder.to_owned(),
            prefix => format!("{prefix}/{folder}"),
        };
        let mut after = (String::new(), 0);
        loop {
            let days = index::days_of(pool, &folder, &after, DAYS_AT_ONCE).await?;
            let Some((last, _)) = days.last() else { break };
            after = last.clone();
            let days = days.into_iter().map(|(_, entry)| entry).collect();
            some_days(
                reading,
                file,
                (days, &channel.id, names),
                &mut writer,
                summary,
            )
            .await?;
        }
    }
    Ok(writer.pins(&channel.pins).await?)
}

async fn some_days(
    reading: &Reading,
    file: &Arc<File>,
    (days, channel, names): (Vec<Entry>, &str, &Arc<Names>),
    writer: &mut Writer<'_>,
    summary: &mut Summary,
) -> Result<(), Broken> {
    let (send, mut batches) = mpsc::channel::<Batch>(2);
    let (file, names, channel) = (file.clone(), names.clone(), channel.to_owned());
    let done = reading.done.clone();
    let looking = blocking(move || {
        let mut batch = Batch::default();
        let read = done.clone();
        let mut sent = read.load(Ordering::Relaxed);
        for day in days {
            let content = match zip::open(&file, &day) {
                Ok(content) => Counted(content, done.clone()),
                Err(_) => {
                    batch.unreadable += 1;
                    continue;
                }
            };
            let ending = elements::each(content, LARGEST_MESSAGE, |part| {
                batch.take(&part, &channel, &names);
                let now = read.load(Ordering::Relaxed);
                if batch.said.len() < MESSAGES_AT_ONCE && now - sent < BYTES_AT_ONCE {
                    return Ok(());
                }
                sent = now;
                // Nobody listens any more once writing went wrong, which says so itself.
                if send.blocking_send(std::mem::take(&mut batch)).is_err() {
                    return Err(Broken::NoRoom);
                }
                Ok::<_, Broken>(())
            })?;
            batch.unreadable += u64::from(ending == Ending::CutOff);
        }
        send.blocking_send(batch).ok();
        Ok(())
    });
    let writing = async move {
        while let Some(batch) = batches.recv().await {
            if !(reading.has_room)() {
                return Err(Broken::NoRoom);
            }
            summary.system += batch.system;
            summary.earlier += batch.earlier;
            summary.unreadable += batch.unreadable;
            summary.files += batch.files;
            summary.files_gone += batch.files_gone;
            writer.add(batch.said, &batch.links).await?;
        }
        Ok(())
    };
    let (looked, written) = tokio::join!(looking, writing);
    written?;
    looked
}
