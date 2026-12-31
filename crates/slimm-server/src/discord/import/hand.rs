// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The parts of a copy that the two-way link uses on what happens now: the same book of names,
//! the same way to read a message, the same way to lay out a channel.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, RwLock};
use std::time::Duration;

use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound::{self, Reaction};
use slimm_discord::inbound_space::{Channel, Guild, Member};
use slimm_discord::reach::{Reach, Readers};
use slimm_discord_reader::Source;
use tokio::sync::{Mutex, Notify, watch};
use uuid::Uuid;

use super::activity::Activity;
use super::book::{Book, stores_of};
pub(in crate::discord) use super::job::Stop;
use super::job::{Job, Options};
use super::layout::Layout;
use super::patience::Patience;
use super::{files, layout, map, people, pictures, posts, rights, walk};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::state::AppState;
use crate::store::discord_import::{
    ChannelRow, ChannelState, Everyone, Laying, ListedChannel, NewRole, Origin, PersonRow,
    PlacedMessage,
};
use crate::store::discord_link::Look;
use crate::store::{RoleColor, now_ms};

/// A copy that has nothing left to walk through and lends its tools.
pub(in crate::discord) struct Hand {
    job: Arc<Job>,
    /// Channels by their names there, for topics that speak of them.
    places: RwLock<HashMap<Snowflake, String>>,
    new_faces: Notify,
}

/// A page of Discord's messages in slim-m's terms, oldest first.
pub(in crate::discord) struct Page {
    pub messages: Vec<PlacedMessage>,
    pub people: Vec<PersonRow>,
}

impl Hand {
    /// `import` is the copy whose report hears of what does not fit.
    pub async fn new(
        state: &AppState,
        import: Uuid,
        source: Arc<dyn Source>,
        options: Options,
    ) -> anyhow::Result<Self> {
        let key = state.store.discord_key().await?;
        let job = Job {
            state: state.clone(),
            id: import,
            origin: Origin::Discord,
            guild: Snowflake(source.guild_id()),
            source,
            key,
            everyone: state.store.imported_everyone_role().await?,
            // Choosing what fits waits for the last message, which never comes.
            options: Options {
                files_that_fit: false,
                ..options
            },
            book: RwLock::new(Book {
                key,
                stores: stores_of(Origin::Discord, state.discord_imports.reader_config()),
                ..Book::default()
            }),
            writing: Mutex::new(()),
            new_files: Notify::new(),
            is_sync: true,
            rights: rights::Rights::default(),
            closed: RwLock::default(),
            unlisted: RwLock::default(),
            // Of its own: nobody watches the progress of what never ends.
            patience: Arc::new(Patience::default()),
            activity: Arc::new(Activity::default()),
        };
        let hand = Self {
            job: Arc::new(job),
            places: RwLock::default(),
            new_faces: Notify::new(),
        };
        hand.refresh_book().await?;
        Ok(hand)
    }

    pub fn key(&self) -> &[u8; 32] {
        &self.job.key
    }

    pub fn guild(&self) -> Snowflake {
        self.job.guild
    }

    /// Who asked to be left out since the last time.
    pub async fn refresh_blocked(&self) -> anyhow::Result<()> {
        people::refresh_blocked(&self.job).await
    }

    /// Names, accounts and emoji as they are now; somebody may have linked their account.
    pub async fn refresh_book(&self) -> anyhow::Result<()> {
        let job = &self.job;
        let places = job.state.store.discord_channel_names(job.guild_column());
        let places = places.await?;
        *self.places.write().expect("nothing panics under this lock") = places;
        people::refresh_book(job).await
    }

    pub fn read(&self, page: &[Value]) -> Page {
        let mut read = walk::read(&self.job, page);
        read.messages.reverse();
        Page {
            messages: read.messages,
            people: read.people,
        }
    }

    pub fn accounts(&self, messages: &[PlacedMessage]) -> HashMap<Snowflake, UserId> {
        walk::accounts(&self.job, messages)
    }

    pub fn remember(&self, people: &[PersonRow], saved: &[(Snowflake, UserId)]) {
        walk::remember(&self.job, people, saved);
    }

    fn book<T>(&self, ask: impl FnOnce(&Book) -> T) -> T {
        ask(&self
            .job
            .book
            .read()
            .expect("nothing panics under this lock"))
    }

    /// The account of somebody who has one of their own here.
    pub fn member(&self, id: Snowflake) -> Option<UserId> {
        self.book(|book| {
            let is_member = book.members.contains_key(&id);
            book.accounts.get(&id).copied().filter(|_| is_member)
        })
    }

