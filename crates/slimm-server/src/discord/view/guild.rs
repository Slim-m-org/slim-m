// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Space as Discord's one server.

use std::sync::Arc;

use slimm_discord::channel::Channel;
use slimm_discord::guild::{Guild, GuildCreate, SUPPRESS_JOINS, SUPPRESS_THE_REST};
use slimm_discord::ids::Snowflake;
use slimm_discord::member::Member;
use slimm_discord::permissions;
use slimm_discord::time::iso;
use uuid::Uuid;

use super::{View, is_archived, picture_hash};
use crate::discord::native::dto::Person;
use crate::ids::UserId;

/// The native member list's own page size.
const MEMBERS_PER_CALL: usize = 200;

impl View {
    pub(crate) async fn guild(&self) -> anyhow::Result<Guild> {
        let store = self.store();
        let owner = match store.space_owner().await? {
            Some(owner) => self.ids().user(owner).await?,
            None => Snowflake(0),
        };
        let mut guild = Guild::new(
            self.guild_id().await?,
            store.deployment_name().await?,
            owner,
        );
        guild.roles = self.all_roles().await?;
        guild.emojis = self.all_emoji().await?;
        if let Some(afk) = store.afk_channel().await?
            && self.sees(afk.id).await?
        {
            guild.afk_channel_id = Some(self.ids().channel(afk.id).await?);
        }
        let minutes = store.afk_settings().await?.timeout_minutes;
        if minutes > 0 {
            guild.afk_timeout = minutes * 60;
        }
        self.look_of(&mut guild).await?;
        self.welcome_of(&mut guild).await?;
        Ok(guild)
    }

    /// Its pictures and what it says of itself.
    async fn look_of(&self, guild: &mut Guild) -> anyhow::Result<()> {
        let landing = self.store().space_landing().await?;
        let key = self.store().discord_key().await?;
        let hash = |what: &str, changed: i64| picture_hash(&key, what, Uuid::nil(), changed);
        guild.icon = landing.icon_updated_at.map(|at| hash("icon", at));
        guild.banner = landing.banner_updated_at.map(|at| hash("banner", at));
        guild.description = Some(landing.description).filter(|text| !text.is_empty());
        Ok(())
    }

    /// Where people are welcomed is where Discord's own messages would stand.
    async fn welcome_of(&self, guild: &mut Guild) -> anyhow::Result<()> {
        let welcome = self.store().space_welcome().await?;
        guild.system_channel_flags = SUPPRESS_THE_REST;
        if !welcome.enabled {
            guild.system_channel_flags |= SUPPRESS_JOINS;
        }
        if let Some(channel) = welcome.channel_id
            && self.sees(channel).await?
        {
            guild.system_channel_id = Some(self.ids().channel(channel).await?);
        }
        Ok(())
    }

    pub(crate) async fn guild_with_counts(&self) -> anyhow::Result<Guild> {
        let mut guild = self.guild().await?;
        let members = self.store().member_count().await?;
        guild.approximate_member_count = Some(members);
        guild.approximate_presence_count = Some(members.min(self.online_count()));
        Ok(guild)
    }

    fn online_count(&self) -> i64 {
        let presence = self.discord.app.hub.presence();
        let shown = presence
            .connected_ids()
            .into_iter()
            .filter(|id| !presence.is_hidden(*id));
        i64::try_from(shown.count()).unwrap_or(i64::MAX)
    }

    /// The opening event. Everybody is listed up to `large` members, as a library asks for;
    /// past that only the bot itself is, and the library requests the rest.
    pub(crate) async fn guild_create(
        &self,
        large: usize,
        (channels, threads): (&[Arc<Channel>], &[Arc<Channel>]),
    ) -> anyhow::Result<GuildCreate> {
        let count = self.store().member_count().await?;
        let is_large = usize::try_from(count).unwrap_or(usize::MAX) > large;
        let members = match is_large {
            true => self.member(self.bot()).await?.into_iter().collect(),
            false => self.members(None, large).await?,
        };
        let own = self.member(self.bot()).await?;
        let joined_at = own.map_or_else(|| iso(0), |own| own.joined_at);
        Ok(GuildCreate {
            guild: self.guild().await?,
            joined_at,
            large: is_large,
            member_count: count,
            members,
            channels: channels.iter().map(|one| (**one).clone()).collect(),
            threads: threads
                .iter()
                .filter(|one| !is_archived(one))
                .map(|one| (**one).clone())
                .collect(),
            voice_states: self.voice_states().await?,
            ..GuildCreate::default()
        })
    }

    /// Up to `limit` members after `after`, in the order of their ids.
    pub(crate) async fn members(
        &self,
        after: Option<UserId>,
        limit: usize,
    ) -> anyhow::Result<Vec<Member>> {
        let mut members = Vec::new();
        for person in self.member_people(after, limit).await? {
            members.push(self.member_of(&person).await?);
        }
        Ok(members)
    }

    pub(crate) async fn member_people(
        &self,
        after: Option<UserId>,
        limit: usize,
    ) -> anyhow::Result<Vec<Person>> {
        let mut last: Option<Uuid> = after.map(|id| id.0);
        let mut all: Vec<Person> = Vec::new();
        while all.len() < limit {
            let wanted = (limit - all.len()).min(MEMBERS_PER_CALL);
            let from = last.map(|id| format!("&after={id}")).unwrap_or_default();
            let page: Vec<Person> = self
                .native
                .get(&format!("/members?limit={wanted}{from}"))
                .await?;
            let full = page.len() == wanted;
            last = page.last().map(|person| person.id);
            all.extend(page);
            if !full {
                break;
            }
        }
        self.met(all.iter().cloned());
        Ok(all)
    }

    /// Up to `limit` members whose username, display name or nickname starts with `query`.
    pub(crate) async fn members_named(
        &self,
        query: &str,
        limit: usize,
    ) -> anyhow::Result<Vec<Member>> {
        let query = query.to_lowercase();
        let starts = |name: &str| name.to_lowercase().starts_with(&query);
        let mut members = Vec::new();
        for person in self.member_people(None, usize::MAX).await? {
            let nick = person.nickname.as_deref();
            let names = [
                Some(&*person.username),
                Some(&*person.account_display_name),
                nick,
            ];
            if names.into_iter().flatten().any(starts) {
                members.push(self.member_of(&person).await?);
            }
            if members.len() == limit {
                break;
            }
        }
        Ok(members)
    }

    /// The bot's own rights in the whole server.
    pub(crate) async fn own_permissions(&self) -> anyhow::Result<u64> {
        let bits = self.store().base_permissions(self.bot()).await?;
        Ok(permissions::resolved(bits.bits()))
    }
}
