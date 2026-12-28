// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reads an export from beginning to end, once: lists first, then every channel day by day.

use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use futures_util::{Stream, TryStreamExt};
use serde_json::Value;
use slimm_discord::ids::Snowflake;
use sqlx::SqlitePool;
use tokio::sync::mpsc;

use crate::Broken;
use crate::elements::{self, Ending, Part};
use crate::held::{self, Held};
use crate::index::{self, Day, IndexPlace, Writer};
use crate::message::{self, LeftOut, Link, Said};
use crate::numbers::workspace;
use crate::roster::{Channel, Person, archive_category, guild};
use crate::summary::{Summary, workspace_of};
use crate::words::Names;
use crate::zip::{self, Entry};

/// The longest real message has a few hundred kilobytes with its blocks.
const LARGEST_MESSAGE: usize = 1 << 20;
/// A channel names each of its members.
const LARGEST_CHANNEL: usize = 8 << 20;
const MOST_PEOPLE: usize = 300_000;
const MOST_CHANNELS: usize = 100_000;
const DAYS_AT_ONCE: i64 = 500;
const MESSAGES_AT_ONCE: usize = 500;
/// Fewer messages go at once when they are long.
const BYTES_AT_ONCE: u64 = 4 << 20;
/// Members of all private channels together; those of the others are of no use here.
const MOST_MEMBERSHIPS: usize = 1_000_000;
/// The lists that lie beside the folders.
const LISTS: [&str; 8] = [
    "users.json",
    "org_users.json",
    "channels.json",
    "groups.json",
    "dms.json",
    "mpims.json",
    "canvases.json",
    "lists.json",
];

/// What is read, and how far it is.
pub struct Reading {
    pub zip: PathBuf,
    /// Where the index goes; whatever is there already is made anew.
    pub index: IndexPlace,
    pub file_name: String,
    /// How much all of it may be when it is unpacked.
    pub most: u64,
    pub has_room: Arc<dyn Fn() -> bool + Send + Sync>,
    /// Bytes that were read, and those there are; 0 until that is known.
    pub done: Arc<AtomicU64>,
    pub all: Arc<AtomicU64>,
}

type Lists = HashMap<&'static str, Entry>;

/// Counts what goes through, for whoever waits.
struct Counted<R>(R, Arc<AtomicU64>);

impl<R: Read> Read for Counted<R> {
    fn read(&mut self, into: &mut [u8]) -> io::Result<usize> {
        let read = self.0.read(into)?;
        self.1.fetch_add(read as u64, Ordering::Relaxed);
        Ok(read)
    }
}

async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, Broken> + Send + 'static,
) -> Result<T, Broken> {
    let done = tokio::task::spawn_blocking(work).await;
    done.map_err(|err| Broken::Io(io::Error::other(err)))?
}

/// Waits for the disk, so only [`blocking`] may call it.
fn open(path: &Path) -> Result<Arc<File>, Broken> {
    Ok(Arc::new(File::open(path)?))
}

/// Makes the index of an export. `held` is what the Space has from earlier ones, which keeps its
/// numbers.
pub async fn read(
    reading: Reading,
    held: impl Stream<Item = sqlx::Result<Vec<Held>>>,
) -> Result<Summary, Broken> {
    match tokio::fs::remove_file(&reading.index.path).await {
        Err(err) if err.kind() != io::ErrorKind::NotFound => return Err(err.into()),
        _ => {}
    }
    let path = reading.zip.clone();
    let file = blocking(move || open(&path)).await?;
    let pool = index::create(&reading.index).await?;
    let result = match remember(&reading, held, &pool).await {
        Ok(()) => fill(&reading, &file, &pool).await,
        Err(err) => Err(err),
    };
    pool.close().await;
    result
}

async fn remember(
    reading: &Reading,
    held: impl Stream<Item = sqlx::Result<Vec<Held>>>,
    pool: &SqlitePool,
) -> Result<(), Broken> {
    let mut held = std::pin::pin!(held);
    while let Some(some) = held.try_next().await? {
        if !(reading.has_room)() {
            return Err(Broken::NoRoom);
        }
        held::keep(pool, &some).await?;
    }
    Ok(())
}

