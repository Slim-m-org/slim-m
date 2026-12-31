// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Everything a send is asked before it is stored, in an order that gives nothing away: whether
//! the sender may write there at all comes before anything that could tell what is there.

use axum::http::StatusCode;

use super::Sender;
use crate::components::ComponentRow;
use crate::components::layout::{Piece, covered_files};
use crate::discord::link::NoAnswer;
use crate::http::attachment_ids::parse_attachment_ids;
use crate::http::channel_slow_mode::enforce_slow_mode;
use crate::http::embeds;
use crate::http::error::ApiError;
use crate::http::messages::message_requests::SendRequest;
use crate::http::messages::{
    message_agent_names, message_components, message_forwards, message_layouts, message_press,
    message_reposts, parse_uuid, validate_content,
};
use crate::http::module_hooks::{Draft, Field, HookPoint, Intercepted, guard_write};
use crate::http::picked::Readers;
use crate::http::webhooks::{USERNAME_MAX_CHARS, post_name};
use crate::http::{new_account, webhook_pictures, write_refusal};
use crate::ids::{MessageId, UserId};
use crate::permissions::Permissions;
use crate::store::{ForwardSource, Interaction, NewEmbed};

/// A send that passed every check, with its texts as the hooks left them.
pub(super) struct Ready {
    pub id: MessageId,
    pub content: String,
    pub files: Files,
    pub look: Look,
    pub silent: bool,
    pub reply_to: Option<MessageId>,
    /// Whether the reply pings the author it answers.
    pub mention_reply: bool,
    /// Whether it goes to Discord as well.
    pub to_discord: bool,
    pub forward: Option<ForwardSource>,
    pub repost_author: Option<UserId>,
    /// The press or command it answers.
    pub press: Option<Interaction>,
    pub slow_mode_window_ms: Option<i64>,
    /// Words that name a command, which may go to its bot instead of the channel.
    pub maybe_command: bool,
    pub intercepted: Intercepted,
}

/// The files it carries, by the digests they are stored under.
pub(super) struct Files {
    pub ids: Vec<Vec<u8>>,
    pub spoilers: Vec<Vec<u8>>,
}

/// How a message looks besides its words.
pub(super) struct Look {
    /// The name on show instead of its author's.
    pub name: Option<String>,
    pub has_agent_name: bool,
    pub picture: Option<String>,
    pub embeds: Vec<NewEmbed>,
    pub components: Vec<ComponentRow>,
    pub layout: Option<Vec<Piece>>,
}

impl Files {
    fn of(req: &SendRequest) -> Result<Self, ApiError> {
        let ids = parse_attachment_ids(&req.attachment_ids)?;
        let spoilers = parse_attachment_ids(&req.spoiler_attachment_ids)?;
        if spoilers.iter().any(|id| !ids.contains(id)) {
            return Err(ApiError::BadRequest(
                "spoiler_attachment_ids must be among attachment_ids",
            ));
        }
        Ok(Self { ids, spoilers })
    }

    /// ATTACH_FILES only when the send carries something.
    fn needed(&self) -> Permissions {
        let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
        match self.ids.is_empty() {
            true => needed,
            false => needed.union(Permissions::ATTACH_FILES),
        }
    }
}

/// Checks `req`, and has the hooks read it.
pub(super) async fn ready(sender: &Sender<'_>, mut req: SendRequest) -> Result<Ready, ApiError> {
    let &Sender {
        state,
        user,
        channel,
        ..
    } = sender;
    let mut files = Files::of(&req)?;
    let needed = files.needed();
    write_refusal::require(state, user, channel, needed).await?;
    let id = MessageId(parse_uuid(&req.id)?);
    if let Some(plain) = state.store.without_copied_emoji(&req.content, "").await? {
        req.content = plain;
    }
    let mut look = look(sender, id, &mut req).await?;
    // Everything that shows a file without the layout asks the file whether it is hidden.
    if let Some(layout) = &look.layout {
        let covered = parse_attachment_ids(&covered_files(layout))?;
        files.spoilers.extend(covered);
    }
    // Any of these is a complete message without text; the last two only ever come from a bot.
    let carries_more = !files.ids.is_empty()
        || req.forwarded_from_id.is_some()
        || embeds::any_visible(&look.embeds)
        || !look.components.is_empty()
        || look.layout.is_some();
    let content = &*validate_content(&req.content, carries_more)?;
    let reply_to = req.reply_to_id.as_deref().map(parse_uuid).transpose()?;
    let reply_to = reply_to.map(MessageId);
    let reposted = req.repost_of_author_id.as_deref();
    let repost_author = message_reposts::honored(state, user, reposted).await?;
    let answers = req.interaction_id.as_deref();
    let press = message_press::answered(state, (user, channel), answers).await?;

    // A retry must not re-authorize what already succeeded; the authoritative check still runs in the transaction.
    let stored_already = state.store.message_including_deleted(id).await?.is_some();
    // Never on a retry: see `enforce_slow_mode`'s own doc for why a second attempt at an id that already landed must not be refused.
    let slow_mode_window_ms = match stored_already {
        true => None,
        false => enforce_slow_mode(state, channel, user).await?,
    };
    if req.to_discord && req.forwarded_from_id.is_some() {
        return Err(ApiError::BadRequest("a forward stays in this Space"));
    }
    if req.to_discord && !stored_already {
        ask_discord(sender, (reply_to, content)).await?;
    }
    let forward = forwarded(sender, req.forwarded_from_id.as_deref(), stored_already).await?;
    if !stored_already {
        let has_files = !files.ids.is_empty();
        new_account::ask_to_send(state, user, content, has_files, forward.as_ref()).await?;
    }
    // A command typed as text goes to its bot instead of the channel; again, if a crash kept it from there.
    let plain =
        !carries_more && reply_to.is_none() && slimm_discord::command::named(content).is_some();
    let maybe_command = plain && (!stored_already || state.store.command_is_waiting(id).await?);
    // A retry stores no new text, but may still store the embeds or buttons its first attempt did not.
    let draft = Draft {
        point: HookPoint::PreSend,
        channel_id: channel,
        actor: user,
        reply_to,
        content: (!stored_already || maybe_command).then_some(content),
        carries_more,
        own_module: None,
    };
    let still_may = write_refusal::require(state, user, channel, needed);
    let intercepted = guard_write(state, &draft, &mut look.text_fields(), still_may).await?;
    // Spelled out only now, so that it holds what the hooks made of it.
    let content = match &look.layout {
        Some(layout) => {
            let spread = message_layouts::spread(state, layout)?;
            (look.embeds, look.components) = (spread.embeds, spread.components);
            spread.content
        }
        None => intercepted.text(content).to_owned(),
    };
    Ok(Ready {
        id,
        content,
        files,
        look,
        silent: req.silent || sender.sent_as.is_silent,
        reply_to,
        mention_reply: req.mention_reply,
        to_discord: req.to_discord,
        forward,
        repost_author,
        press,
        slow_mode_window_ms,
        maybe_command,
        intercepted,
    })
}

