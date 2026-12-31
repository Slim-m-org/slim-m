// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Links to gifs, which Discord shows as short silent videos. The video is copied and not the gif,
//! which is many times larger, and not only its address, so that no reader's app asks a stranger.

use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound_cards::{Gif, read_gifs};

use super::job::{Job, Stop};
use crate::media::sanitize_display_filename;
use crate::push::spoiler_mask::mask_spoilers;
use crate::store::discord_import::{EarlierMessage, WantedFile, WantedGif};

const AT_ONCE: i64 = 200;
/// Discord does not say how large one is; most are smaller.
const EXPECTED_BYTES: i64 = 1024 * 1024;
/// A larger one is no small video of a gif.
pub(super) const MOST_BYTES: u64 = 10 * 1024 * 1024;
/// Discord shows no more cards on one message.
const MOST_ON_ONE: usize = 10;

/// The gifs among `embeds`, which belong to a message that says `text`.
pub(super) fn wanted(message: Snowflake, text: &str, embeds: &[Value]) -> Vec<WantedFile> {
    let gifs = read_gifs(embeds);
    let only = (gifs.len() == 1).then(|| only_link(text)).flatten();
    gifs.into_iter()
        .take(MOST_ON_ONE)
        .map(|gif| {
            let is_hidden = is_hidden(text, &gif.link);
            file_of(message, gif, only, is_hidden)
        })
        .collect()
}

fn links_of(text: &str) -> Vec<&str> {
    text.split(|c: char| c.is_whitespace() || "<>()[]|".contains(c))
        .filter(|word| word.starts_with("https://") || word.starts_with("http://"))
        .collect()
}

/// Whether the link of a gif stands behind a spoiler, or may be the one that does: Discord can
/// name the page a bit differently.
fn is_hidden(text: &str, link: &str) -> bool {
    let shown = mask_spoilers(text);
    let (all, shown) = (links_of(text), links_of(&shown));
    let count = |links: &[&str]| links.iter().filter(|one| **one == link).count();
    match count(&all) {
        0 => all.len() > shown.len(),
        all => all > count(&shown),
    }
}

/// The text, when it is one address and nothing else. Discord may name the page a bit differently.
fn only_link(text: &str) -> Option<&str> {
    let text = text.trim();
    let is_link = text.starts_with("https://") || text.starts_with("http://");
    (is_link && !text.contains(char::is_whitespace)).then_some(text)
}

fn file_of(message: Snowflake, gif: Gif, only_link: Option<&str>, is_hidden: bool) -> WantedFile {
    let name = url::Url::parse(&gif.link).ok().and_then(|link| {
        let last = link.path_segments()?.rfind(|part| !part.is_empty())?;
        Some(last.to_owned())
    });
    WantedFile {
        // Gifs have no number of their own.
        snowflake: message,
        filename: sanitize_display_filename(&format!("{}.mp4", name.as_deref().unwrap_or("gif"))),
        size: EXPECTED_BYTES,
        spoiler: is_hidden,
        voice: None,
        address: gif.address,
        gif: Some(WantedGif {
            link: only_link.map_or(gif.link, str::to_owned),
            elsewhere: gif.elsewhere,
            size: gif.size,
        }),
        is_link: false,
    }
}

/// Asks for the gifs of messages that were copied before gifs were, from what was kept of them.
pub(super) async fn of_earlier_messages(job: &Job) -> Result<(), Stop> {
    let store = &job.state.store;
    let mut after = None;
    loop {
        let messages = store
            .discord_messages_without_their_gifs(job.guild_column(), after, AT_ONCE)
            .await?;
        let Some(last) = messages.last() else {
            return Ok(());
        };
        after = Some(last.id);
        let found = found_in(job, &messages, wanted)?;
        if !found.is_empty() {
            store.want_earlier_files(&found).await?;
            job.new_files.notify_waiters();
        }
    }
}

/// What `wanted` finds in messages that were copied from Discord, by their number there, their
/// text and their embeds.
pub(super) fn found_in<'a>(
    job: &Job,
    messages: &'a [EarlierMessage],
    wanted: impl Fn(Snowflake, &str, &[Value]) -> Vec<WantedFile>,
) -> anyhow::Result<Vec<(&'a EarlierMessage, Vec<WantedFile>)>> {
    let mut found = Vec::new();
    for message in messages {
        let Some(number) = Snowflake::imported_from(message.id, Kind::Message, &job.key) else {
            continue;
        };
        let extras: Value = serde_json::from_str(&message.extras)?;
        let embeds = slimm_discord::inbound::list(&extras["embeds"]);
        let files = wanted(number, &message.text, embeds);
        if !files.is_empty() {
            found.push((message, files));
        }
    }
    Ok(found)
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn embed(link: &str) -> Value {
        json!({ "type": "gifv", "url": link, "video": { "url": "https://media.tenor.com/a/b.mp4" } })
    }

    #[test]
    fn a_text_that_is_one_link_is_the_link_of_its_gif() {
        let of = |text: &str, links: &[&str]| -> Vec<String> {
            let embeds: Vec<Value> = links.iter().map(|link| embed(link)).collect();
            let files = wanted(Snowflake(1), text, &embeds).into_iter();
            files.map(|file| file.gif.unwrap().link).collect()
        };
        let (page, posted) = (
            "https://tenor.com/view/a-1",
            "https://tenor.com/view/a-1?x=1",
        );
        assert_eq!(of(posted, &[page]), [posted]);
        assert_eq!(of(&format!("see {posted}"), &[page]), [page]);
        assert_eq!(
            of("a b", &[page, "https://b.example/"]),
            [page, "https://b.example/"]
        );
    }

    #[test]
    fn a_gif_is_covered_when_its_link_is() {
        let of = |text: &str, link: &str| wanted(Snowflake(1), text, &[embed(link)])[0].spoiler;
        let (cat, dog) = ("https://b.example/cat", "https://b.example/cats");
        assert!(of(&format!("||{cat}||"), cat));
        assert!(of(&format!("no {dog}, ||look: {cat} !|| no"), cat));
        assert!(!of(&format!("{dog} ||{cat}||"), dog));
        assert!(!of(&format!("{cat} ||a word||"), cat));
        assert!(!of(&format!("||{cat}"), cat), "nothing closes it");
        // Named differently than it was posted: only one behind the bars can be hidden.
        assert!(of(&format!("||{cat}?x=1||"), cat));
        assert!(!of(&format!("{cat}?x=1 ||a word||"), cat));
        assert!(of(&format!("{cat} and ||{cat}||"), cat));
    }

    #[test]
    fn a_gif_is_named_after_its_page() {
        let name = |link| wanted(Snowflake(1), "", &[embed(link)])[0].filename.clone();
        assert_eq!(name("https://klipy.com/gifs/some-name"), "some-name.mp4");
        assert_eq!(name("https://klipy.com/"), "gif.mp4");
    }
}
