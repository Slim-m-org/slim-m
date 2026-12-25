// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's message sent as a layout: the checks, the text, embeds and buttons
//! older clients get in its place, and the wire shape. See
//! docs/discord-compat/client-commands.md.

use std::collections::HashMap;
use std::sync::Arc;

use serde::Serialize;

use super::super::AppState;
use super::super::embeds::{self, EmbedAccent, RawEmbed, accent_for};
use super::super::error::ApiError;
use super::super::hidden_chars::is_hidden_char;
use super::super::in_process::FromInside;
use super::super::link_preview::LinkPreviews;
use super::super::module_hooks::Field;
use super::super::own_pictures::{self, OwnPicture};
use super::super::picked::{self, Readers};
use super::MessageDto;
use super::message_components::label_fields;
use super::message_files::NewFiles;
use crate::components::ComponentRow;
use crate::components::layout::{self, MAX_ALT_CHARS, MAX_TEXT_CHARS, Picture, Piece};
use crate::components::{Button, MAX_LABEL_CHARS};
use crate::hub::{Event, MessageEvent};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{Message, NewEmbed};

/// The message a layout is for.
pub(in crate::http) struct Own<'a> {
    /// The ids of its files.
    pub(in crate::http) files: &'a [String],
    /// Those of them the sender hides, wherever the layout shows them.
    pub(in crate::http) spoilers: &'a [String],
    /// Whether nothing stands beside the layout.
    pub(in crate::http) is_alone: bool,
    /// The server alone may name a picture of ours: it has checked that the bot knew it.
    pub(in crate::http) inside: &'a FromInside,
}

/// `raw` checked against the caps, for the message `own`. Only a bot may lay a
/// message out, and nothing may stand beside the layout that says something else.
pub(in crate::http) async fn honored(
    state: &AppState,
    (caller, readers): (UserId, Readers),
    raw: Option<Vec<Piece>>,
    own: Own<'_>,
) -> Result<Option<Vec<Piece>>, ApiError> {
    let Some(raw) = raw else { return Ok(None) };
    if !state.store.is_bot(caller).await? {
        return Err(ApiError::Forbidden);
    }
    if !own.is_alone {
        return Err(ApiError::BadRequest(
            "a message with a layout takes no content, embeds or components beside it",
        ));
    }
    let mut layout =
        layout::validate(raw, own.files, is_hidden_char).map_err(ApiError::BadRequest)?;
    if !own.inside.0 && layout::addresses(&mut layout).any(|url| OwnPicture::read(url).is_some()) {
        return Err(ApiError::BadRequest(layout::NO_ADDRESS));
    }
    own_pictures::as_they_are(&state.store, picture_places(&mut layout)).await?;
    layout::cover(&mut layout, own.spoilers);
    let menus = layout::menus_mut(&mut layout).into_iter();
    picked::fill(&state.store, caller, readers, menus).await?;
    Ok(Some(layout))
}

fn picture_places(layout: &mut [Piece]) -> impl Iterator<Item = &mut Option<String>> {
    let pictures = layout::pictures_mut(layout).into_iter();
    pictures.map(|one| &mut one.url)
}

/// The layouts of messages somebody is about to read, with our own pictures as they are now.
pub(in crate::http) async fn stored_of(
    state: &AppState,
    messages: &[MessageId],
) -> anyhow::Result<HashMap<MessageId, Vec<Piece>>> {
    let mut all = state.store.layouts_for_messages(messages).await?;
    let places = all.values_mut().flat_map(|layout| picture_places(layout));
    own_pictures::as_they_are(&state.store, places).await?;
    Ok(all)
}

/// What the message says to search, notifications and clients that know no layouts.
pub(in crate::http) struct Spread {
    pub(in crate::http) content: String,
    pub(in crate::http) embeds: Vec<NewEmbed>,
    pub(in crate::http) components: Vec<ComponentRow>,
}

pub(in crate::http) fn spread(state: &AppState, layout: &[Piece]) -> Result<Spread, ApiError> {
    let flat = layout::flatten(layout);
    let raw = flat.pictures.into_iter().map(RawEmbed::picture).collect();
    let mut embeds = embeds::build_embeds_from(&FromInside(true), raw, &state.link_previews)?;
    // One whose address the server will not load has nothing left to show.
    embeds.retain(|embed| embed.image_url.is_some());
    Ok(Spread {
        content: flat.text,
        embeds,
        components: flat.rows,
    })
}

