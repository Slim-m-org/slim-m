// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! People: users, and members of the server.

use std::sync::Arc;

use hmac::{Hmac, Mac};
use sha2::Sha256;
use slimm_discord::ids::Snowflake;
use slimm_discord::member::Member;
use slimm_discord::time::{iso, iso_opt};
use slimm_discord::user::User;
use uuid::Uuid;

use super::View;
use crate::arrange::Arrange as _;
use crate::discord::native::dto::Person;
use crate::ids::{RoleId, UserId};
use crate::store::now_ms;

/// The account Discord shows for words whose writer is gone.
const DELETED_USER: Snowflake = Snowflake(456_226_577_798_135_808);
/// The native route's own ceiling for one lookup.
const PEOPLE_PER_CALL: usize = 100;

/// Proves a picture's address was handed out by this server; also its cache key.
pub(crate) fn picture_hash(key: &[u8; 32], what: &str, id: Uuid, changed_at: i64) -> String {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(what.as_bytes());
    mac.update(id.as_bytes());
    mac.update(&changed_at.to_be_bytes());
    crate::media::to_hex(&mac.finalize().into_bytes()[..16])
}

impl View {
    /// Reads these people in as few calls as possible; [`View::person`] then finds them at hand.
    pub(crate) async fn meet(&self, ids: impl IntoIterator<Item = Uuid>) -> anyhow::Result<()> {
        let mut unknown: Vec<Uuid> = ids.into_iter().collect();
        unknown.arrange();
        unknown.dedup();
        unknown.retain(|id| !self.common.people().contains_key(id));
        for chunk in unknown.chunks(PEOPLE_PER_CALL) {
            let list: Vec<String> = chunk.iter().map(Uuid::to_string).collect();
            let path = format!("/users?ids={}", list.join(","));
            let found: Vec<Person> = self.native.get(&path).await?;
            let mut known = self.common.people();
            known.extend(chunk.iter().map(|id| (*id, None)));
            known.extend(found.into_iter().map(|p| (p.id, Some(Arc::new(p)))));
        }
        Ok(())
    }

    /// Puts people read elsewhere, such as the member list, at hand.
    pub(crate) fn met(&self, people: impl IntoIterator<Item = Person>) {
        let people = people.into_iter().map(|p| (p.id, Some(Arc::new(p))));
        self.common.people().extend(people);
    }

    pub(crate) async fn person(&self, id: UserId) -> anyhow::Result<Option<Arc<Person>>> {
        self.meet([id.0]).await?;
        Ok(self.common.people().get(&id.0).cloned().flatten())
    }

    pub(crate) async fn user(&self, id: UserId) -> anyhow::Result<Option<User>> {
        match self.person(id).await? {
            Some(person) => Ok(Some(self.user_of(&person).await?)),
            None => Ok(None),
        }
    }

    /// The person, or a stand-in under the same number when the account is gone.
    pub(crate) async fn user_or_gone(&self, id: UserId) -> anyhow::Result<User> {
        match self.user(id).await? {
            Some(user) => Ok(user),
            None => {
                let mut gone = deleted_user(None);
                gone.id = self.ids().user(id).await?;
                Ok(gone)
            }
        }
    }

    pub(crate) async fn user_of(&self, person: &Person) -> anyhow::Result<User> {
        let id = match person.is_webhook {
            true => self.webhook_id(person.id).await?,
            false => self.ids().user(UserId(person.id)).await?,
        };
        let key = self.store().discord_key().await?;
        let picture =
            |what: &str, at: Option<i64>| at.map(|at| picture_hash(&key, what, person.id, at));
        // A bot has one name on Discord, and here people see its display name.
        let is_program = person.is_bot || person.is_webhook;
        let name = if is_program {
            &person.account_display_name
        } else {
            &person.username
        };
        let mut user = User::new(id, name.clone());
        if !is_program {
            user.global_name = Some(person.account_display_name.clone());
        }
        user.bot = is_program;
        user.avatar = picture("avatar", person.avatar_updated_at);
        user.banner = picture("banner", person.banner_updated_at);
        user.accent_color = person.profile_color_rgb;
        Ok(user)
    }

    /// The number a webhook's messages carry as their author.
    pub(crate) async fn webhook_id(&self, account: Uuid) -> anyhow::Result<Snowflake> {
        use slimm_discord::ids::Kind;
        match self.store().webhook_of_account(UserId(account)).await? {
            Some(webhook) => self.ids().out(Kind::Webhook, webhook).await,
            None => self.ids().user(UserId(account)).await,
        }
    }

    /// The person as a member, with the user inside.
    pub(crate) async fn member_of(&self, person: &Person) -> anyhow::Result<Member> {
        let mut roles = Vec::with_capacity(person.role_ids.len());
        let everyone = self.store().everyone_role_id().await?;
        for role in person.role_ids.iter().filter(|id| Some(**id) != everyone) {
            roles.push(self.ids().role(RoleId(*role)).await?);
        }
        let silence = self.silence(UserId(person.id)).await?;
        Ok(Member {
            deaf: silence.deafened,
            mute: silence.muted,
            user: Some(self.user_of(person).await?),
            nick: person.nickname.clone(),
            roles,
            joined_at: iso(person.created_at),
            communication_disabled_until: iso_opt(
                person.timed_out_until.filter(|at| *at > now_ms()),
            ),
            ..Member::default()
        })
    }

    /// `None` for a webhook, for someone removed, and for an account that is gone.
    pub(crate) async fn member(&self, id: UserId) -> anyhow::Result<Option<Member>> {
        let known = self.common.member(id);
        let member = known.get_or_try_init(|| self.read_member(id));
        Ok(member.await?.clone())
    }

    async fn read_member(&self, id: UserId) -> anyhow::Result<Option<Member>> {
        let Some(person) = self.person(id).await? else {
            return Ok(None);
        };
        if person.is_webhook || !self.store().is_member(id).await? {
            return Ok(None);
        }
        Ok(Some(self.member_of(&person).await?))
    }
}

pub(super) fn deleted_user(shown: Option<String>) -> User {
    let mut user = User::new(DELETED_USER, "Deleted User".to_owned());
    user.global_name = shown;
    user
}
