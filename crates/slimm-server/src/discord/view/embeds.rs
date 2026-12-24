// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Stored embeds, and the parts only Discord has put back in.

use slimm_discord::embed::{Embed, EmbedAuthor, EmbedField, EmbedFooter, EmbedMedia};
use slimm_discord::time::iso;

use crate::discord::extras::Extras;
use crate::store::Embed as StoredEmbed;

fn media(url: Option<String>) -> Option<EmbedMedia> {
    // A picture kept by name has no address; what the bot sent is kept beside the message.
    let url = url.filter(|url| url.starts_with("http"));
    url.map(|url| EmbedMedia {
        url: Some(url),
        ..EmbedMedia::default()
    })
}

/// What the native message holds, in Discord's shape.
pub(crate) fn embed(stored: StoredEmbed) -> Embed {
    Embed {
        kind: Some("rich".to_owned()),
        title: stored.title,
        description: stored.description,
        url: stored.url,
        color: stored.color,
        timestamp: stored.timestamp.map(|ms| iso(ms).into()),
        author: stored.author_name.map(|name| EmbedAuthor {
            name,
            url: stored.author_url,
            ..EmbedAuthor::default()
        }),
        footer: stored.footer_text.map(|text| EmbedFooter {
            text,
            ..EmbedFooter::default()
        }),
        image: media(stored.image_url),
        thumbnail: media(stored.thumbnail_url),
        fields: stored
            .fields
            .into_iter()
            .map(|field| EmbedField {
                name: Some(field.name),
                value: Some(field.value),
                inline: field.inline,
            })
            .collect(),
        ..Embed::default()
    }
}

/// The message's embeds, as sent where the stored text is still the same.
/// `file` gives the address of an uploaded file an embed names.
pub(super) fn embeds(
    stored: Vec<StoredEmbed>,
    extras: &Extras,
    file: impl Fn(&str) -> Option<String>,
) -> Vec<Embed> {
    let native = stored.into_iter().map(embed);
    let mut shown: Vec<Embed> = native
        .enumerate()
        .map(|(index, native)| match extras.embeds.get(index) {
            Some(extra) if extra.is_for(&native) => extra.sent.clone(),
            _ => native,
        })
        .collect();
    for one in &mut shown {
        for address in addresses(one) {
            let named = address.strip_prefix("attachment://").and_then(&file);
            if let Some(url) = named {
                *address = url;
            }
        }
    }
    shown
}

/// Every picture address in an embed.
pub(crate) fn addresses(embed: &mut Embed) -> impl Iterator<Item = &mut String> {
    let pictures = [embed.image.as_mut(), embed.thumbnail.as_mut()];
    let pictures = pictures
        .into_iter()
        .flatten()
        .filter_map(|m| m.url.as_mut());
    let author = embed.author.as_mut().and_then(|a| a.icon_url.as_mut());
    let footer = embed.footer.as_mut().and_then(|f| f.icon_url.as_mut());
    pictures.chain(author).chain(footer)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_picture_kept_by_name_is_not_told_as_an_address() {
        let stored = |url: &str| StoredEmbed {
            title: Some("t".to_owned()),
            image_url: Some(url.to_owned()),
            thumbnail_url: Some(url.to_owned()),
            ..StoredEmbed::default()
        };
        let named = embed(stored("slimm-picture:stand-in/1"));
        assert_eq!((named.image, named.thumbnail), (None, None));
        let outside = embed(stored("https://example.org/a.png"));
        assert!(outside.image.is_some() && outside.thumbnail.is_some());
    }
}