/// Every text a reader sees in `layout`, for the interceptor chain to read and rewrite.
pub(in crate::http) fn text_fields(layout: &mut [Piece]) -> Vec<Field<'_>> {
    let mut fields = Vec::new();
    for piece in layout {
        match piece {
            Piece::Text { content } => fields.push(Field::new(content, MAX_TEXT_CHARS)),
            Piece::Section {
                texts,
                thumbnail,
                button,
            } => {
                fields.extend(texts.iter_mut().map(|t| Field::new(t, MAX_TEXT_CHARS)));
                fields.extend(thumbnail.as_mut().and_then(alt_field));
                fields.extend(button.as_mut().map(button_field));
            }
            Piece::Gallery { items } => fields.extend(items.iter_mut().filter_map(alt_field)),
            Piece::Container { pieces, .. } => fields.extend(text_fields(pieces)),
            Piece::Row(row) => fields.extend(label_fields(std::slice::from_mut(row))),
            Piece::File { .. } | Piece::Divider { .. } => {}
        }
    }
    fields
}

fn alt_field(picture: &mut Picture) -> Option<Field<'_>> {
    let text = picture.description.as_mut()?;
    Some(Field::new(text, MAX_ALT_CHARS))
}

fn button_field(button: &mut Button) -> Field<'_> {
    Field::new(&mut button.label, MAX_LABEL_CHARS)
}

/// Stores `layout` on a fresh send, or on a retry whose first attempt stored
/// none, then reads back what the message really has.
pub(in crate::http) async fn store_and_reload(
    state: &AppState,
    message_id: MessageId,
    fresh: bool,
    layout: Option<&[Piece]>,
) -> anyhow::Result<Option<Vec<Piece>>> {
    let Some(layout) = layout else {
        // One that was just sent without any has none to read.
        return match fresh {
            true => Ok(None),
            false => state.store.layout_of_message(message_id).await,
        };
    };
    if fresh || state.store.layout_of_message(message_id).await?.is_none() {
        state
            .store
            .set_message_layout(message_id, Some(layout))
            .await?;
    }
    state.store.layout_of_message(message_id).await
}

/// [`honored`] for an edit of `message`, which has the `new` files or keeps its own.
pub(super) async fn honored_for_edit(
    state: &AppState,
    (message, inside): (&Message, &FromInside),
    raw: Option<Vec<Piece>>,
    (new, is_alone): (Option<&NewFiles>, bool),
) -> Result<Option<Vec<Piece>>, ApiError> {
    let (Some(raw), Some(author)) = (raw, message.author_id) else {
        return Ok(None);
    };
    let held: Vec<String>;
    let files = match new {
        Some(new) => &new.names,
        None => {
            let files = state.store.attachments_for_messages(&[message.id]).await?;
            let files = files.into_iter().flat_map(|(_, files)| files);
            held = files.map(|file| file.id).collect();
            &held
        }
    };
    let own = Own {
        files,
        // Only the new layout says what is hidden: it may show what the old one hid.
        spoilers: &[],
        is_alone,
        inside,
    };
    honored(state, (author, Readers::All), Some(raw), own).await
}

/// What an edit made of a message's layout.
pub(super) struct Relaid {
    layout: Option<Vec<Piece>>,
    /// `None` where the layout was taken away.
    pub(super) spread: Option<Spread>,
    /// Whether a file that stays on the message was hidden or shown by it.
    covers_changed: bool,
}

/// Puts an edit's layout and controls in place, before the text they spell out changes: the
/// live frame of the new text already carries them. `None` when there is and was no layout.
pub(super) async fn replace(
    state: &AppState,
    id: MessageId,
    layout: Option<Vec<Piece>>,
) -> Result<Option<Relaid>, ApiError> {
    let mut covers_changed = false;
    let spread = match &layout {
        Some(layout) => {
            let spread = spread(state, layout)?;
            let rows = &spread.components;
            state.store.set_message_components(id, rows).await?;
            let (placed, covered) = (layout::files(layout), layout::covered_files(layout));
            let spoilers = state.store.set_attachment_spoilers(id, &placed, &covered);
            covers_changed = spoilers.await?;
            Some(spread)
        }
        None if state.store.layout_of_message(id).await?.is_none() => return Ok(None),
        None => None,
    };
    state
        .store
        .set_message_layout(id, layout.as_deref())
        .await?;
    Ok(Some(Relaid {
        layout,
        spread,
        covers_changed,
    }))
}

