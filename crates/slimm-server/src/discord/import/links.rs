// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Links to files in Discord's own store. Their addresses run out, so the file is copied like one
//! that was uploaded, and a message that says nothing else loses the link.

use std::collections::{HashMap, HashSet};

use serde_json::Value;
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord::text::{FileLink, file_links, file_path};
use slimm_discord_reader::ReadError;

use super::files::{Files, LONGEST_REST, hang};
use super::gifs::found_in;
use super::job::{Job, Stop};
use crate::media::{percent_decoded, sanitize_display_filename};
use crate::push::spoiler_mask::mask_spoilers;
use crate::store::discord_import::{OpenFile, Origin, StoredFile, WantedFile};
use crate::store::now_ms;

const AT_ONCE: i64 = 200;
/// Nobody knows how large one is before it is here.
const EXPECTED_BYTES: i64 = 4 * 1024 * 1024;
/// Discord takes no longer list of addresses to renew.
const RENEWED_AT_ONCE: usize = 50;
/// An address that runs out within this many seconds may do so before its turn.
const SOON: i64 = 5 * 60;

/// The links to files in `text`, whose message has `embeds` and `files` already.
pub(super) fn wanted(
    stores: &[String],
    text: &str,
    embeds: &[Value],
    files: &[WantedFile],
) -> Vec<WantedFile> {
    let links = in_store(stores, text);
    if links.is_empty() {
        return Vec::new();
    }
    let masked = mask_spoilers(text);
    let open = in_store(stores, &masked);
    let shown = shown(stores, embeds);
    let mut found: Vec<WantedFile> = Vec::new();
    for link in &links {
        let id = link.id;
        if files.iter().chain(&found).any(|file| file.snowflake == id) {
            continue;
        }
        let count = |links: &[FileLink<'_>]| links.iter().filter(|one| one.id == id).count();
        let is_hidden = count(&links) > count(&open);
        let name = link.name.strip_prefix("SPOILER_");
        // Discord renews the address in an embed, and never the one in the text.
        let is_it = |address: &str| file_path(address) == Some(link.path);
        let addresses = shown.iter().filter(|(_, address)| is_it(address));
        let addresses = addresses.map(|(_, address)| address.clone());
        let addresses = addresses.chain([address_of(stores, link)]);
        found.push(WantedFile {
            snowflake: id,
            address: addresses.max_by_key(|a| expires(a)).unwrap_or_default(),
            filename: sanitize_display_filename(&percent_decoded(
                name.unwrap_or(link.name).as_bytes(),
            )),
            size: EXPECTED_BYTES,
            spoiler: is_hidden || name.is_some(),
            voice: None,
            gif: None,
            is_link: true,
        });
    }
    found
}

fn in_store<'a>(stores: &[String], text: &'a str) -> Vec<FileLink<'a>> {
    let links = file_links(text).into_iter();
    links
        .filter(|link| stores.iter().any(|store| store == link.store))
        .collect()
}

/// The files among `embeds`, each with the address Discord shows it at.
pub(super) fn shown(stores: &[String], embeds: &[Value]) -> Vec<(Snowflake, String)> {
    let of = |embed: &Value| -> Vec<(Snowflake, String)> {
        ["thumbnail", "image", "video"]
            .iter()
            .map(|part| &embed[part]["url"])
            .chain([&embed["url"]])
            .filter_map(Value::as_str)
            .flat_map(|url| in_store(stores, url))
            .map(|link| (link.id, address_of(stores, &link)))
            .collect()
    };
    embeds.iter().flat_map(of).collect()
}

/// Where the file itself is: the other store makes smaller pictures, as its query says.
fn address_of(stores: &[String], link: &FileLink<'_>) -> String {
    let store = stores.first().map_or(link.store, String::as_str);
    let signature: Vec<&str> = link
        .query
        .split('&')
        .filter(|part| ["ex=", "is=", "hm="].iter().any(|of| part.starts_with(of)))
        .collect();
    match signature.is_empty() {
        true => format!("{store}{}", link.path),
        false => format!("{store}{}?{}", link.path, signature.join("&")),
    }
}

/// When an address runs out, in seconds. One without a signature did long ago.
fn expires(address: &str) -> Option<i64> {
    let (_, query) = address.split_once('?')?;
    let at = query.split('&').find_map(|part| part.strip_prefix("ex="))?;
    i64::from_str_radix(at, 16).ok()
}

