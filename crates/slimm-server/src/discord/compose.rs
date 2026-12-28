// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's message as Discord spells it, made into what the native routes take.

use slimm_discord::component::Component;
use slimm_discord::embed::Embed;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Kind;
use slimm_discord::message::{
    FLAG_COMPONENTS_V2, FLAG_EPHEMERAL, FLAG_LOADING, FLAG_SUPPRESS_EMBEDS,
    FLAG_SUPPRESS_NOTIFICATIONS, MessageBody, ReferenceBody,
};
use slimm_discord::poll::PollRequest;
use slimm_discord::text::{
    AllowedMentions, DiscordToken, NativeNames, scan_discord, to_discord, to_native,
    with_standard_emoji,
};
use uuid::Uuid;

use super::cdn::{point_as_before, point_at_own};
use super::extras::{Extras, Named};
use super::fault::{Answer, Fault};
use super::view::View;
use crate::components::ComponentRow;
use crate::components::layout::{Piece, addresses, flatten};
use crate::ids::{ChannelId, InteractionId, MessageId, UserId};

pub(super) mod components;
mod embeds;
mod files;
mod layout;
mod line_ends;
mod polls;

pub(crate) use embeds::to_bodies as embed_bodies;
pub(crate) use files::{
    FILES_MAX, Kept, OwnFiles, Uploaded, native_ids, read, read_body, read_json, read_pictures,
};
pub(crate) use polls::NewPoll;

/// Discord's own limit for a bot's text.
const CONTENT_MAX: usize = 2000;

/// What a body asks for. A field is `None` where the body did not name it, which matters to an edit.
#[derive(Default)]
pub(crate) struct Draft {
    pub(crate) content: Option<String>,
    pub(crate) embeds: Option<Vec<serde_json::Value>>,
    pub(crate) components: Option<Vec<ComponentRow>>,
    /// The whole message as a layout, which is then all it is.
    pub(crate) layout: Option<Vec<Piece>>,
    /// The press or command the message answers.
    pub(crate) press: Option<InteractionId>,
    pub(crate) files: Vec<Uploaded>,
    /// The files an edit keeps, when it says.
    pub(crate) keep: Option<Vec<Kept>>,
    pub(crate) extras: Extras,
    pub(crate) named: Named,
    pub(crate) reference: Option<Pointer>,
    pub(crate) poll: Option<NewPoll>,
    pub(crate) ephemeral: bool,
    /// Whom the text mentions by name, heard of it or not.
    pub(crate) mentioned: Vec<UserId>,
    /// Whether the flags hide what is shown of the message's links, and its embeds.
    pub(crate) suppress: bool,
    /// Whether a new message mentions nobody, by its flags or by what it allows.
    pub(crate) silent: bool,
}

/// The message a new one replies to or forwards.
pub(crate) enum Pointer {
    Reply { to: Uuid, ping: bool },
    Forward(Uuid),
}

impl Draft {
    /// Whether an edit is about the flags and nothing else, which it may be on anybody's message.
    pub(crate) fn is_only_flags(&self) -> bool {
        let Named {
            content,
            embeds,
            components,
            flags,
        } = self.named;
        flags && !content && !embeds && !components && self.files.is_empty() && self.keep.is_none()
    }

    /// Leaves the pictures of ours that the message already has, by the addresses it was sent with.
    pub(crate) fn keep_pictures(&mut self, message: &Extras) {
        if let Some(embeds) = &mut self.embeds {
            let kept = point_as_before(&message.pictures, embeds::pictures(embeds));
            self.extras.pictures.extend(kept);
        }
        if let Some(layout) = &mut self.layout {
            let kept = point_as_before(&message.pictures, addresses(layout));
            self.extras.pictures.extend(kept);
        }
    }

