// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One Discord message as slim-m keeps it. Whatever does not fit goes into its
//! extras; docs/discord-compat/mapping.md has the whole table.

use std::collections::HashMap;

use serde_json::{Map, Value, json};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound::{self, File, From, Message, Person};
use slimm_discord::inbound_cards::Card;
use slimm_discord::text::{DiscordToken, scan_discord};

use super::book::Book;
use super::{gifs, links};
use crate::components::{Button, ButtonStyle, ComponentRow, MAX_ROWS};
use crate::http::reaction_key;
use crate::media::{percent_decoded, sanitize_display_filename};
use crate::store::discord_import::{
    CARD_TEXTS, FORWARDED_TEXT, Nameless, Origin, PersonRow, PlacedMessage, TEXT, WantedFile,
    WantedForward, imported_name, written_at,
};

const WAVEFORM_POINTS: usize = 64;
const SUPPRESS_EMBEDS: i64 = 1 << 2;
/// Where the picture of one post stays: a webhook can have thousands, and only its own is copied.
pub(super) const PICTURES: &str = "https://cdn.discordapp.com/avatars";

/// What became of one message.
pub(super) enum Mapped {
    Placed(Box<PlacedMessage>, Option<Box<PersonRow>>),
    /// Only points at the message its thread hangs off, which is copied itself.
    Pointer,
    /// Its author asked to be left out.
    Blocked,
}

pub(super) fn map(value: &Value, book: &Book) -> Option<Mapped> {
    let message = Message::read(value)?;
    if message.kind == inbound::THREAD_STARTER {
        return Some(Mapped::Pointer);
    }
    if message
        .author
        .as_ref()
        .is_some_and(|a| book.is_blocked(a.id))
    {
        return Some(Mapped::Blocked);
    }
    let mentioned = names_in(value);
    let mut keep = message.keep;
    slimm_discord::people_out::without_people(&mut keep);
    let content = book.text(&message.content, &mentioned);
    if is_kept(&message.content, &content) {
        keep.insert(TEXT.to_owned(), json!(message.content));
    }
    let previews_off = value["flags"].as_i64().unwrap_or(0) & SUPPRESS_EMBEDS != 0;
    let mut files: Vec<WantedFile> = message.files.into_iter().map(wanted).collect();
    let cards = cards(
        value,
        message.cards,
        (book, &mentioned),
        &mut files,
        &mut keep,
    );
    let (mut reactions, mut nameless) = (Vec::new(), Vec::new());
    for reaction in &message.reactions {
        let is_own = reaction.emoji.is_none_or(|id| book.emoji.contains_key(&id));
        let key = reaction_of(reaction, book);
        // What an emoji of another server needs beside it is kept as long as it is.
        if key.is_none() || !is_own {
            keep.insert("reactions".to_owned(), value["reactions"].clone());
        }
        match (key, reaction.emoji) {
            (Some(key), _) => reactions.push((key, reaction.count)),
            (None, Some(emoji)) => nameless.push(Nameless {
                before: reactions.len(),
                emoji,
                count: reaction.count,
            }),
            (None, None) => {}
        }
    }
    let forward = message.forward.map(|f| {
        let content = book.text(&f.content, &mentioned);
        if is_kept(&f.content, &content) {
            keep.insert(FORWARDED_TEXT.to_owned(), json!(f.content));
        }
        WantedForward {
            content,
            message: f.message,
            channel: f.channel,
            written_ms: f.written_ms,
        }
    });
    let snapshot = &value["message_snapshots"][0]["message"];
    for (text, said) in [
        (Some(&content), value),
        (forward.as_ref().map(|f| &f.content), snapshot),
    ] {
        let text = text.map_or("", |t| t);
        let embeds = inbound::list(&said["embeds"]);
        if !previews_off {
            files.extend(gifs::wanted(message.id, text, embeds));
        }
        files.extend(links::wanted(&book.stores, text, embeds, &files));
    }
    let author = message.author;
    let hook = author.as_ref().filter(|p| p.webhook);
    let placed = PlacedMessage {
        id: message.id.imported_uuid(Kind::Message, &book.key),
        snowflake: message.id,
        author: author.as_ref().map(|person| person.id),
        shown_as: hook.map(|p| p.username.clone()),
        shown_with: hook.and_then(|p| {
            let avatar = p.avatar.as_ref()?;
            Some(format!("{PICTURES}/{}/{avatar}.png?size=256", p.id))
        }),
        content,
        created_at: written_at(message.id),
        edited_at: message.edited_ms,
        reply_to: message.reply_to,
        thread: message.thread,
        files,
        cards,
        components: rows(&message.links),
        reactions,
        nameless,
        poll: message.poll,
        forward,
        without_previews: previews_off,
        extras: (!keep.is_empty()).then(|| Value::Object(keep).to_string()),
    };
    let person = author
        .filter(|a| !book.accounts.contains_key(&a.id))
        .map(|a| Box::new(person_row(book.origin, &a)));
    Some(Mapped::Placed(Box::new(placed), person))
}

