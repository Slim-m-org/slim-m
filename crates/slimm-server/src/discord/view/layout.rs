// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A sent layout as Discord gives it back: every piece numbered, what was left out filled
//! in, and each picture with the address it can be loaded from.

use serde_json::{Map, Value, json};
use slimm_discord::attachment::Attachment;
use slimm_discord::component::{
    CONTAINER, Component, FILE, MEDIA_GALLERY, SEPARATOR, THUMBNAIL, numbered,
};

use crate::discord::extras::Extras;
use crate::discord::native::dto::Attachment as NativeFile;

/// What Discord says of a picture it has loaded, and of one it has not.
const LOADED: u8 = 2;
const LOADING: u8 = 1;

pub(super) fn received(sent: Vec<Component>, files: &[Attachment]) -> Vec<Component> {
    let mut shown = numbered(sent);
    for one in &mut shown {
        fill(one, files);
    }
    shown
}

fn fill(one: &mut Component, files: &[Attachment]) {
    let rest = &mut one.extra;
    let mut or = |name: &str, value: Value| {
        rest.entry(name).or_insert(value);
    };
    match one.kind {
        CONTAINER => or("spoiler", json!(false)),
        SEPARATOR => {
            or("divider", json!(true));
            or("spacing", json!(1));
        }
        THUMBNAIL => picture(rest, files),
        MEDIA_GALLERY => {
            let items = rest.get_mut("items").and_then(Value::as_array_mut);
            for item in items.into_iter().flatten().filter_map(Value::as_object_mut) {
                picture(item, files);
            }
        }
        FILE => {
            or("spoiler", json!(false));
            if let Some(media) = rest.get_mut("file") {
                let found = resolve(media, files);
                let found = found.map(|file| (json!(file.filename), json!(file.size)));
                let (name, size) = found.unwrap_or_default();
                rest.insert("name".to_owned(), name);
                rest.insert("size".to_owned(), size);
            }
        }
        _ => {}
    }
    let single = [&mut one.component, &mut one.accessory];
    let single = single.into_iter().filter_map(Option::as_deref_mut);
    for child in one.components.iter_mut().chain(single) {
        fill(child, files);
    }
}

fn picture(item: &mut Map<String, Value>, files: &[Attachment]) {
    item.entry("description").or_insert(Value::Null);
    item.entry("spoiler").or_insert(json!(false));
    if let Some(media) = item.get_mut("media") {
        resolve(media, files);
    }
}

/// The file `media` names, whose address it then holds.
fn resolve<'a>(media: &mut Value, files: &'a [Attachment]) -> Option<&'a Attachment> {
    let url = media.get("url")?.as_str()?.to_owned();
    let Some(name) = url.strip_prefix("attachment://") else {
        *media = json!({
            "url": url, "proxy_url": url, "width": null, "height": null,
            "content_type": null, "loading_state": LOADING, "flags": 0,
        });
        return None;
    };
    let file = files.iter().find(|file| file.filename == name)?;
    *media = json!({
        "url": file.url, "proxy_url": file.proxy_url, "width": file.width, "height": file.height,
        "content_type": file.content_type, "loading_state": LOADED, "flags": 0,
        "attachment_id": file.id,
    });
    Some(file)
}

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
    fn a_file_comes_back_with_its_address_and_everything_has_its_defaults() {
        let sent = json!([{"type": 17, "components": [
            {"type": 14},
            {"type": 12, "items": [{"media": {"url": "attachment://a.png"}},
                {"media": {"url": "https://example.org/b.png"}, "spoiler": true}]},
            {"type": 13, "file": {"url": "attachment://a.png"}},
        ]}]);
        let sent: Vec<Component> = serde_json::from_value(sent).unwrap();
        assert_eq!(placed(&sent), ["a.png", "a.png"]);
        let file = Attachment {
            filename: "a.png".to_owned(),
            url: "https://here.example/a.png".to_owned(),
            size: 5,
            ..Attachment::default()
        };
        let shown = serde_json::to_value(received(sent, &[file])).unwrap();
        assert_eq!(shown[0]["spoiler"], false);
        let inside = &shown[0]["components"];
        assert_eq!(
            (&inside[0]["divider"], &inside[0]["spacing"]),
            (&json!(true), &json!(1))
        );
        let items = &inside[1]["items"];
        assert_eq!(items[0]["media"]["url"], "https://here.example/a.png");
        assert_eq!(
            (&items[0]["spoiler"], &items[1]["spoiler"]),
            (&json!(false), &json!(true))
        );
        assert_eq!(items[1]["media"]["url"], "https://example.org/b.png");
        assert_eq!(
            (&inside[2]["name"], &inside[2]["size"]),
            (&json!("a.png"), &json!(5))
        );
    }
}
