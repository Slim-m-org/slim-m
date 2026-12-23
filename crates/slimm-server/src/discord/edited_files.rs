// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which files a message has after an edit, a channel's message or a private one.

use slimm_discord::error::FieldErrors;
use uuid::Uuid;

use super::cdn::file_id;
use super::compose::{Draft, FILES_MAX, Kept, native_ids};
use super::extras::Extras;
use super::fault::Answer;

/// A file a message has after an edit, with the description the edit gives it.
type Held = (String, Option<String>);

/// The files after the edit, or `None` when it does not touch them.
pub(super) fn files_after<'a>(
    before: (Uuid, impl Iterator<Item = &'a str>),
    placed: &[&str],
    draft: &Draft,
) -> Answer<Option<Vec<Held>>> {
    let new = native_ids(&draft.files, false);
    if new.is_empty() && draft.keep.is_none() {
        return Ok(None);
    }
    merged(before, (draft.keep.as_deref(), placed), &new).map(Some)
}

/// New files come after those that stay, and all stay unless the edit lists the ones it keeps.
/// One that is `placed` in the layout stays unlisted: a bot does not read it as an attachment.
fn merged<'a>(
    (message, before): (Uuid, impl Iterator<Item = &'a str>),
    (keep, placed): (Option<&[Kept]>, &[&str]),
    new: &[&str],
) -> Answer<Vec<Held>> {
    let mut held: Vec<Held> = Vec::new();
    for file in before {
        let number = file_id(message, file);
        match keep.map(|keep| keep.iter().find(|kept| kept.id == number)) {
            None => held.push((file.to_owned(), None)),
            Some(Some(kept)) => held.push((file.to_owned(), kept.description.clone())),
            Some(None) if placed.contains(&file) => held.push((file.to_owned(), None)),
            Some(None) => {}
        }
    }
    for id in new {
        if !held.iter().any(|(known, _)| known == id) {
            held.push(((*id).to_owned(), None));
        }
    }
    if held.len() > FILES_MAX {
        let said = "Must be 10 or fewer in length.";
        return Err(FieldErrors::one("attachments", "BASE_TYPE_MAX_LENGTH", said).into());
    }
    Ok(held)
}

/// Brings the descriptions in line with the files a message has now.
pub(super) fn describe(extras: &mut Extras, files: &[Held], draft: &Draft) {
    for (id, text) in files {
        match text.as_deref() {
            None => {}
            Some("") => drop(extras.descriptions.remove(id)),
            Some(text) => drop(extras.descriptions.insert(id.clone(), text.to_owned())),
        }
    }
    let new = draft.extras.descriptions.clone();
    extras.descriptions.extend(new);
    let held = |id: &String| files.iter().any(|(held, _)| held == id);
    extras.descriptions.retain(|id, _| held(id));
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(range: std::ops::Range<usize>) -> Vec<String> {
        range.map(|n| format!("{n:064x}")).collect()
    }

    fn count(before: &[String], keep: Option<&[Kept]>, new: &[String]) -> Answer<usize> {
        let new: Vec<&str> = new.iter().map(String::as_str).collect();
        let before = before.iter().map(String::as_str);
        merged((Uuid::now_v7(), before), (keep, &[]), &new).map(|files| files.len())
    }

    #[test]
    fn a_message_never_gets_more_than_ten_files() {
        let new = ids(100..109);
        assert_eq!(count(&ids(0..1), None, &new).unwrap(), 10);
        assert!(count(&ids(0..2), None, &new).is_err());
        assert_eq!(count(&ids(0..9), Some(&[]), &new).unwrap(), 9);
    }

    #[test]
    fn a_file_sent_again_is_not_there_twice() {
        let before = ids(0..2);
        assert_eq!(count(&before, None, &before[..1]).unwrap(), 2);
    }
}
