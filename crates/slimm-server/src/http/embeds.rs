// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Embeds: the colour-to-accent mapping and the wire DTO. The write half is
//! [`build`]. See `docs/decisions/0030-incoming-webhooks.md`.

mod build;
mod rfc3339;
mod webhook;

pub(crate) use build::{RawEmbed, any_visible, build_embeds, build_embeds_from, may_show};
pub(crate) use webhook::{WebhookEmbed, null_as_empty};

use std::sync::Arc;

use serde::Serialize;

use super::AppState;
use super::error::ApiError;
use super::in_process::FromInside;
use super::link_preview::LinkPreviews;
use super::module_hooks::Field;
use super::own_pictures;
use crate::ephemeral::EphemeralEmbed;
use crate::hub::{Event, MessageEvent};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{CopiedMention, Embed as StoreEmbed, NewEmbed};

/// A caller-supplied colour, reduced to one of a small closed set of
/// pre-tuned swatches - never a raw hex fill. See decision 0030.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum EmbedAccent {
    Red,
    Orange,
    Yellow,
    Green,
    Blue,
    Purple,
}

/// Buckets a caller's raw 24-bit RGB integer into a hue range, or `None`
/// when it is absent, out of range, or too close to grey/black/white.
pub fn accent_for(color: i64) -> Option<EmbedAccent> {
    if !(0..=0xFF_FFFF).contains(&color) {
        return None;
    }
    let r = ((color >> 16) & 0xFF) as f64 / 255.0;
    let g = ((color >> 8) & 0xFF) as f64 / 255.0;
    let b = (color & 0xFF) as f64 / 255.0;
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let delta = max - min;
    let lightness = (max + min) / 2.0;
    if delta < 0.04 || !(0.06..0.94).contains(&lightness) {
        return None;
    }
    let saturation = delta / (1.0 - (2.0 * lightness - 1.0).abs());
    if saturation < 0.15 {
        return None;
    }
    let hue = if max == r {
        60.0 * (((g - b) / delta).rem_euclid(6.0))
    } else if max == g {
        60.0 * (((b - r) / delta) + 2.0)
    } else {
        60.0 * (((r - g) / delta) + 4.0)
    };
    // Six buckets, uneven: green and blue each span a wide perceptual band, red a narrow one.
    let hue = hue.rem_euclid(360.0);
    Some(match hue {
        h if !(15.0..345.0).contains(&h) => EmbedAccent::Red,
        h if h < 45.0 => EmbedAccent::Orange,
        h if h < 80.0 => EmbedAccent::Yellow,
        h if h < 170.0 => EmbedAccent::Green,
        h if h < 255.0 => EmbedAccent::Blue,
        _ => EmbedAccent::Purple,
    })
}

/// One field on an embed, exactly as it renders.
#[derive(Debug, Clone, Default, Serialize)]
pub(crate) struct EmbedFieldDto {
    pub(crate) name: String,
    pub(crate) value: String,
    pub(crate) inline: bool,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(crate) copied_mentions: Vec<CopiedMention>,
}

/// One embed as a message carries it. `image_token`/`thumbnail_token` are
/// redeemable tokens, never raw URLs - see decision 0019.
#[derive(Debug, Clone, Default, Serialize)]
pub(crate) struct EmbedDto {
    pub(crate) title: Option<String>,
    pub(crate) description: Option<String>,
    pub(crate) url: Option<String>,
    pub(crate) accent: Option<EmbedAccent>,
    pub(crate) author_name: Option<String>,
    pub(crate) author_url: Option<String>,
    #[serde(default)]
    pub(crate) fields: Vec<EmbedFieldDto>,
    pub(crate) footer_text: Option<String>,
    pub(crate) timestamp: Option<i64>,
    pub(crate) image_token: Option<String>,
    pub(crate) thumbnail_token: Option<String>,
    /// Whom the description means; each field has its own.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(crate) copied_mentions: Vec<CopiedMention>,
}