    pub(crate) fn is_empty(&self) -> bool {
        let none = |count: Option<usize>| count.unwrap_or(0) == 0;
        self.content.as_deref().unwrap_or("").trim().is_empty()
            && none(self.embeds.as_ref().map(Vec::len))
            && none(self.components.as_ref().map(Vec::len))
            && self.layout.is_none()
            && self.files.is_empty()
            && self.poll.is_none()
            && !matches!(self.reference, Some(Pointer::Forward(_)))
    }
}

/// [`draft`] for a change of the message `id`, which stays a layout once it is one: a body
/// that names no pieces leaves them alone, and one that names an empty list is refused.
pub(crate) async fn change(
    view: &View,
    (channel, id): (ChannelId, MessageId),
    mut body: MessageBody,
    files: Vec<Uploaded>,
) -> Answer<Draft> {
    let flags = view.extras_of(id).await?.flags;
    let was_layout = flags & FLAG_COMPONENTS_V2 != 0;
    if was_layout {
        body.flags = Some(body.flags.unwrap_or(flags) | FLAG_COMPONENTS_V2);
    }
    let own = match body.has_flag(FLAG_COMPONENTS_V2) {
        true => {
            let pieces = body.components.as_ref().map(Vec::len);
            if pieces == Some(0) || (pieces.is_none() && !was_layout) {
                return Err(error::EMPTY_MESSAGE.into());
            }
            OwnFiles::uploaded(&files).and(view.own_files(channel, id).await?)
        }
        false => OwnFiles::default(),
    };
    made(view, channel, body, (files, own)).await
}

/// Reads `body` for `channel`, with the files that came with it already uploaded.
pub(crate) async fn draft(
    view: &View,
    channel: ChannelId,
    body: MessageBody,
    files: Vec<Uploaded>,
) -> Answer<Draft> {
    let own = OwnFiles::uploaded(&files);
    let made = made(view, channel, body, (files, own)).await?;
    // Its files alone would show without the layout that says where they belong.
    if made.extras.flags & FLAG_COMPONENTS_V2 != 0 && made.layout.is_none() {
        return Err(error::EMPTY_MESSAGE.into());
    }
    Ok(made)
}

