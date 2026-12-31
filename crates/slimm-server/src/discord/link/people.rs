// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who speaks through the link, what they may do on Discord, and whom their words wake there.

use std::collections::HashSet;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::text::{DiscordNames, NamedEmoji, NativeToken, scan_native, to_discord};
use slimm_discord_reader::ReadError;

use super::Trouble;
use super::answers::is_member;
use super::job::Job;
use super::world::{MENTION_EVERYONE, World};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::discord_link::{LinkedChannel, Membership, Writer};
use crate::store::{Message, now_ms};

const PINGS_MOST: usize = 100;
/// How many people an answer can name as Discord does. Further ones stay plain words.
const MOST_NAMED: usize = 10;
/// How long an answer about somebody holds when Discord does not tell of changes.
const KNOWN_FOR: Duration = Duration::from_secs(30);

/// Whether what Discord said about somebody so long ago still counts.
fn still_holds(hears_members: bool, age: Duration) -> bool {
    hears_members || age < KNOWN_FOR
}

fn membership(member: &Value) -> Membership {
    let user = &member["user"];
    let names = [&member["nick"], &user["global_name"], &user["username"]];
    let mut names = names.into_iter().filter_map(Value::as_str);
    let roles = slimm_discord::inbound::list(&member["roles"]).iter();
    Membership {
        name: names.next().unwrap_or("").to_owned(),
        avatar: user["avatar"].as_str().map(str::to_owned),
        roles: roles
            .filter_map(slimm_discord::inbound::id)
            .map(|role| role.0)
            .collect(),
    }
}

/// The names of everything a text here can speak of.
pub(super) struct Names {
    pub discord: DiscordNames,
    /// Members with an account on both sides, by their number there.
    pub members: Vec<(Snowflake, UserId)>,
}

/// The first few people that a text names, since Discord may have to be asked about each.
fn named_in(texts: &[&str]) -> HashSet<String> {
    let tokens = texts.iter().flat_map(|text| scan_native(text));
    let names = tokens.filter_map(|(_, token)| match token {
        NativeToken::User(name) => Some(name.to_lowercase()),
        _ => None,
    });
    names.take(MOST_NAMED).collect()
}

impl Job {
    /// Asks Discord who somebody is there, when nobody has in this session. Without the Server
    /// Members switch no event tells of a change, so an answer holds for a moment only.
    pub async fn know(&self, person: Snowflake) -> Result<(), Trouble> {
        let is_known = |at: Instant| still_holds(self.hears_members, at.elapsed());
        let heard = || self.world(|world| world.heard_of(person));
        if heard().is_some_and(is_known) || self.hand.is_blocked(person) {
            return Ok(());
        }
        let asked = Instant::now();
        let member = match self.writer.member(person.0).await {
            Ok(member) => Some(member),
            Err(ReadError::NotFound) => None,
            Err(err) => return Err(err.into()),
        };
        let _one = self.knowing.lock().await;
        // An event that came meanwhile is newer than this answer.
        if heard().is_none_or(|at| at < asked) {
            self.is_now(person, member.as_ref()).await?;
        }
        Ok(())
    }

    /// Asks which roles the bot has there. Without an answer it tries to write and sees.
    pub async fn know_bot(&self) -> Result<(), Trouble> {
        match self.writer.member(self.bot.0).await {
            Ok(member) => Ok(self.hears_of(self.bot, Some(&member)).await?),
            Err(err @ (ReadError::Ended(_) | ReadError::Token)) => Err(err.into()),
            Err(err) => {
                tracing::debug!(error = %err, "Discord does not say what the bot may do");
                Ok(())
            }
        }
    }

    /// Somebody is a member there with this name and these roles, or is not one.
    pub async fn hears_of(&self, person: Snowflake, member: Option<&Value>) -> anyhow::Result<()> {
        let _one = self.knowing.lock().await;
        self.is_now(person, member).await
    }