/// Tells every viewer the controls and the layout as they now stand, and puts them in `dto`.
pub(super) async fn announce(
    state: &AppState,
    (channel_id, message_id): (ChannelId, MessageId),
    dto: &mut MessageDto,
    new: Relaid,
) -> anyhow::Result<()> {
    if new.covers_changed {
        super::message_files::tell(state, (channel_id, message_id)).await?;
    }
    let rows = state.store.components_for_message(message_id).await?;
    dto.components.clone_from(&rows);
    dto.layout = new
        .layout
        .clone()
        .map(|one| dtos(&state.link_previews, one));
    state
        .hub
        .publish(Event::Message(MessageEvent::ComponentsChanged {
            channel_id,
            message_id,
            components: Arc::new(rows),
            layout: new.layout.map(Arc::new),
        }));
    Ok(())
}

/// [`Piece`] as a client gets it: a picture elsewhere is a token, never an address, and a
/// frame's colour one of the few this app has.
#[derive(Debug, Clone, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub(crate) enum PieceDto {
    Text {
        content: String,
    },
    Section {
        texts: Vec<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        thumbnail: Option<PictureDto>,
        #[serde(skip_serializing_if = "Option::is_none")]
        button: Option<Button>,
    },
    Gallery {
        items: Vec<PictureDto>,
    },
    File {
        attachment_id: String,
        spoiler: bool,
    },
    Divider {
        line: bool,
        large: bool,
    },
    Container {
        pieces: Vec<PieceDto>,
        accent: Option<EmbedAccent>,
        spoiler: bool,
    },
    Row(ComponentRow),
}

#[derive(Debug, Clone, Serialize)]
pub(crate) struct PictureDto {
    #[serde(skip_serializing_if = "Option::is_none")]
    attachment_id: Option<String>,
    /// Absent with no `attachment_id` either: the server does not load that address.
    #[serde(skip_serializing_if = "Option::is_none")]
    image_token: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    description: Option<String>,
    spoiler: bool,
}

/// `layout` in the wire shape, its picture addresses turned into tokens.
pub(crate) fn dtos(previews: &LinkPreviews, layout: Vec<Piece>) -> Vec<PieceDto> {
    let picture = |one: Picture| PictureDto {
        image_token: one.url.and_then(|url| previews.embed_image_token(&url)),
        attachment_id: one.attachment_id,
        description: one.description,
        spoiler: one.spoiler,
    };
    let piece = |piece| match piece {
        Piece::Text { content } => PieceDto::Text { content },
        Piece::Section {
            texts,
            thumbnail,
            button,
        } => PieceDto::Section {
            texts,
            thumbnail: thumbnail.map(picture),
            button,
        },
        Piece::Gallery { items } => PieceDto::Gallery {
            items: items.into_iter().map(picture).collect(),
        },
        Piece::File {
            attachment_id,
            spoiler,
        } => PieceDto::File {
            attachment_id,
            spoiler,
        },
        Piece::Divider { line, large } => PieceDto::Divider { line, large },
        Piece::Container {
            pieces,
            accent_color,
            spoiler,
        } => PieceDto::Container {
            pieces: dtos(previews, pieces),
            accent: accent_for(accent_color.unwrap_or(-1)),
            spoiler,
        },
        Piece::Row(row) => PieceDto::Row(row),
    };
    layout.into_iter().map(piece).collect()
}

/// Every control a person can use on `message_id`, also those an older client is not shown.
pub(in crate::http) async fn controls_of(
    state: &AppState,
    message_id: MessageId,
) -> anyhow::Result<Vec<ComponentRow>> {
    match state.store.layout_of_message(message_id).await? {
        Some(layout) => Ok(layout::controls(&layout)),
        None => state.store.components_for_message(message_id).await,
    }
}
