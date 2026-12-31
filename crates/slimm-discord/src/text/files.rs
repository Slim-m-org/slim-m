// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Links to files in Discord's own store, as people paste them into messages.

use std::ops::Range;

use super::code_end;
use crate::ids::Snowflake;

/// A link to an uploaded file. Whether its store is Discord's is for the caller to see.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileLink<'a> {
    pub range: Range<usize>,
    /// What stands before the path, such as `https://cdn.discordapp.com`.
    pub store: &'a str,
    pub path: &'a str,
    pub query: &'a str,
    pub id: Snowflake,
    pub name: &'a str,
}

/// Every link to a file outside code, in order.
pub fn file_links(text: &str) -> Vec<FileLink<'_>> {
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(step) = text[at..].find(['h', '`']) {
        at += step;
        if let Some(end) = code_end(text, at) {
            at = end;
            continue;
        }
        let rest = &text[at..];
        if !rest.starts_with("https://") && !rest.starts_with("http://") {
            at += 1;
            continue;
        }
        let end = rest.find(|c| !is_of_address(c)).unwrap_or(rest.len());
        // The end of a sentence is no part of it.
        let address = rest[..end].trim_end_matches(['.', ':', '?']);
        found.extend(read(address, at));
        at += address.len();
    }
    found
}

/// The path of a file's address, which names it whole: channel, number and name.
pub fn file_path(address: &str) -> Option<&str> {
    file_links(address).first().map(|link| link.path)
}

fn is_of_address(c: char) -> bool {
    c.is_ascii_alphanumeric() || "-._~:/?=&%+".contains(c)
}

fn read(address: &str, at: usize) -> Option<FileLink<'_>> {
    let (place, query) = address.split_once('?').unwrap_or((address, ""));
    let mut parts = place.rsplitn(5, '/');
    let (name, id, channel) = (parts.next()?, parts.next()?, parts.next()?);
    if !matches!(parts.next()?, "attachments" | "ephemeral-attachments") || name.is_empty() {
        return None;
    }
    let store = parts.next()?;
    Snowflake::parse(channel)?;
    Some(FileLink {
        range: at..at + address.len(),
        store,
        path: &place[store.len()..],
        query,
        id: Snowflake::parse(id)?,
        name,
    })
}

/// `text` without its links to one file. `None` when it has none, or says something beside links.
pub fn without_file_link(text: &str, file: Snowflake) -> Option<String> {
    let links = file_links(text);
    if !links.iter().any(|link| link.id == file) {
        return None;
    }
    let is_frame = |c: char| c.is_whitespace() || "<>|".contains(c);
    let (mut rest, mut before) = (String::new(), 0);
    for link in &links {
        let between = &text[before..link.range.start];
        if !between.chars().all(is_frame) {
            return None;
        }
        rest.push_str(between);
        if link.id != file {
            rest.push_str(&text[link.range.clone()]);
        }
        before = link.range.end;
    }
    let end = &text[before..];
    if !end.chars().all(is_frame) {
        return None;
    }
    rest.push_str(end);
    if links.iter().all(|link| link.id == file) {
        return Some(String::new());
    }
    Some(rest.replace("<>", "").replace("||||", "").trim().to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    const CAT: &str = "https://cdn.discordapp.com/attachments/1/71/cat.png?ex=6&is=5&hm=a&";
    const DOG: &str = "https://media.discordapp.net/ephemeral-attachments/1/72/dog.mp4";

    fn ids(text: &str) -> Vec<u64> {
        file_links(text).iter().map(|link| link.id.0).collect()
    }

    #[test]
    fn a_link_is_read_in_all_its_parts() {
        let text = format!("see {CAT}, or");
        let [link] = &file_links(&text)[..] else {
            panic!("one link")
        };
        assert_eq!(&text[link.range.clone()], CAT);
        assert_eq!(link.store, "https://cdn.discordapp.com");
        assert_eq!(link.path, "/attachments/1/71/cat.png");
        assert_eq!((link.query, link.name), ("ex=6&is=5&hm=a&", "cat.png"));
    }

    #[test]
    fn links_are_found_between_words_and_signs_but_not_in_code() {
        assert_eq!(ids(&format!("<{CAT}> ||{DOG}|| [a]({CAT})")), [71, 72, 71]);
        assert_eq!(ids(&format!("`{CAT}` ```\n{CAT}``` {DOG}.")), [72]);
        assert_eq!(file_links(&format!("{DOG}."))[0].name, "dog.mp4");
        for other in [
            "https://cdn.discordapp.com/emojis/12.png",
            "https://cdn.discordapp.com/attachments/1/71/",
            "https://cdn.discordapp.com/attachments/1/x/cat.png",
            "https://cdn.discordapp.com/attachments/71/cat.png",
            "https://discord.com/channels/1/2/3",
            "http",
            "",
        ] {
            assert!(ids(other).is_empty(), "{other}");
        }
    }

    #[test]
    fn a_path_is_the_same_wherever_and_however_long_the_address_works() {
        assert_eq!(file_path(CAT), Some("/attachments/1/71/cat.png"));
        assert_eq!(file_path(CAT.split('?').next().unwrap()), file_path(CAT));
        assert_eq!(file_path("stickers/71.png"), None);
    }

    #[test]
    fn a_link_goes_only_where_nothing_else_is_said() {
        let without = |text: &str| without_file_link(text, Snowflake(71));
        for alone in [
            CAT.to_owned(),
            format!(" <{CAT}>\n"),
            format!("|| {CAT} ||"),
            format!("{CAT} {CAT}"),
        ] {
            assert_eq!(without(&alone).as_deref(), Some(""), "{alone}");
        }
        for kept in [
            format!("look {CAT}"),
            format!("{CAT}!"),
            DOG.to_owned(),
            format!("`{CAT}`"),
        ] {
            assert_eq!(without(&kept), None, "{kept}");
        }
        assert_eq!(
            without(&format!("<{CAT}>\n<{DOG}>")),
            Some(format!("<{DOG}>"))
        );
        assert_eq!(
            without(&format!("||{CAT}|| ||{DOG}||")),
            Some(format!("||{DOG}||"))
        );
    }
}