    async fn is_now(&self, person: Snowflake, member: Option<&Value>) -> anyhow::Result<()> {
        let store = &self.state.store;
        match member {
            _ if self.hand.is_blocked(person) => {}
            Some(member) => {
                let now = membership(member);
                store.save_discord_membership(person, &now).await?;
            }
            None => store.is_not_on_discord(person).await?,
        }
        let mut world = self.world.write().expect("nothing panics under this lock");
        world.set_member(person, member.unwrap_or(&Value::Null));
        if let Some(member) = member.filter(|_| person == self.bot) {
            let roles = membership(member).roles.into_iter().map(Snowflake);
            world.bot = Some((person, roles.collect()));
            drop(world);
            self.rights_moved.notify_one();
        }
        Ok(())
    }

    /// Whether somebody is timed out there now. A webhook could speak for them all the same.
    pub async fn is_timed_out_there(&self, person: Snowflake) -> Result<bool, Trouble> {
        self.know(person).await?;
        Ok(self.world(|world| world.timeout_of(person)) > now_ms())
    }

    /// The author of something here, with who they are on that server now.
    pub async fn writer_of(&self, user: UserId) -> Result<Option<Writer>, Trouble> {
        let store = &self.state.store;
        let Some(writer) = store.discord_writer(user).await? else {
            return Ok(None);
        };
        let Some(person) = writer.known_as else {
            return Ok(Some(writer));
        };
        self.know(person).await?;
        Ok(store.discord_writer(user).await?)
    }

    /// Whether somebody from here may do something in a channel there: not banned, timed out or
    /// left out as far as anybody knows who they are, and with the right to.
    pub async fn may_act_there(
        &self,
        channel: &LinkedChannel,
        (user, writer): (UserId, &Writer),
        needed: u64,
    ) -> Result<bool, Trouble> {
        if writer.is_banned_there || writer.known_as.is_some_and(|id| self.hand.is_blocked(id)) {
            return Ok(false);
        }
        if let Some(person) = writer.known_as
            && self.is_timed_out_there(person).await?
        {
            return Ok(false);
        }
        Ok(self.rights_there(channel, (user, writer), needed).await?)
    }

    /// Whether somebody of Discord is timed out or banned here.
    pub async fn is_silenced_here(&self, person: Snowflake) -> anyhow::Result<bool> {
        self.state.store.is_silenced_here(person).await
    }

    /// Whether an author may write in this channel there, or ping everybody. Who administers
    /// this Space may write, but not wake a whole server that never gave them that right.
    pub async fn rights_there(
        &self,
        channel: &LinkedChannel,
        (author, writer): (UserId, &Writer),
        needed: u64,
    ) -> anyhow::Result<bool> {
        let Some(there) = self.head_of(channel).await? else {
            return Ok(false);
        };
        let store = &self.state.store;
        let rights = store.permissions_in_channel(author, channel.id).await?;
        // An answer goes in somebody's own name, so there it takes their own right.
        if self.carries_all
            && needed & MENTION_EVERYONE == 0
            && rights.contains(Permissions::ADMINISTRATOR)
        {
            return Ok(true);
        }
        let roles = match writer.discord {
            Some(_) => writer.roles_there.clone(),
            None => store.discord_roles_held(author, self.hand.key()).await?,
        };
        Ok(self.world(|world| world.may((writer.discord, &roles), there, needed)))
    }

    async fn is_there(&self, person: Snowflake, user: UserId) -> Result<bool, Trouble> {
        self.know(person).await?;
        let known = self.state.store.discord_writer(user).await?;
        Ok(known.is_some_and(|it| is_member(&it)))
    }

    pub async fn names(&self, texts: &[&str]) -> Result<Names, Trouble> {
        let store = &self.state.store;
        let mut discord = DiscordNames::default();
        let mut members = Vec::new();
        let named = named_in(texts);
        for (name, there, user) in store.discord_members().await? {
            members.push((there, user));
            let name = name.to_lowercase();
            // An answer names nobody to a server they are not on.
            if self.carries_all || named.contains(&name) && self.is_there(there, user).await? {
                discord.users.insert(name, there);
            }
        }
        let (mut roles, mut emoji) = (false, false);
        for (_, token) in texts.iter().flat_map(|text| scan_native(text)) {
            match token {
                NativeToken::Role(_) => roles = true,
                NativeToken::Emoji(_) => emoji = true,
                NativeToken::User(_) => {}
                NativeToken::Channel(id) => {
                    let known = match uuid::Uuid::parse_str(id) {
                        Ok(channel) => store.discord_link_channel(ChannelId(channel)).await?,
                        Err(_) => None,
                    };
                    let there = known.and_then(|channel| channel.snowflake);
                    discord
                        .channels
                        .extend(there.map(|there| (id.to_owned(), there)));
                }
            }
        }
        if roles {
            for role in store.list_roles().await? {
                let there =
                    crate::store::discord_link::number_of(role.id.0, Kind::Role, self.hand.key());
                let there = there.filter(|id| self.world(|world| world.roles.contains_key(id)));
                let name = role.name.to_lowercase();
                discord.roles.extend(there.map(|there| (name, there)));
            }
        }
        if emoji {
            let animated = self.world(World::animated);
            let all = self.hand.emoji_there().into_values();
            let named = all.map(|(id, name)| {
                let animated = animated.contains(&id);
                (name.to_lowercase(), NamedEmoji { id, name, animated })
            });
            discord.emoji.extend(named);
        }
        Ok(Names { discord, members })
    }