    pub fn is_blocked(&self, id: Snowflake) -> bool {
        self.book(|book| book.is_blocked(id))
    }

    /// What a reaction there is called here, if the Space has the emoji.
    pub fn emoji(&self, emoji: &Value) -> Option<String> {
        let reaction = Reaction {
            emoji: inbound::id(&emoji["id"]),
            name: emoji["name"].as_str().unwrap_or("").to_owned(),
            count: 1,
        };
        self.book(|book| map::reaction_of(&reaction, book))
    }

    /// The server's own emoji by the id they have here.
    pub fn emoji_there(&self) -> HashMap<Uuid, (Snowflake, String)> {
        self.book(|book| {
            let known = book.emoji.iter();
            known
                .map(|(there, here)| (here.id, (*there, here.name.clone())))
                .collect()
        })
    }

    /// A message there that nothing here names yet gets the roles and channels it speaks of.
    pub fn know_names(&self, guild: &Guild, channels: &[Snowflake]) {
        let mut book = self
            .job
            .book
            .write()
            .expect("nothing panics under this lock");
        book.channels.extend(channels);
        book.roles
            .extend(guild.roles.iter().map(|role| (role.id, role.name.clone())));
    }

    /// Somebody joined, or has another name or other roles.
    pub async fn save_member(&self, value: &Value) -> anyhow::Result<()> {
        match Member::read(value) {
            Some(member) => {
                let row = people::member_row(Origin::Discord, member);
                people::save(&self.job, vec![row]).await
            }
            None => Ok(()),
        }
    }

    pub async fn save_ban(&self, value: &Value) -> anyhow::Result<()> {
        people::save(
            &self.job,
            people::ban_row(Origin::Discord, value)
                .into_iter()
                .collect(),
        )
        .await
    }

    /// Fetches the emoji that are not here yet.
    pub async fn copy_emoji(&self) -> Result<(), Stop> {
        people::emoji(&self.job).await
    }

    /// What a channel there is called here, and which category it belongs to.
    pub fn look_of(&self, channel: &Channel) -> Look {
        let topic = channel.topic.as_ref().filter(|topic| !topic.is_empty());
        let category = channel.parent.filter(|_| !channel.is_thread());
        let places = self.places.read().expect("nothing panics under this lock");
        Look {
            name: layout::name_of(&channel.name, "unnamed"),
            topic: topic.map(|topic| self.book(|book| layout::topic_of(topic, book, &places))),
            category: category.map(|there| there.imported_uuid(Kind::Channel, &self.job.key)),
        }
    }

    /// Makes the roles that are not here yet, at the bottom. What everyone may do stays.
    pub async fn place_roles(&self, guild: &Guild) -> anyhow::Result<bool> {
        let job = &self.job;
        let store = &job.state.store;
        let everyone = store.role(job.everyone).await?;
        let new = |role: &slimm_discord::inbound_space::Role| NewRole {
            snowflake: role.id,
            name: layout::name_of(&role.name, "role"),
            permissions: slimm_discord::permissions::to_slim(role.permissions, 0),
            color: role
                .color
                .map(|rgb| RoleColor::exact(rgb.into()))
                .unwrap_or_default(),
            hoist: role.hoist,
            mentionable: role.mentionable,
        };
        let roles = guild.roles.iter().filter(|role| role.id != guild.id);
        let roles: Vec<NewRole> = roles.map(new).collect();
        let everyone = Everyone {
            rights: everyone.map_or(0, |role| role.permissions.bits()),
            chosen_for: None,
        };
        let placed = store
            .place_discord_roles(&job.key, guild.id, &everyone, &roles)
            .await?;
        Ok(placed.added > 0)
    }