/// Builds the wire DTO for one stored embed; the caller resolves the image
/// tokens first.
fn to_dto(
    embed: StoreEmbed,
    image_token: Option<String>,
    thumbnail_token: Option<String>,
) -> EmbedDto {
    EmbedDto {
        title: embed.title,
        description: embed.description,
        url: embed.url,
        accent: embed.color.and_then(accent_for),
        author_name: embed.author_name,
        author_url: embed.author_url,
        fields: embed
            .fields
            .into_iter()
            .map(|f| EmbedFieldDto {
                name: f.name,
                value: f.value,
                inline: f.inline,
                copied_mentions: f.mentions,
            })
            .collect(),
        footer_text: embed.footer_text,
        timestamp: embed.timestamp,
        image_token,
        thumbnail_token,
        copied_mentions: embed.mentions,
    }
}

/// `(image_url, thumbnail_url)` to resolve before [`to_dto`].
fn image_urls(embed: &StoreEmbed) -> (Option<&str>, Option<&str>) {
    (embed.image_url.as_deref(), embed.thumbnail_url.as_deref())
}

/// Resolves every stored embed's images and builds the wire shape.
pub(crate) fn dtos_from_stored(
    link_previews: &LinkPreviews,
    stored: Vec<StoreEmbed>,
) -> Vec<EmbedDto> {
    resolve_tokens(link_previews, stored)
        .into_iter()
        .map(EmbedDto::from)
        .collect()
}

fn picture_places<'a>(
    embeds: impl Iterator<Item = &'a mut StoreEmbed>,
) -> impl Iterator<Item = &'a mut Option<String>> {
    embeds.flat_map(|embed| [&mut embed.image_url, &mut embed.thumbnail_url])
}

/// The same for a message that is never stored, with our own pictures as they are now.
pub(crate) async fn resolve_new(
    state: &AppState,
    embeds: Vec<NewEmbed>,
) -> anyhow::Result<Vec<EphemeralEmbed>> {
    let mut embeds: Vec<StoreEmbed> = embeds.into_iter().map(Into::into).collect();
    own_pictures::as_they_are(&state.store, picture_places(embeds.iter_mut())).await?;
    Ok(resolve_tokens(&state.link_previews, embeds))
}

/// `stored` with tokens for its pictures.
pub(crate) fn resolve_tokens(
    link_previews: &LinkPreviews,
    stored: Vec<StoreEmbed>,
) -> Vec<EphemeralEmbed> {
    stored
        .into_iter()
        .map(|embed| {
            let (image_url, thumbnail_url) = image_urls(&embed);
            let image_token = image_url.and_then(|url| link_previews.embed_image_token(url));
            let thumbnail_token =
                thumbnail_url.and_then(|url| link_previews.embed_image_token(url));
            EphemeralEmbed {
                embed,
                image_token,
                thumbnail_token,
            }
        })
        .collect()
}

impl From<EphemeralEmbed> for EmbedDto {
    fn from(e: EphemeralEmbed) -> Self {
        to_dto(e.embed, e.image_token, e.thumbnail_token)
    }
}

/// Every piece of text in `embeds` a reader sees, for the interceptor chain to read and rewrite:
/// all the titles first, since they stand out most.
pub(crate) fn text_fields(embeds: &mut [NewEmbed]) -> Vec<Field<'_>> {
    let mut fields = Vec::new();
    let mut rest = Vec::new();
    for embed in embeds {
        if let Some(title) = &mut embed.title {
            fields.push(Field::new(title, build::TITLE_MAX));
        }
        let headings = [
            (&mut embed.description, build::DESCRIPTION_MAX),
            (&mut embed.author_name, build::AUTHOR_NAME_MAX),
            (&mut embed.footer_text, build::FOOTER_MAX),
        ];
        for (text, max_chars) in headings {
            if let Some(text) = text {
                rest.push(Field::new(text, max_chars));
            }
        }
        for field in &mut embed.fields {
            rest.push(Field::new(&mut field.name, build::FIELD_NAME_MAX));
            rest.push(Field::new(&mut field.value, build::FIELD_VALUE_MAX));
        }
    }
    fields.append(&mut rest);
    fields
}

/// `raw` built into embeds, only when `caller` is a bot.
pub(crate) async fn honored_for_send(
    state: &AppState,
    (caller, inside): (UserId, &FromInside),
    raw: Vec<RawEmbed>,
) -> Result<Vec<NewEmbed>, ApiError> {
    if raw.is_empty() || !state.store.is_bot(caller).await? {
        return Ok(Vec::new());
    }
    build_embeds_from(inside, raw, &state.link_previews)
}

