// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How a push names the channel a message or call is in.

use crate::ids::ChannelId;
use crate::store::Store;

use super::envelope::{MAX_PREVIEW_CATEGORY_CHARS, MAX_PREVIEW_NAME_CHARS, truncate};

const SEPARATOR: &str = " \u{b7} ";

/// `chat · Gaming` for a channel in a category, `chat` for a top-level one, and empty when
/// the name is (a DM), since there is nothing to place. The category is the part
/// that is cut first because the name is what the member recognises.
pub(super) fn channel_label(name: &str, category: Option<&str>) -> String {
    let name = name.trim();
    if name.is_empty() {
        return String::new();
    }
    let name = truncate(name, MAX_PREVIEW_NAME_CHARS, false);
    match category.map(str::trim).filter(|c| !c.is_empty()) {
        Some(category) => {
            let category = truncate(category, MAX_PREVIEW_CATEGORY_CHARS, false);
            format!("{name}{SEPARATOR}{category}")
        }
        None => name,
    }
}

/// `chat · thread` for a reply in a thread off `chat`, so the member knows where it is.
pub(super) fn thread_label(parent_name: &str) -> String {
    let parent = channel_label(parent_name, None);
    if parent.is_empty() {
        return String::new();
    }
    format!("{parent}{SEPARATOR}thread")
}

/// The label for `channel_id`, or `None` when the channel no longer resolves.
pub(super) async fn resolve(
    store: &Store,
    channel_id: ChannelId,
) -> anyhow::Result<Option<String>> {
    let Some(channel) = store.channel(channel_id).await? else {
        return Ok(None);
    };
    if channel.parent_message_id.is_some() {
        let Some(parent) = store.thread_parent(channel_id).await? else {
            return Ok(None);
        };
        let Some(parent_channel) = store.channel(parent.parent_channel_id).await? else {
            return Ok(None);
        };
        return Ok(Some(thread_label(&parent_channel.name)));
    }
    let category = match channel.category_id {
        Some(id) if !channel.name.trim().is_empty() => store.category(id).await?.map(|c| c.name),
        _ => None,
    };
    Ok(Some(channel_label(&channel.name, category.as_deref())))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_categorised_channel_names_its_category_after_it() {
        assert_eq!(channel_label("chat", Some("Gaming")), "chat \u{b7} Gaming");
    }

    #[test]
    fn a_thread_names_its_parent_channel() {
        assert_eq!(thread_label("chat"), "chat \u{b7} thread");
        assert_eq!(thread_label("  "), "");
    }

    #[test]
    fn a_top_level_channel_stays_bare() {
        assert_eq!(channel_label("chat", None), "chat");
        assert_eq!(channel_label("chat", Some("  ")), "chat");
    }

    #[test]
    fn a_dm_or_thread_with_an_empty_name_has_no_label_even_in_a_category() {
        assert_eq!(channel_label("", Some("Gaming")), "");
        assert_eq!(channel_label("  ", None), "");
    }

    #[test]
    fn the_category_is_capped_on_its_own_and_the_name_is_never_cut_for_it() {
        let name = "n".repeat(MAX_PREVIEW_NAME_CHARS);
        let label = channel_label(&name, Some(&"c".repeat(200)));
        let (kept_name, kept_category) = label.split_once(SEPARATOR).unwrap();
        assert_eq!(kept_name, name);
        assert_eq!(kept_category.chars().count(), MAX_PREVIEW_CATEGORY_CHARS);
    }
}