    /// Makes what is not here yet of these channels and threads.
    pub async fn place(
        &self,
        guild: &Guild,
        channels: &[Channel],
        threads: &[Channel],
    ) -> anyhow::Result<()> {
        let job = &self.job;
        let store = &job.state.store;
        let mut rows = Layout::new(job, guild, channels, (threads, &HashSet::new()));
        let names = store.discord_channel_names(job.guild_column()).await?;
        self.book(|book| rows.write_topics(book, &names));
        let laying = Laying {
            key: &job.key,
            everyone: (job.guild, job.everyone),
            // Nothing that was deleted here comes back by itself.
            since: 0,
        };
        store
            .place_discord_categories(&laying, &rows.categories)
            .await?;
        store
            .place_discord_channels(&laying, &rows.channels)
            .await?;
        let known: HashSet<_> = store
            .discord_channels(job.guild_column())
            .await?
            .into_iter()
            .map(|row| row.snowflake)
            .collect();
        let raws: HashMap<_, _> = channels
            .iter()
            .chain(threads)
            .map(|channel| (channel.id, channel.written().to_string()))
            .collect();
        let reach = Reach::of(guild);
        let readers = |id: Snowflake| {
            let channel = channels.iter().find(|channel| channel.id == id);
            channel.map_or_else(Readers::default, |channel| reach.readers(&channel.rules))
        };
        let new: Vec<ListedChannel> = rows
            .known
            .into_iter()
            .filter(|row| !known.contains(&row.snowflake))
            .map(|row| {
                // Nothing of it is history: the link brings every message from the first.
                let row = ChannelRow {
                    state: ChannelState::Done,
                    top: Some(row.snowflake),
                    ..row
                };
                let raw = raws.get(&row.snowflake).cloned();
                ListedChannel {
                    raw: raw.unwrap_or_else(|| "{}".to_owned()),
                    readers: readers(row.snowflake),
                    row,
                }
            })
            .collect();
        store
            .save_discord_channels((job.guild_column(), now_ms()), &new)
            .await?;
        Ok(())
    }

    /// A channel or thread that was here before it was there, for later copies.
    pub async fn know_channel(
        &self,
        here: ChannelId,
        (there, parent): (Snowflake, Snowflake),
        readers: Readers,
    ) -> anyhow::Result<()> {
        let is_thread = parent != there;
        let row = ChannelRow {
            snowflake: there,
            channel_id: Some(here),
            parent: is_thread.then_some(parent),
            kind: if is_thread { 11 } else { 0 },
            name: String::new(),
            state: ChannelState::Done,
            expected: 0,
            top: Some(there),
            before: None,
            copied: 0,
            revived_at: None,
            given_up: false,
            reopened: false,
        };
        let listed = ListedChannel {
            row,
            raw: "{}".to_owned(),
            readers,
        };
        let store = &self.job.state.store;
        store
            .save_discord_channels((self.job.guild_column(), now_ms()), &[listed])
            .await
    }

    /// Gives every thread of a channel that hangs off nothing a line of its own, and returns
    /// where those lines are.
    pub async fn hang_threads(
        &self,
        parent: Snowflake,
    ) -> anyhow::Result<Option<(ChannelId, Vec<MessageId>)>> {
        let job = &self.job;
        let store = &job.state.store;
        let all = store.discord_channels(job.guild_column()).await?;
        let Some(parent) = all.into_iter().find(|row| row.snowflake == parent) else {
            return Ok(None);
        };
        let Some(place) = parent.channel_id else {
            return Ok(None);
        };
        let late = store.loose_discord_threads(parent.snowflake).await?;
        let placed = match parent.is_forum() {
            true => posts::of_forum(job, &parent).await,
            false => posts::of_loose_threads(job, &parent).await,
        };
        match placed {
            Ok(()) => {}
            Err(walk::Trouble::Here(err)) => return Err(err),
            Err(walk::Trouble::Read(err)) => return Err(err.into()),
        }
        let line = |thread| MessageId(posts::made_up_id(job, Kind::Message, thread));
        Ok(Some((place, late.into_iter().map(line).collect())))
    }

    pub fn has_new_files(&self) {
        self.job.new_files.notify_waiters();
    }

    /// Somebody or a webhook's post came whose picture may not be here yet.
    pub fn has_new_faces(&self) {
        self.new_faces.notify_one();
    }

    /// Fetches the pictures of people and posts, and never comes to an end by itself.
    pub async fn fetch_pictures(&self) -> Result<(), Stop> {
        pictures::keep_up(&self.job, &self.new_faces).await
    }

    /// How long it has been fetching files without a rest; `None` while there are none.
    pub fn fetches_for(&self) -> Option<Duration> {
        self.job.activity.files_go_on_for()
    }

    /// Fetches files as they are asked for, and never comes to an end by itself.
    pub async fn fetch_files(&self) -> Result<(), Stop> {
        if !self.job.options.files {
            return std::future::pending().await;
        }
        let (_never, last) = watch::channel(false);
        files::copy(self.job.clone(), last).await
    }

    /// The id a message of Discord has here.
    pub fn message(&self, id: Snowflake) -> MessageId {
        MessageId(id.imported_uuid(Kind::Message, &self.job.key))
    }
}