async fn made(
    view: &View,
    channel: ChannelId,
    mut body: MessageBody,
    (files, own): (Vec<Uploaded>, OwnFiles),
) -> Answer<Draft> {
    let mut wrong = FieldErrors::default();
    let embeds = body.take_embeds();
    let layout = body.has_flag(FLAG_COMPONENTS_V2);
    check(&body, embeds.as_deref(), layout, &mut wrong);
    let poll = asked_poll(&mut body, embeds.as_deref(), &files, &mut wrong);
    wrong.done()?;

    // Beside a layout a text or an embed can only be named empty, which changes nothing.
    let with_pieces = layout && body.components.is_some();
    let has_stickers = !body.sticker_ids.is_empty();
    let mut draft = Draft {
        ephemeral: body.has_flag(FLAG_EPHEMERAL),
        suppress: body.has_flag(FLAG_SUPPRESS_EMBEDS),
        silent: body.has_flag(FLAG_SUPPRESS_NOTIFICATIONS)
            || body
                .allowed_mentions
                .as_ref()
                .is_some_and(AllowedMentions::nobody),
        named: Named {
            content: with_pieces || (!layout && body.content.is_some()),
            embeds: with_pieces || (!layout && embeds.is_some()),
            components: body.components.is_some(),
            flags: body.flags.is_some(),
        },
        ..Draft::default()
    };
    // The first two are never the message's own, and the last is read from the message itself.
    let elsewhere = FLAG_EPHEMERAL | FLAG_LOADING | FLAG_SUPPRESS_EMBEDS;
    draft.extras.flags = body.flags.unwrap_or(0) & !elsewhere;
    draft.extras.nonce = body.nonce.take();
    draft.keep = files::describe(&mut draft.extras, &files, body.attachments.as_deref());
    draft.files = files;
    if let Some(asked) = poll {
        draft.poll = Some(polls::poll(view, asked).await?);
    }

    let content = body.content.take();
    let mut rows = body.components.take();
    let allowed = body.allowed_mentions.as_ref();
    let emoji = components::emoji_for(view, rows.as_deref().unwrap_or_default()).await?;
    if layout {
        let mut sent = rows.take().unwrap_or_default();
        draft.mentioned = mentioned(view, &layout::texts(&sent).join("\n"), allowed).await?;
        let maker = layout::Maker {
            names: &native_names(view, &layout::texts(&sent)).await?,
            allowed,
            files: &own,
            emoji: &emoji,
        };
        if !sent.is_empty() {
            let mut pieces = maker.layout(&mut sent, &mut draft.extras)?;
            draft.extras.pictures = point_at_own(&view.discord, addresses(&mut pieces)).await?;
            let spelled_out = flatten(&pieces).text;
            draft.extras.keep_text(&spelled_out, &spelled_out);
            draft.extras.layout = sent;
            draft.layout = Some(pieces);
        }
        if let Some(reference) = &body.message_reference {
            draft.reference = pointer(view, channel, reference, allowed).await?;
        }
        return Ok(draft);
    }
    let names = names_for(view, content.as_deref(), embeds.as_deref()).await?;
    if let Some(sent) = content {
        let native = with_standard_emoji(&to_native(&sent, &names, allowed));
        let back = view.names_in(std::iter::once(native.as_str())).await?;
        if to_discord(&native, &back) != sent {
            draft.extras.keep_text(&sent, &native);
        }
        draft.content = Some(native);
        draft.mentioned = mentioned(view, &sent, allowed).await?;
    }
    if let Some(sent) = embeds {
        let (mut native, kept) = embeds::to_bodies(sent, &names);
        draft.extras.pictures = point_at_own(&view.discord, embeds::pictures(&mut native)).await?;
        draft.embeds = Some(native);
        draft.extras.embeds = kept;
    }
    if let Some(sent) = rows {
        let rows = components::to_rows(&sent, (&emoji, &mut draft.extras));
        draft.components = Some(rows);
    }
    if let Some(reference) = &body.message_reference {
        draft.reference = pointer(view, channel, reference, allowed).await?;
    }
    // Beside something else a sticker is left out; alone there would be nothing to send.
    if has_stickers && draft.is_empty() {
        return Err(error::INVALID_STICKER.into());
    }
    Ok(draft)
}

/// Everything that is wrong at once, each at its own place, as Discord reports it.
fn check(body: &MessageBody, embeds: Option<&[Embed]>, layout: bool, wrong: &mut FieldErrors) {
    let embeds = embeds.unwrap_or_default();
    if let Some(content) = &body.content {
        wrong.length("content", content, 0, CONTENT_MAX);
    }
    let has_text = body.content.as_ref().is_some_and(|c| !c.is_empty());
    for (field, used) in [("content", has_text), ("embeds", !embeds.is_empty())] {
        if layout && used {
            let said = format!(
                "The '{field}' field cannot be used when using MessageFlags.IS_COMPONENTS_V2"
            );
            let code = "MESSAGE_CANNOT_USE_LEGACY_FIELDS_WITH_COMPONENTS_V2";
            wrong.add(field, code, said);
        }
    }
    embeds::check(embeds, wrong);
    if let Some(components) = body.components.as_deref() {
        match layout {
            true => layout::check(components, wrong),
            false => components::check(components, wrong),
        }
    }
}

/// Those whom `sent` may ping, by name.
async fn mentioned(
    view: &View,
    sent: &str,
    allowed: Option<&AllowedMentions>,
) -> anyhow::Result<Vec<UserId>> {
    let mut people = Vec::new();
    for (_, token) in scan_discord(sent) {
        if let DiscordToken::User(id) = token
            && allowed.is_none_or(|allowed| allowed.user(id))
            && let Some(user) = view.ids().find_user(id).await?
            && !people.contains(&user)
        {
            people.push(user);
        }
    }
    Ok(people)
}