/// Somebody known only from a message or a ban.
pub(super) fn person_row(origin: Origin, person: &Person) -> PersonRow {
    PersonRow {
        origin,
        snowflake: person.id.0,
        username: imported_name(origin, &person.username, person.discriminator.as_deref()),
        display_name: person
            .global_name
            .clone()
            .unwrap_or_else(|| person.username.clone()),
        is_bot: person.bot,
        is_webhook: person.webhook,
        avatar: person.avatar.clone(),
        ..PersonRow::default()
    }
}

/// Whether a text stays beside the message as Discord sent it. One that mentions somebody does also
/// when it did not change, because only their number says later whom it means.
fn is_kept(sent: &str, shown: &str) -> bool {
    let mut tokens = scan_discord(sent).into_iter();
    sent != shown || tokens.any(|(_, token)| matches!(token, DiscordToken::User(_)))
}

/// The names Discord sends along for everybody a message mentions.
fn names_in(value: &Value) -> HashMap<Snowflake, String> {
    let people = inbound::list(&value["mentions"])
        .iter()
        .filter_map(Person::read);
    people
        .map(|p| (p.id, p.global_name.unwrap_or(p.username)))
        .collect()
}

fn wanted(file: File) -> WantedFile {
    WantedFile {
        snowflake: file.id,
        address: match file.from {
            From::Address(address) | From::Sticker(address) => address,
        },
        filename: sanitize_display_filename(&file.filename),
        size: i64::try_from(file.size).unwrap_or(i64::MAX),
        spoiler: file.spoiler,
        voice: file.voice.map(|v| (v.duration_ms, squeeze(&v.waveform))),
        gif: None,
        is_link: false,
    }
}

/// Discord sends up to 256 points, slim-m draws 64: each takes the loudest of its share.
fn squeeze(points: &[u8]) -> Vec<u8> {
    (0..WAVEFORM_POINTS)
        .map(|n| {
            let from = n * points.len() / WAVEFORM_POINTS;
            let to = ((n + 1) * points.len() / WAVEFORM_POINTS).max(from + 1);
            points
                .get(from..to.min(points.len()))
                .and_then(|s| s.iter().max())
                .copied()
                .unwrap_or(0)
        })
        .collect()
}