/// What of its looks `req` may have: most of it is for bots alone.
async fn look(sender: &Sender<'_>, id: MessageId, req: &mut SendRequest) -> Result<Look, ApiError> {
    let &Sender {
        state,
        user,
        sent_as,
        inside,
        ..
    } = sender;
    let name = match sent_as.name.as_deref() {
        None => message_agent_names::honored(state, user, id, req.agent_name.as_deref()).await?,
        name => post_name(name)?,
    };
    if req.silent && !state.store.is_bot(user).await? {
        return Err(ApiError::BadRequest("silent is for bot accounts only"));
    }
    let picture = webhook_pictures::taken(sent_as.picture.as_deref(), true, &state.link_previews);
    let raw = std::mem::take(&mut req.embeds);
    let embeds = embeds::honored_for_send(state, (user, inside), raw).await?;
    let raw = std::mem::take(&mut req.components);
    let components = message_components::honored_for_send(state, user, raw, Readers::All).await?;
    let own = message_layouts::Own {
        files: &req.attachment_ids,
        spoilers: &req.spoiler_attachment_ids,
        inside,
        is_alone: req.content.is_empty() && embeds.is_empty() && components.is_empty(),
    };
    let readers = (user, Readers::All);
    let layout = message_layouts::honored(state, readers, req.layout.take(), own).await?;
    Ok(Look {
        name,
        has_agent_name: req.agent_name.is_some(),
        picture,
        embeds,
        components,
        layout,
    })
}

impl Look {
    /// Every text of it a reader sees, for the hooks to read and rewrite.
    fn text_fields(&mut self) -> Vec<Field<'_>> {
        let mut fields = embeds::text_fields(&mut self.embeds);
        fields.extend(message_components::label_fields(&mut self.components));
        if let Some(layout) = &mut self.layout {
            fields.extend(message_layouts::text_fields(layout));
        }
        let shown = self.name.as_mut();
        fields.extend(shown.map(|name| Field::new(name, USERNAME_MAX_CHARS)));
        fields
    }
}

/// Refuses an answer that could not go to Discord, before anything of it is stored.
async fn ask_discord(
    sender: &Sender<'_>,
    answer: (Option<MessageId>, &str),
) -> Result<(), ApiError> {
    let place = (sender.user, sender.channel);
    let links = &sender.state.discord_links;
    let (message, code) = match links.may_answer(sender.state, place, answer).await? {
        Ok(()) => return Ok(()),
        Err(NoAnswer::NotOnDiscord) => (
            "only an answer to a message that came from Discord can go there",
            "not_on_discord",
        ),
        Err(NoAnswer::NoAccount) => (
            "link a Discord account that is a member of that server first",
            "discord_account_needed",
        ),
        Err(NoAnswer::TooMany(wait)) => {
            return Err(ApiError::RateLimited {
                retry_after_seconds: wait.as_secs() + 1,
            });
        }
    };
    Err(ApiError::Coded {
        status: StatusCode::UNPROCESSABLE_ENTITY,
        message,
        code,
    })
}

/// What a forward copies; a retry has it already, but a malformed id is still a 400 there.
async fn forwarded(
    sender: &Sender<'_>,
    named: Option<&str>,
    stored_already: bool,
) -> Result<Option<ForwardSource>, ApiError> {
    let named = named.map(parse_uuid).transpose()?.map(MessageId);
    let Some(named) = named.filter(|_| !stored_already) else {
        return Ok(None);
    };
    let source = message_forwards::resolve(sender.state, sender.user, named).await?;
    Ok(Some(source))
}