/// `raw` built into a replacement for a message's embeds, only when the edit
/// carries embeds and the caller (always the author) is a bot; a person's are
/// dropped, as on send.
pub(crate) async fn honored_for_edit(
    state: &AppState,
    (caller, inside): (UserId, &FromInside),
    raw: Option<Vec<RawEmbed>>,
) -> Result<Option<Vec<NewEmbed>>, ApiError> {
    let Some(raw) = raw else { return Ok(None) };
    if !state.store.is_bot(caller).await? {
        return Ok(None);
    }
    build_embeds_from(inside, raw, &state.link_previews).map(Some)
}

/// Applies an edit's replacement, if any, and answers the message's embeds
/// as they now stand. A replacement is announced as its own
/// `message.embeds` frame, so it reaches clients even when the text did not
/// change.
pub(crate) async fn after_edit(
    state: &AppState,
    channel_id: ChannelId,
    message_id: MessageId,
    actor_id: UserId,
    replacement: Option<Vec<NewEmbed>>,
) -> anyhow::Result<Vec<EmbedDto>> {
    if let Some(embeds) = &replacement {
        state
            .store
            .replace_message_embeds(message_id, actor_id, embeds)
            .await?;
    }
    let stored = store_and_reload(state, message_id, false, &[]).await?;
    if replacement.is_some() {
        state
            .hub
            .publish(Event::Message(MessageEvent::EmbedsChanged {
                channel_id,
                message_id,
                embeds: Arc::new(stored.clone()),
            }));
    }
    Ok(dtos_from_stored(&state.link_previews, stored))
}

/// Stores `embeds` on a fresh send, or on a retry whose first attempt stored
/// none, then reads back whatever actually landed.
pub(crate) async fn store_and_reload(
    state: &AppState,
    message_id: MessageId,
    fresh: bool,
    embeds: &[NewEmbed],
) -> anyhow::Result<Vec<StoreEmbed>> {
    // A retry stores what its first attempt failed to; one that already has embeds leaves them, edits included.
    if !embeds.is_empty() && (fresh || stored_embeds(state, message_id).await?.is_empty()) {
        state.store.set_message_embeds(message_id, embeds).await?;
    }
    stored_embeds(state, message_id).await
}

/// The embeds of messages somebody is about to read, with our own pictures as they are now.
pub(crate) async fn stored_embeds_of(
    state: &AppState,
    messages: &[MessageId],
) -> anyhow::Result<Vec<(MessageId, Vec<StoreEmbed>)>> {
    let mut all = state.store.embeds_for_messages(messages).await?;
    let embeds = all.iter_mut().flat_map(|(_, embeds)| embeds);
    own_pictures::as_they_are(&state.store, picture_places(embeds)).await?;
    Ok(all)
}

async fn stored_embeds(state: &AppState, message_id: MessageId) -> anyhow::Result<Vec<StoreEmbed>> {
    let all = stored_embeds_of(state, &[message_id]).await?;
    let stored = all.into_iter().next().map(|(_, stored)| stored);
    Ok(stored.unwrap_or_default())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pure_red_buckets_to_red() {
        assert_eq!(accent_for(0xE0_3B3B), Some(EmbedAccent::Red));
    }

    #[test]
    fn a_pure_green_buckets_to_green() {
        assert_eq!(accent_for(0x2E_A043), Some(EmbedAccent::Green));
    }

    #[test]
    fn a_pure_blue_buckets_to_blue() {
        assert_eq!(accent_for(0x1B_6F91), Some(EmbedAccent::Blue));
    }

    #[test]
    fn a_purple_buckets_to_purple() {
        assert_eq!(accent_for(0x8A_3FFC), Some(EmbedAccent::Purple));
    }

    #[test]
    fn black_has_no_accent() {
        assert_eq!(accent_for(0x00_0000), None);
    }

    #[test]
    fn white_has_no_accent() {
        assert_eq!(accent_for(0xFF_FFFF), None);
    }

    #[test]
    fn a_near_grey_has_no_accent() {
        assert_eq!(accent_for(0x80_8080), None);
    }

    #[test]
    fn an_out_of_range_value_has_no_accent() {
        assert_eq!(accent_for(-1), None);
        assert_eq!(accent_for(0x0100_0000), None);
    }
}