/// The poll in a body, which here shares its message with nothing but text.
fn asked_poll(
    body: &mut MessageBody,
    embeds: Option<&[Embed]>,
    files: &[Uploaded],
    wrong: &mut FieldErrors,
) -> Option<PollRequest> {
    let asked = body.poll.take().filter(|poll| !poll.is_null())?;
    let controls = body
        .components
        .as_ref()
        .is_some_and(|rows| !rows.is_empty());
    let forwards = body
        .message_reference
        .as_ref()
        .is_some_and(|r| r.kind == Some(1));
    if controls || forwards || !files.is_empty() || embeds.is_some_and(|all| !all.is_empty()) {
        let said =
            "A poll cannot be sent with embeds, components, files or a forward on this server.";
        wrong.add("poll", "BASE_TYPE_BAD_VALUE", said);
    }
    let read = serde_json::from_value(asked);
    if read.is_err() {
        wrong.add("poll", "MODEL_TYPE_CONVERT", "Not a poll.");
    }
    read.ok()
}

/// Looks up every name the texts of a message mention by number.
async fn names_for(
    view: &View,
    content: Option<&str>,
    embeds: Option<&[Embed]>,
) -> anyhow::Result<NativeNames> {
    let mut texts: Vec<&str> = content.into_iter().collect();
    for embed in embeds.unwrap_or_default() {
        texts.extend(embeds::texts(embed));
    }
    native_names(view, &texts).await
}

pub(crate) async fn native_names(view: &View, texts: &[&str]) -> anyhow::Result<NativeNames> {
    let mut names = NativeNames::default();
    let ids = view.ids();
    for (_, token) in texts.iter().flat_map(|text| scan_discord(text)) {
        match token {
            DiscordToken::User(id) if !names.users.contains_key(&id) => {
                let Some(user) = ids.find_user(id).await? else {
                    continue;
                };
                if let Some(person) = view.person(user).await? {
                    names.users.insert(id, person.username.clone());
                }
            }
            DiscordToken::Role(id) => {
                let Some(role) = ids.find_role(id).await? else {
                    continue;
                };
                let known = view.roles().await?.iter().find(|known| known.id == role);
                names
                    .roles
                    .extend(known.map(|role| (id, role.name.clone())));
            }
            DiscordToken::Channel(id) => {
                if let Some(channel) = ids.find_channel(id).await?
                    && view.sees(channel).await?
                {
                    names.channels.insert(id, channel.to_string());
                }
            }
            DiscordToken::Emoji { .. } if names.emoji.is_empty() => {
                names.emoji = view.usable_emoji().await?.into_iter().collect();
            }
            _ => {}
        }
    }
    Ok(names)
}

async fn pointer(
    view: &View,
    channel: ChannelId,
    reference: &ReferenceBody,
    allowed: Option<&AllowedMentions>,
) -> Answer<Option<Pointer>> {
    let Some(id) = reference.message_id else {
        return Ok(None);
    };
    let found = view.ids().find(Kind::Message, id).await?;
    if reference.kind == Some(1) {
        let forward = found.ok_or(Fault::Code(error::UNKNOWN_MESSAGE))?;
        return Ok(Some(Pointer::Forward(forward)));
    }
    let here = match found {
        Some(id) => view.read_message(channel.0, id).await?.map(|_| id),
        None => None,
    };
    match here {
        // Unlike an absent `allowed_mentions`, one that says nothing about the reply keeps it silent.
        Some(to) => Ok(Some(Pointer::Reply {
            to,
            ping: allowed.is_none_or(|a| a.replied_user.unwrap_or(false)),
        })),
        None if reference.fail_if_not_exists == Some(false) => Ok(None),
        None => Err(Fault::Form(FieldErrors::one(
            "message_reference",
            "REPLIES_UNKNOWN_MESSAGE",
            "Unknown message",
        ))),
    }
}

/// Every control inside `component` that a person can use.
fn controls(component: &Component) -> Vec<&Component> {
    let mut found = Vec::new();
    component.walk(&mut |one| {
        if one.kind == slimm_discord::component::BUTTON || one.is_select() {
            found.push(one);
        }
    });
    found
}
