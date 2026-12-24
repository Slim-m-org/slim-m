// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is asking, and the ids in an address, with Discord's errors for both.

use axum::extract::{FromRequestParts, Path, Query};
use axum::http::HeaderName;
use axum::http::header::AUTHORIZATION;
use axum::http::request::Parts;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Deserializer};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;

use super::limits::Bill;
use crate::discord::Discord;
use crate::discord::fault::{Answer, Fault};
use crate::discord::native::Native;
use crate::discord::origin::Origin;
use crate::discord::posting::Bot;
use crate::discord::view::View;
use crate::hidden_chars::is_hidden_char;
use crate::http::in_process::Payer;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::ratelimit::Class;
use crate::store::{Channel, Role};

/// A bot, signed in with its token.
pub(super) struct Caller {
    pub(super) discord: Discord,
    pub(super) native: Native,
    pub(super) view: View,
    /// Why the bot does this, for the moderation log.
    pub(super) reason: Option<String>,
}

const REASON: HeaderName = HeaderName::from_static("x-audit-log-reason");

impl FromRequestParts<Discord> for Caller {
    type Rejection = Fault;

    async fn from_request_parts(parts: &mut Parts, discord: &Discord) -> Answer<Self> {
        let header = parts
            .headers
            .get(AUTHORIZATION)
            .and_then(|value| value.to_str().ok());
        let token = header
            .and_then(|header| header.strip_prefix("Bot "))
            .map(str::trim);
        let token = token.ok_or_else(|| discord.refuse(parts, error::UNAUTHORIZED))?;
        discord.refuse_stranger(parts, token)?;
        let ctx = discord.sign_in(token).await?;
        let ctx = ctx.ok_or_else(|| discord.refuse(parts, error::UNAUTHORIZED))?;
        discord.admit(ctx.user_id)?;
        let bill = parts.extensions.get::<Bill>().cloned().unwrap_or_default();
        let _ = bill.payer.set(Payer::Account(ctx.user_id));
        let native = Native::new(discord.native.clone(), ctx, bill.meter);
        let origin = Origin::of(&parts.headers);
        Ok(Self {
            view: View::new(discord.clone(), &native, origin),
            discord: discord.clone(),
            native,
            reason: parts
                .headers
                .get(REASON)
                .and_then(|value| said_reason(value.as_bytes())),
        })
    }
}

/// Reads a reason as Discord does: percent-encoded and at most 512 characters. A reason the
/// moderation log would refuse loses the characters it refuses, so it never stops the act.
fn said_reason(header: &[u8]) -> Option<String> {
    let hex = |at: usize| {
        let pair = header.get(at + 1..at + 3)?;
        u8::from_str_radix(std::str::from_utf8(pair).ok()?, 16).ok()
    };
    let (mut bytes, mut at) = (Vec::with_capacity(header.len()), 0);
    while at < header.len() {
        let escaped = (header[at] == b'%').then(|| hex(at)).flatten();
        bytes.push(escaped.unwrap_or(header[at]));
        at += if escaped.is_some() { 3 } else { 1 };
    }
    let text = String::from_utf8_lossy(&bytes);
    let kept = text.chars().filter(|c| *c == '\n' || !is_hidden_char(*c));
    let kept: String = kept.take(REASON_MAX).collect();
    let kept = kept.trim();
    (!kept.is_empty()).then(|| kept.to_owned())
}

const REASON_MAX: usize = 512;