async fn fill(reading: &Reading, file: &Arc<File>, pool: &SqlitePool) -> Result<Summary, Broken> {
    let (prefix, lists) = list(reading, file, pool).await?;
    let has_channels = lists.contains_key("channels.json") || lists.contains_key("groups.json");
    let users = lists
        .get("users.json")
        .or_else(|| lists.get("org_users.json"));
    let (Some(users), true) = (users, has_channels) else {
        return Err(Broken::NoExport);
    };
    let mut summary = Summary::default();
    let (mut names, team) = people(file, users, pool).await?;
    let mut channels = Vec::new();
    for (list, is_private) in [("channels.json", false), ("groups.json", true)] {
        let Some(entry) = lists.get(list) else {
            continue;
        };
        channels.extend(channels_in(file, entry, is_private).await?);
    }
    settle(&mut channels);
    let known = channels.iter().map(|c| (c.id.clone(), c.named.clone()));
    names.channels = known.collect();
    let private = channels.iter().filter(|channel| channel.is_private);
    names.private = private.map(|channel| channel.id.clone()).collect();
    let oldest = channels.iter().map(|c| c.id.as_str()).min();
    let home = workspace(team.as_deref().or(oldest).ok_or(Broken::NoExport)?);
    channels.sort_by_key(Channel::order);
    place(pool, (home, &reading.file_name), &channels, &names).await?;
    summary.workspace = workspace_of(&reading.file_name).unwrap_or_default();
    summary.people = names.people.len() as u64;
    summary.channels = channels.len() as u64;
    summary.archived = channels.iter().filter(|c| c.is_archived).count() as u64;
    summary.private_channels = channels.iter().filter(|c| c.is_private).count() as u64;
    for list in ["dms.json", "mpims.json"] {
        summary.direct += count(file, lists.get(list)).await?;
    }
    summary.canvases = count(file, lists.get("canvases.json")).await?;
    // By name and not by the order shown, so that a later export gives the same numbers.
    channels.sort_by(|a, b| a.id.cmp(&b.id));
    let names = Arc::new(names);
    for channel in &channels {
        history(
            reading,
            (file, pool, &prefix),
            channel,
            &names,
            &mut summary,
        )
        .await?;
    }
    index::finish(pool).await?;
    let counted: (i64, i64, Option<i64>, Option<i64>) = sqlx::query_as(
        "SELECT (SELECT COALESCE(SUM(count), 0) FROM places),
                (SELECT COUNT(*) FROM threads t JOIN places p ON p.place = t.number),
                (SELECT MIN(number) FROM messages), (SELECT MAX(number) FROM messages)",
    )
    .fetch_one(pool)
    .await?;
    summary.messages = counted.0 as u64;
    summary.threads = counted.1 as u64;
    let time = |number: i64| index::from_column(number).unix_ms() as i64;
    (summary.oldest_ms, summary.newest_ms) = (counted.2.map(time), counted.3.map(time));
    index::set_fact(pool, "summary", &summary.to_json().to_string()).await?;
    Ok(summary)
}

/// Writes down where every day's file lies and finds the lists, which somebody who packed the
/// export again may have put into a folder.
async fn list(
    reading: &Reading,
    file: &Arc<File>,
    pool: &SqlitePool,
) -> Result<(String, Lists), Broken> {
    let (send, mut days) = mpsc::channel::<Vec<Day>>(4);
    let (file, most, all) = (file.clone(), reading.most, reading.all.clone());
    let looking = blocking(move || {
        let mut lists: HashMap<String, Lists> = HashMap::new();
        let mut held = Vec::new();
        let mut size = 0;
        zip::list(&mut file.try_clone()?, most, |entry| {
            let path = entry.name.replace('\\', "/");
            let (folder, name) = path.rsplit_once('/').unwrap_or(("", &path));
            if folder.split('/').any(|part| part == "__MACOSX") {
                return Ok(());
            }
            if let Some(list) = LISTS.iter().find(|list| **list == name) {
                // Nobody packs an export into more folders than a few.
                if lists.len() < 1000 || lists.contains_key(folder) {
                    lists
                        .entry(folder.to_owned())
                        .or_default()
                        .insert(*list, entry);
                }
                return Ok(());
            }
            let Some(day) = name.strip_suffix(".json").filter(|day| is_day(day)) else {
                return Ok(());
            };
            size += entry.size;
            held.push(Day {
                folder: folder.to_owned(),
                day: day.to_owned(),
                entry,
            });
            if held.len() == MESSAGES_AT_ONCE {
                send.blocking_send(std::mem::take(&mut held)).ok();
            }
            Ok(())
        })?;
        send.blocking_send(held).ok();
        all.store(size.max(1), Ordering::Relaxed);
        let rank = |(folder, lists): &(String, Lists)| {
            (
                !lists.contains_key("users.json"),
                folder.matches('/').count(),
                folder.len(),
            )
        };
        let found = lists.into_iter().min_by_key(rank);
        found.ok_or(Broken::NoExport)
    });
    // It takes the receiving end along, so that nobody waits to be heard once this went wrong.
    let writing = async move {
        while let Some(some) = days.recv().await {
            if !(reading.has_room)() {
                return Err(Broken::NoRoom);
            }
            index::add_days(pool, &some).await?;
        }
        Ok(index::index_days(pool).await?)
    };
    let (found, written) = tokio::join!(looking, writing);
    written?;
    found
}

fn is_day(name: &str) -> bool {
    let shape = |b: u8| if b.is_ascii_digit() { b'0' } else { b };
    name.bytes().map(shape).eq(*b"0000-00-00")
}