/// Asks for the files behind links in messages that were copied before those were.
pub(super) async fn of_earlier_messages(job: &Job) -> Result<(), Stop> {
    let stores = {
        let book = job.book.read().expect("nothing panics under this lock");
        book.stores.clone()
    };
    if stores.is_empty() {
        return Ok(());
    }
    let store = &job.state.store;
    let mut after = 0;
    loop {
        let messages = store
            .discord_messages_with_file_links(job.guild_column(), after, AT_ONCE)
            .await?;
        let Some((last, _)) = messages.last() else {
            return Ok(());
        };
        after = *last;
        let messages: Vec<_> = messages.into_iter().map(|(_, message)| message).collect();
        let found = found_in(job, &messages, |_, text, embeds| {
            wanted(&stores, text, embeds, &[])
        })?;
        if !found.is_empty() {
            store.want_earlier_files(&found).await?;
            job.new_files.notify_waiters();
        }
    }
}

/// Fetches what only links name, once all other files are here: many a link is to one of those.
pub(super) async fn copy(files: &mut Files) -> Result<(), Stop> {
    let mut after = 0;
    loop {
        files.before_new_lists();
        let store = &files.job.state.store;
        let open = store
            .open_discord_files(after, RENEWED_AT_ONCE as i64, true)
            .await?;
        let Some(last) = open.last() else {
            if after == 0 {
                return Ok(());
            }
            // From the start once more: a file to be tried again kept its old number.
            after = 0;
            continue;
        };
        after = last.id;
        for file in ready(files, open).await? {
            files.begin(file).await?;
            files.or_shut_out()?;
        }
        while files.step().await? {}
    }
}

/// Those of `open` that have to be fetched, at addresses that work. What is here already hangs on
/// its message then, and what is asked for twice waits until it came once.
pub(super) async fn ready(files: &mut Files, open: Vec<OpenFile>) -> Result<Vec<OpenFile>, Stop> {
    let job = files.job.clone();
    let ids: Vec<i64> = open.iter().map(|file| file.id).collect();
    let here = hang_what_is_here(&job, Some(&ids)).await?;
    let mut asked = HashSet::new();
    let mut rest: Vec<OpenFile> = open
        .into_iter()
        .filter(|file| !here.contains(&file.id))
        .filter(|file| !file.is_upload() || asked.insert(named_by(&file.address)))
        .collect();
    for file in rest.iter_mut().filter(|file| file.is_link) {
        let store = &job.state.store;
        let upload = store.open_discord_upload(file.snowflake, &file.address);
        let upload = upload.await?;
        if let Some((address, size)) = upload {
            (file.address, file.size) = (address, size);
        }
    }
    renew(files, &mut rest).await?;
    Ok(rest)
}

/// What tells the file at an address from all others.
fn named_by(address: &str) -> String {
    file_path(address).unwrap_or(address).to_owned()
}

/// Hangs files that came with another message where they wait: those of `only`, or all, also what
/// there was no room for. Returns which.
pub(super) async fn hang_what_is_here(
    job: &Job,
    only: Option<&[i64]>,
) -> Result<HashSet<i64>, Stop> {
    let mut hung = HashSet::new();
    if job.origin != Origin::Discord {
        return Ok(hung);
    }
    loop {
        let placing = job.state.media.blob_guard().await;
        let here = job.state.store.waiting_files_that_are_here(only).await?;
        if here.is_empty() {
            return Ok(hung);
        }
        let rows: Vec<_> = here
            .iter()
            .map(|file| {
                let stored = StoredFile {
                    sha256: file.sha256.clone(),
                    size: file.size,
                    content_type: file.content_type.clone(),
                    filename: file.filename.clone(),
                    full_size: 0,
                    small_sha256: None,
                    is_seen: false,
                };
                (file.row, stored)
            })
            .collect();
        hang(job, &rows, &[]).await?;
        drop(placing);
        hung.extend(here.iter().map(|file| file.row.id));
    }
}