impl Caller {
    pub(super) fn bot(&self) -> Bot<'_> {
        Bot {
            native: &self.native,
            view: &self.view,
        }
    }

    /// Pays for an answer that comes from no native route.
    pub(super) fn charge(&self, class: Class) -> Answer<()> {
        self.native.charge(&self.discord, class)
    }

    /// The same for an answer as large as `count` of them, before anything of it is read.
    pub(super) fn charge_many(&self, class: Class, count: usize) -> Answer<()> {
        self.native.charge_many(&self.discord, class, count)
    }

    /// For after a step that was paid for: the rest of the same call is free. See "One path" in
    /// docs/discord-compat/design.md for why.
    pub(super) fn has_paid(&mut self) {
        self.native = self.native.lookup();
    }

    /// Waits, for a moment at most, until the bot's own connections have the event of what it just
    /// did. For the last step of a call that makes or deletes something.
    pub(super) async fn after_its_event(&self) {
        self.discord.sessions.caught_up(self.view.bot()).await;
    }

    /// Refuses any other server's number.
    pub(super) async fn guild(&self, id: Snowflake) -> Answer<()> {
        match self.view.guild_id().await? == id {
            true => Ok(()),
            false => Err(error::UNKNOWN_GUILD.into()),
        }
    }

    /// A channel the bot sees. A hidden one and one that never existed get the same answer,
    /// as natively, so a bot cannot find out what it is not shown.
    pub(super) async fn channel(&self, id: Snowflake) -> Answer<Channel> {
        let found = self.view.ids().find_channel(id).await?;
        let Some(found) = found else {
            return Err(self.no_thread(id).await?);
        };
        let channel = self.view.store().channel(found).await?;
        if let Some(channel) = channel
            && self.view.sees(channel.id).await?
        {
            return Ok(channel);
        }
        let bot = self.view.bot();
        match self
            .view
            .store()
            .viewed_channel_before_delete(bot, found)
            .await?
        {
            true => Err(error::UNKNOWN_CHANNEL.into()),
            false => Err(error::MISSING_ACCESS.into()),
        }
    }

    /// A thread that is gone, or was never started, has the number of a message. Whoever sees
    /// that message's channel sees for themselves that no thread hangs there.
    async fn no_thread(&self, id: Snowflake) -> Answer<Fault> {
        let store = self.view.store();
        if let Some(message) = self.view.ids().find_message(id).await?
            && let Some(message) = store.message(message).await?
            && self.view.sees(message.channel_id).await?
        {
            return Ok(error::UNKNOWN_CHANNEL.into());
        }
        Ok(error::MISSING_ACCESS.into())
    }

    pub(super) async fn message(&self, id: Snowflake) -> Answer<MessageId> {
        let found = self.view.ids().find_message(id).await?;
        found.ok_or(Fault::Code(error::UNKNOWN_MESSAGE))
    }

    /// Somebody who is in the server now. Asking for anybody else costs what a look would.
    pub(super) async fn member(&self, id: Snowflake) -> Answer<UserId> {
        let missing = match self.view.ids().find_user(id).await? {
            Some(user) if self.view.store().is_member(user).await? => return Ok(user),
            Some(_) => error::UNKNOWN_MEMBER,
            None => error::UNKNOWN_USER,
        };
        self.charge(Class::AuthedRead)?;
        Err(missing.into())
    }

    /// Nobody moderates themselves; on Discord they do not stand below themselves either.
    pub(super) fn not_itself(&self, user: UserId) -> Answer<()> {
        match user == self.view.bot() {
            true => Err(error::MISSING_PERMISSIONS.into()),
            false => Ok(()),
        }
    }

    pub(super) async fn role(&self, id: Snowflake) -> Answer<Role> {
        let found = self.view.ids().find_role(id).await?;
        let all = self.view.roles().await?;
        match all.iter().find(|role| Some(role.id) == found) {
            Some(role) => Ok(role.clone()),
            None => {
                self.charge(Class::AuthedRead)?;
                Err(error::UNKNOWN_ROLE.into())
            }
        }
    }

    /// Everything as it is now, after the bot changed something it had already looked at.
    pub(super) fn look_again(&self) -> View {
        View::new(self.discord.clone(), &self.native, self.view.origin.clone())
    }

    /// Both ids of a message's address. A thread's first message is outside it here, and there
    /// it is in a forum post, so it is found by either address.
    pub(super) async fn place(
        &self,
        channel: Snowflake,
        message: Snowflake,
    ) -> Answer<(ChannelId, MessageId)> {
        let channel = self.channel(channel).await?;
        let message = self.message(message).await?;
        if channel.parent_message_id == Some(message)
            && let Some(parent) = self.view.store().thread_parent(channel.id).await?
        {
            return Ok((parent.parent_channel_id, message));
        }
        Ok((channel.id, message))
    }
}

/// The ids in an address.
pub(super) struct At<T>(pub(super) T);

impl<T: DeserializeOwned + Send> FromRequestParts<Discord> for At<T> {
    type Rejection = Fault;

    async fn from_request_parts(parts: &mut Parts, discord: &Discord) -> Answer<Self> {
        match Path::<T>::from_request_parts(parts, discord).await {
            Ok(Path(ids)) => Ok(Self(ids)),
            Err(_) => {
                let said = "Value is not snowflake.";
                Err(FieldErrors::one("id", "NUMBER_TYPE_COERCE", said).into())
            }
        }
    }
}

/// The query of an address.
pub(super) struct Ask<T>(pub(super) T);

impl<T: DeserializeOwned + Send> FromRequestParts<Discord> for Ask<T> {
    type Rejection = Fault;

    async fn from_request_parts(parts: &mut Parts, discord: &Discord) -> Answer<Self> {
        match Query::<T>::from_request_parts(parts, discord).await {
            Ok(Query(asked)) => Ok(Self(asked)),
            Err(wrong) => {
                Err(FieldErrors::one("", "BASE_TYPE_BAD_VALUE", wrong.body_text()).into())
            }
        }
    }
}

/// Keeps a field that says null apart from one that is not there.
pub(super) fn present<'de, D, T>(from: D) -> Result<Option<Option<T>>, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de>,
{
    Option::deserialize(from).map(Some)
}

/// A switch in an address: discord.py writes `1` and `0`, others `true`, `True` and the like.
pub(super) fn switch<'de, D: Deserializer<'de>>(from: D) -> Result<bool, D::Error> {
    let said = String::deserialize(from)?;
    Ok(said == "1" || said.eq_ignore_ascii_case("true"))
}

#[cfg(test)]
mod tests {
    use super::said_reason;

    #[test]
    fn a_reason_is_decoded_cut_and_cleaned() {
        let read = |text: &str| said_reason(text.as_bytes());
        assert_eq!(read("Spam%20%C3%BC"), Some("Spam \u{fc}".to_owned()));
        assert_eq!(read("100% sure%2"), Some("100% sure%2".to_owned()));
        assert_eq!(read("a%00b%0Ac"), Some("ab\nc".to_owned()));
        assert_eq!(read("%20%20"), None);
        assert_eq!(read(&"x".repeat(600)).map(|text| text.len()), Some(512));
    }
}