/// Everything else refers to channels, so what is needed of each is held, and no more of it.
async fn channels_in(
    file: &Arc<File>,
    entry: &Entry,
    is_private: bool,
) -> Result<Vec<Channel>, Broken> {
    let (file, entry) = (file.clone(), entry.clone());
    blocking(move || {
        let mut channels = Vec::new();
        let mut members = 0;
        elements::each(zip::open(&file, &entry)?, LARGEST_CHANNEL, |part| {
            if let Part::Value(value) = part {
                let is_private = is_private || value["is_private"] == true;
                if let Some(channel) = Channel::read(&value, is_private) {
                    members += channel.members.len();
                    channels.push(channel);
                }
            }
            match channels.len() > MOST_CHANNELS || members > MOST_MEMBERSHIPS {
                true => Err(Broken::TooMany),
                false => Ok(()),
            }
        })?;
        Ok(channels)
    })
    .await
}

/// One channel of each id, and one that reads the folder of each name. A private one goes first
/// both times, or what was said in it could come out in a public one.
fn settle(channels: &mut Vec<Channel>) {
    channels.sort_by_key(|channel| !channel.is_private);
    let mut seen = HashSet::new();
    channels.retain(|channel| seen.insert(channel.id.clone()));
    let mut named = HashSet::new();
    for channel in channels {
        channel.has_folder = named.insert(channel.named.name.clone());
    }
}

async fn count(file: &Arc<File>, entry: Option<&Entry>) -> Result<u64, Broken> {
    let Some(entry) = entry else { return Ok(0) };
    let (file, entry) = (file.clone(), entry.clone());
    blocking(move || {
        let mut count = 0;
        elements::each(zip::open(&file, &entry)?, LARGEST_CHANNEL, |_| {
            count += 1;
            Ok::<_, Broken>(())
        })?;
        Ok(count)
    })
    .await
}

/// Writes everybody down and returns what they are called, with the workspace most belong to.
async fn people(
    file: &Arc<File>,
    entry: &Entry,
    pool: &SqlitePool,
) -> Result<(Names, Option<String>), Broken> {
    let (send, mut read) = mpsc::channel::<Vec<(Person, Option<String>)>>(4);
    let (file, entry) = (file.clone(), entry.clone());
    let reading = blocking(move || {
        let mut held = Vec::new();
        elements::each(zip::open(&file, &entry)?, LARGEST_MESSAGE, |part| {
            if let Part::Value(value) = part
                && let Some(person) = Person::read(&value)
            {
                held.push((person, value["team_id"].as_str().map(str::to_owned)));
            }
            if held.len() == MESSAGES_AT_ONCE {
                send.blocking_send(std::mem::take(&mut held)).ok();
            }
            Ok::<_, Broken>(())
        })?;
        send.blocking_send(held).ok();
        Ok(())
    });
    let writing = async move {
        let mut names = Names::default();
        let mut teams: HashMap<String, usize> = HashMap::new();
        while let Some(some) = read.recv().await {
            let mut tx = pool.begin().await?;
            for (person, team) in some {
                sqlx::query("INSERT INTO people (number, member, picture) VALUES (?, ?, ?) ON CONFLICT DO NOTHING")
                    .bind(index::column(person.named.number))
                    .bind(person.member.to_string())
                    .bind(&person.picture)
                    .execute(&mut *tx)
                    .await?;
                names.people.insert(person.id, person.named);
                if let Some(team) = team {
                    *teams.entry(team).or_default() += 1;
                }
            }
            tx.commit().await?;
            if names.people.len() > MOST_PEOPLE {
                return Err(Broken::TooMany);
            }
        }
        let team = teams
            .into_iter()
            .max_by(|a, b| (a.1, &b.0).cmp(&(b.1, &a.0)));
        Ok((names, team.map(|(team, _)| team)))
    };
    let (read, written) = tokio::join!(reading, writing);
    let written = written?;
    read?;
    Ok(written)
}

async fn place(
    pool: &SqlitePool,
    (workspace, file_name): (Snowflake, &str),
    channels: &[Channel],
    names: &Names,
) -> Result<(), Broken> {
    let mut tx = pool.begin().await?;
    let has_archive = channels.iter().any(|channel| channel.is_archived);
    let archive = has_archive.then(|| archive_category(workspace));
    let placed = channels.iter().enumerate();
    let placed = placed.map(|(n, channel)| channel.placed(n, workspace, names));
    for channel in archive.into_iter().chain(placed) {
        let number = slimm_discord::inbound::id(&channel["id"]).unwrap_or_default();
        sqlx::query("INSERT INTO channels (number, body) VALUES (?, ?) ON CONFLICT DO NOTHING")
            .bind(index::column(number))
            .bind(channel.to_string())
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    let name = workspace_of(file_name).unwrap_or_else(|| "Slack workspace".to_owned());
    index::set_fact(pool, "guild", &guild(workspace, &name).to_string()).await?;
    Ok(())
}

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

async fn history(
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