/// Cards a bot wrote. Previews Discord made of a link are left to slim-m's own
/// previews, and a picture uploaded with a card becomes a file, because its
/// address runs out after a day.
fn cards(
    value: &Value,
    cards: Vec<Card>,
    (book, mentioned): (&Book, &HashMap<Snowflake, String>),
    files: &mut Vec<WantedFile>,
    keep: &mut Map<String, Value>,
) -> Vec<Card> {
    let own = inbound::list(&value["embeds"]);
    let forwarded = inbound::list(&value["message_snapshots"][0]["message"]["embeds"]);
    let kinds = own
        .iter()
        .chain(forwarded)
        .map(|e| e["type"].as_str().unwrap_or("rich"));
    let written = cards
        .into_iter()
        .zip(kinds)
        .filter(|(_, kind)| *kind == "rich");
    let mut kept = Map::new();
    let written = written
        .enumerate()
        .map(|(n, (mut card, _))| {
            for picture in [&mut card.image, &mut card.thumbnail] {
                if let Some(file) = picture.as_deref().and_then(uploaded) {
                    files.push(file);
                    *picture = None;
                }
            }
            let mut sent = Map::new();
            if let Some(text) = &mut card.description {
                let shown = book.text(text, mentioned);
                if is_kept(text, &shown) {
                    sent.insert("text".to_owned(), json!(text));
                }
                *text = shown;
            }
            let mut fields = Map::new();
            for (n, field) in card.fields.iter_mut().enumerate() {
                let shown = book.text(&field.value, mentioned);
                if is_kept(&field.value, &shown) {
                    fields.insert(n.to_string(), json!(field.value));
                }
                field.value = shown;
            }
            if !fields.is_empty() {
                sent.insert("fields".to_owned(), Value::Object(fields));
            }
            if !sent.is_empty() {
                kept.insert(n.to_string(), Value::Object(sent));
            }
            card
        })
        .collect();
    if !kept.is_empty() {
        keep.insert(CARD_TEXTS.to_owned(), Value::Object(kept));
    }
    written
}

/// The upload behind an address in Discord's own file store.
pub(super) fn uploaded(address: &str) -> Option<WantedFile> {
    let path = url::Url::parse(address).ok()?.path().to_owned();
    let mut parts = path.trim_start_matches('/').split('/');
    if !matches!(parts.next(), Some("attachments" | "ephemeral-attachments")) {
        return None;
    }
    let id = Snowflake::parse(parts.nth(1)?)?;
    Some(WantedFile {
        snowflake: id,
        address: address.to_owned(),
        filename: sanitize_display_filename(&percent_decoded(
            parts.next().unwrap_or("image").as_bytes(),
        )),
        size: 0,
        spoiler: false,
        voice: None,
        gif: None,
        is_link: false,
    })
}

pub(super) fn reaction_of(reaction: &inbound::Reaction, book: &Book) -> Option<String> {
    match reaction.emoji {
        Some(id) => match book.emoji.get(&id) {
            Some(known) => Some(known.id.to_string()),
            None => {
                let known = book.emoji_elsewhere.get(&id)?;
                Some(format!(":{}:", known.name))
            }
        },
        None => reaction_key(&reaction.name),
    }
}

fn rows(links: &[Vec<(String, String)>]) -> Option<String> {
    let cut = |text: &str, most: usize| text.chars().take(most).collect::<String>();
    let rows: Vec<ComponentRow> = links
        .iter()
        .take(MAX_ROWS)
        .map(|row| ComponentRow {
            buttons: row
                .iter()
                .filter(|(_, url)| {
                    url.len() <= 512 && (url.starts_with("https://") || url.starts_with("http://"))
                })
                .take(5)
                .map(|(label, url)| Button {
                    label: cut(label, 80),
                    emoji: None,
                    style: ButtonStyle::Link,
                    custom_id: None,
                    url: Some(url.clone()),
                    disabled: false,
                })
                .collect(),
            select: None,
        })
        .filter(|row| !row.buttons.is_empty())
        .collect();
    (!rows.is_empty())
        .then(|| serde_json::to_string(&rows).ok())
        .flatten()
}

#[cfg(test)]
mod tests {
    use super::super::book::KnownEmoji;
    use super::*;

    fn placed(value: Value, book: &Book) -> PlacedMessage {
        match map(&value, book).unwrap() {
            Mapped::Placed(message, _) => *message,
            _ => panic!("not placed"),
        }
    }