    /// A channel's topic in Discord's words.
    pub async fn topic_there(&self, topic: Option<&str>) -> Result<String, Trouble> {
        let topic = topic.unwrap_or("");
        let names = self.names(&[topic]).await?;
        Ok(to_discord(topic, &names.discord))
    }

    /// Whom the words may wake there: people with an account on both sides who did not block the
    /// author, and everybody or a role only when the author linked their account and may do that
    /// on both sides.
    pub async fn pings(
        &self,
        channel: &LinkedChannel,
        message: &Message,
        (author, writer): (UserId, &Writer),
        (names, pinged): (&Names, Option<Snowflake>),
    ) -> anyhow::Result<Value> {
        if !self.may_ping {
            return Ok(json!({ "parse": [] }));
        }
        // An answer calls whom it answers, and nobody its text names.
        if !self.carries_all {
            return Ok(json!({ "parse": [], "users": pinged.as_slice() }));
        }
        let store = &self.state.store;
        let (mut users, mut roles, mut everyone) = (Vec::new(), Vec::new(), false);
        users.extend(pinged);
        for (_, token) in scan_native(&message.content) {
            match token {
                NativeToken::User(name) => {
                    let name = name.to_lowercase();
                    everyone |= matches!(name.as_str(), "everyone" | "here");
                    let Some(there) = names.discord.users.get(&name) else {
                        continue;
                    };
                    let user = names.members.iter().find(|(id, _)| id == there);
                    if let Some((_, user)) = user
                        && *user != author
                        && !users.contains(there)
                        && !store.has_blocked(*user, author).await?
                    {
                        users.push(*there);
                    }
                }
                NativeToken::Role(name) => {
                    roles.extend(names.discord.roles.get(&name.to_lowercase()).copied());
                }
                NativeToken::Channel(_) | NativeToken::Emoji(_) => {}
            }
        }
        if everyone || !roles.is_empty() {
            let here = Permissions::MENTION_EVERYONE;
            // Anybody may join a Space, also who was thrown out there: only a proven account counts.
            let may = writer.discord.is_some()
                && store.has_permission(author, channel.id, here).await?
                && self
                    .rights_there(channel, (author, writer), MENTION_EVERYONE)
                    .await?;
            if !may {
                everyone = false;
                roles.clear();
            }
        }
        users.truncate(PINGS_MOST);
        roles.truncate(PINGS_MOST);
        let parse: &[&str] = if everyone { &["everyone"] } else { &[] };
        Ok(json!({ "parse": parse, "users": users, "roles": roles }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn without_events_an_answer_about_somebody_gets_old() {
        assert!(still_holds(false, KNOWN_FOR / 2));
        assert!(!still_holds(false, KNOWN_FOR));
        assert!(still_holds(true, KNOWN_FOR * 1000));
    }

    #[test]
    fn a_nickname_goes_before_every_other_name() {
        let user = json!({ "username": "ann.1", "global_name": "Ann", "avatar": "abc" });
        let mut member = json!({ "user": user, "nick": "Captain", "roles": ["7"] });
        let now = membership(&member);
        assert_eq!((now.name.as_str(), now.roles), ("Captain", vec![7]));
        member["nick"] = Value::Null;
        assert_eq!(membership(&member).name, "Ann");
        member["user"]["global_name"] = Value::Null;
        assert_eq!(membership(&member).name, "ann.1");
    }
}
