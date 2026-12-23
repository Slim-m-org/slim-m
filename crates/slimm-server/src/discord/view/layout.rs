// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which files of a message stand at a place of their own in its layout.

use serde_json::Value;
use slimm_discord::component::Component;

use crate::discord::extras::Extras;
use crate::discord::native::dto::Attachment as NativeFile;

/// The names of the files that `sent` shows at a place of their own.
pub(super) fn placed(sent: &[Component]) -> Vec<String> {
    let mut found = Vec::new();
    let mut note = |media: Option<&Value>| {
        let url = media.and_then(|media| media["url"].as_str());
        let name = url.and_then(|url| url.strip_prefix("attachment://"));
        found.extend(name.map(str::to_owned));
    };
    for component in sent {
        component.walk(&mut |one| {
            note(one.extra.get("media"));
            note(one.extra.get("file"));
            let items = one.extra.get("items").and_then(Value::as_array);
            items
                .into_iter()
                .flatten()
                .for_each(|item| note(item.get("media")));
        });
    }
    found
}

/// Whether the bot sent `file` under the name of a spoiler. One that only the layout hides
/// keeps the name it came with.
pub(super) fn is_named_spoiler(file: &NativeFile, extras: &Extras) -> bool {
    file.spoiler && !placed(&extras.layout).contains(&file.filename)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_file_is_found_wherever_the_layout_shows_it() {
        let sent = serde_json::json!([{"type": 17, "components": [
            {"type": 14},
            {"type": 12, "items": [{"media": {"url": "attachment://a.png"}},
                {"media": {"url": "https://example.org/b.png"}, "spoiler": true}]},
            {"type": 13, "file": {"url": "attachment://c.txt"}},
        ]}]);
        let sent: Vec<Component> = serde_json::from_value(sent).unwrap();
        assert_eq!(placed(&sent), ["a.png", "c.txt"]);
    }
}