    fn message(fields: Value) -> Value {
        let mut value = json!({ "id": "175928847299117063", "type": 0, "content": "hi",
            "author": { "id": "7", "username": "sam" } });
        for (name, field) in fields.as_object().unwrap() {
            value[name] = field.clone();
        }
        value
    }

    #[test]
    fn names_are_written_so_that_nobody_here_is_meant() {
        let mut book = Book::default();
        book.members.insert(Snowflake(2), "bob".to_owned());
        book.emoji.insert(
            Snowflake(9),
            KnownEmoji {
                id: uuid::Uuid::nil(),
                name: "blob_2".to_owned(),
            },
        );
        let mapped = placed(
            message(json!({ "content": "<@1> <@2> <@3> <:Blob:9> a@b.c <#4>",
                "mentions": [{ "id": "1", "username": "ann", "global_name": "Ann" }] })),
            &book,
        );
        assert_eq!(mapped.content, "\\@Ann @bob <@3> :blob_2: a@b.c <#4>");
        assert!(mapped.extras.unwrap().contains("<@1> <@2> <@3> <:Blob:9>"));
    }

    #[test]
    fn a_plain_message_has_no_extras_and_brings_its_author() {
        let Mapped::Placed(mapped, person) = map(&message(json!({})), &Book::default()).unwrap()
        else {
            panic!()
        };
        assert_eq!(
            (mapped.extras, mapped.created_at),
            (None, 1_462_015_105_796)
        );
        assert_eq!(person.unwrap().username, "sam@discord");
    }

    #[test]
    fn an_uploaded_card_picture_becomes_a_file_and_a_link_preview_does_not_become_a_card() {
        let mapped = placed(
            message(json!({ "embeds": [
                { "type": "rich", "title": "t", "image": { "url": "https://cdn.discordapp.com/attachments/1/55/a.png?ex=1" } },
                { "type": "article", "title": "news", "url": "https://n" },
            ] })),
            &Book::default(),
        );
        assert_eq!(
            (mapped.cards.len(), mapped.cards[0].image.clone()),
            (1, None)
        );
        assert_eq!(
            (
                mapped.files[0].snowflake.0,
                mapped.files[0].filename.as_str()
            ),
            (55, "a.png")
        );
        assert!(mapped.extras.unwrap().contains("article"));
    }

    #[test]
    fn a_waveform_of_any_length_gets_sixty_four_points() {
        assert_eq!(squeeze(&[]), vec![0; 64]);
        assert_eq!(squeeze(&[7]), vec![7; 64]);
        let long: Vec<u8> = (0..=255).collect();
        assert_eq!(squeeze(&long)[..2], [3, 7]);
        assert_eq!(squeeze(&long[..100]).len(), 64);
    }

    #[test]
    fn a_reaction_with_an_emoji_from_elsewhere_is_kept_beside_the_message() {
        let mapped = placed(
            message(json!({ "reactions": [
                { "count": 3, "emoji": { "id": null, "name": "\u{1f44d}" } },
                { "count": 2, "emoji": { "id": "77", "name": "far" } },
            ] })),
            &Book::default(),
        );
        assert_eq!(mapped.reactions, [("\u{1f44d}".to_owned(), 3)]);
        assert!(mapped.extras.unwrap().contains("far"));
    }

    #[test]
    fn whoever_asked_to_be_left_out_is() {
        let mut book = Book::default();
        book.blocked
            .insert(crate::store::discord_import::person_tag(
                &book.key,
                Snowflake(7),
            ));
        assert!(matches!(
            map(&message(json!({})), &book),
            Some(Mapped::Blocked)
        ));
        let mapped = placed(
            message(json!({ "author": { "id": "8", "username": "x" }, "content": "<@7>" })),
            &book,
        );
        assert_eq!(mapped.content, "\\@Deleted user");
    }
}