/// Asks Discord for new addresses where the old ones ran out. Not everybody who stands between us
/// and Discord lets that through, and then the old ones are tried as they are: whatever goes wrong
/// with this question alone ends no copy.
async fn renew(files: &mut Files, open: &mut [OpenFile]) -> Result<(), Stop> {
    let soon = now_ms() / 1000 + SOON;
    let is_old = |file: &OpenFile| expires(&file.address).is_none_or(|at| at < soon);
    let has_run_out = |file: &OpenFile| file.is_link && (file.tries > 0 || is_old(file));
    let old: Vec<String> = open
        .iter()
        .filter(|file| has_run_out(file))
        .map(|file| file.address.clone())
        .collect();
    let mut lists: Vec<Vec<String>> = old.chunks(RENEWED_AT_ONCE).map(<[_]>::to_vec).collect();
    let mut fresh = HashMap::new();
    while let Some(mut list) = lists.pop() {
        if files.is_renewal_shut {
            break;
        }
        let asked = files.job.source.fresh_addresses(list.clone());
        match tokio::time::timeout(LONGEST_REST, asked).await {
            Ok(Ok(addresses)) => fresh.extend(
                addresses
                    .into_iter()
                    .map(|address| (named_by(&address), address)),
            ),
            // One address it does not like makes Discord refuse the whole list.
            Ok(Err(ReadError::Refused { status: 400, .. })) => {
                if list.len() > 1 {
                    let half = list.split_off(list.len() / 2);
                    lists.extend([list, half]);
                }
            }
            Ok(Err(err @ ReadError::Ended(_))) => return Err(err.into()),
            // A token that is really dead is noticed by all that is read.
            refused => {
                let why = refused.map_or_else(|_| "no answer in time".to_owned(), of_error);
                tracing::warn!(
                    why,
                    "addresses of linked files that ran out cannot be renewed"
                );
                files.is_renewal_shut = true;
            }
        }
    }
    for file in open.iter_mut().filter(|file| file.is_link) {
        if let Some(address) = fresh.remove(&named_by(&file.address)) {
            file.address = address;
        }
        file.has_run_out = files.is_renewal_shut && is_old(file);
    }
    Ok(())
}

fn of_error(answer: Result<Vec<String>, ReadError>) -> String {
    answer.err().map_or_else(String::new, |err| err.to_string())
}

/// The addresses Discord shows on one message, and on the one it forwards.
pub(super) fn shown_on(job: &Job, message: &Value) -> Vec<(Snowflake, String)> {
    let book = job.book.read().expect("nothing panics under this lock");
    let forwarded = &message["message_snapshots"][0]["message"];
    [message, forwarded]
        .iter()
        .flat_map(|said| shown(&book.stores, inbound::list(&said["embeds"])))
        .collect()
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    const CDN: &str = "https://cdn.discordapp.com";
    const MEDIA: &str = "https://media.discordapp.net";

    fn of(text: &str, embeds: &[Value]) -> Vec<WantedFile> {
        wanted(&[CDN.to_owned(), MEDIA.to_owned()], text, embeds, &[])
    }

    #[test]
    fn the_whole_file_is_asked_for_and_not_a_smaller_picture() {
        let link = format!("{MEDIA}/attachments/1/71/a.png?ex=6&is=5&hm=a&=&format=webp&width=9");
        let files = of(&link, &[]);
        assert_eq!(
            files[0].address,
            format!("{CDN}/attachments/1/71/a.png?ex=6&is=5&hm=a")
        );
        let unsigned = format!("{CDN}/attachments/1/71/a.png");
        assert_eq!(of(&unsigned, &[])[0].address, unsigned);
    }

    #[test]
    fn the_address_that_works_longest_is_taken() {
        let link = format!("{CDN}/attachments/1/71/a.png?ex=65d903de&is=5&hm=a&");
        let newer = format!("{CDN}/attachments/1/71/a.png?ex=6fffffff&is=5&hm=b");
        let embed = json!({ "type": "image", "url": link, "thumbnail": { "url": newer } });
        assert_eq!(of(&link, &[embed])[0].address, newer);
    }

    #[test]
    fn only_files_of_discord_are_asked_for_and_each_once() {
        let link = format!("{CDN}/attachments/1/71/a.png");
        assert_eq!(of("https://a.example/attachments/1/71/a.png", &[]).len(), 0);
        assert_eq!(of(&format!("{link} {link}?ex=5"), &[]).len(), 1);
        let has = of(&link, &[]);
        assert!(wanted(&[CDN.to_owned()], &link, &[], &has).is_empty());
    }

    #[test]
    fn a_file_is_covered_when_its_link_or_its_name_is() {
        let link = format!("{CDN}/attachments/1/71/a.png");
        let is_hidden = |text: &str| of(text, &[])[0].spoiler;
        assert!(is_hidden(&format!("||{link}||")));
        assert!(!is_hidden(&format!("||so|| {link}")));
        let covered = format!("{CDN}/attachments/1/71/SPOILER_a.png");
        let file = &of(&covered, &[])[0];
        assert_eq!((file.spoiler, file.filename.as_str()), (true, "a.png"));
    }
}
