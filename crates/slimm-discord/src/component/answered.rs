// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Components as Discord gives them back: a key without a value is left out, unless its
//! description says the key is always there.

use serde_json::{Map, Value};

use super::{CONTAINER, Component, FILE, GALLERY, SEPARATOR, THUMBNAIL, numbered};
use crate::ids::Snowflake;

/// What is known about a picture or file a component shows.
#[derive(Debug, Clone, Default)]
pub struct Media {
    pub id: Snowflake,
    pub url: String,
    /// Its name and size, when it came with the message.
    pub attached: Option<(String, i64)>,
}

/// `media` says what the address in a component stands for.
pub fn answered(components: Vec<Component>, media: &impl Fn(&str) -> Media) -> Vec<Component> {
    let mut components = numbered(components);
    for component in &mut components {
        complete(component, media);
    }
    components
}

/// Changes the addresses of pictures and files, for a reader who gets other ones.
pub fn readdress(components: &mut [Component], change: &impl Fn(&str) -> Option<String>) {
    for component in components {
        let key = if component.kind == FILE {
            "file"
        } else {
            "media"
        };
        let items = component
            .extra
            .get_mut("items")
            .and_then(Value::as_array_mut);
        for item in items.into_iter().flatten() {
            item.get_mut(key)
                .into_iter()
                .for_each(|media| readdress_one(media, change));
        }
        if let Some(media) = component.extra.get_mut(key) {
            readdress_one(media, change);
        }
        for child in component.children_mut() {
            readdress(std::slice::from_mut(child), change);
        }
    }
}

fn readdress_one(media: &mut Value, change: &impl Fn(&str) -> Option<String>) {
    for key in ["url", "proxy_url"] {
        let address = media.get_mut(key).filter(|address| address.is_string());
        if let Some(address) = address
            && let Some(new) = change(address.as_str().unwrap_or_default())
        {
            *address = new.into();
        }
    }
}

fn complete(component: &mut Component, media: &impl Fn(&str) -> Media) {
    let extra = &mut component.extra;
    without_nulls(extra);
    match component.kind {
        CONTAINER => always(
            extra,
            [("accent_color", Value::Null), ("spoiler", false.into())],
        ),
        SEPARATOR => always(extra, [("spacing", 1.into()), ("divider", true.into())]),
        THUMBNAIL => shown(extra, media),
        GALLERY => {
            let items = extra.get_mut("items").and_then(Value::as_array_mut);
            for item in items.into_iter().flatten().filter_map(Value::as_object_mut) {
                shown(item, media);
            }
        }
        FILE => {
            let found = unfurl(extra, "file", media).and_then(|media| media.attached);
            let (name, size) = found.unzip();
            always(extra, [("name", name.into()), ("size", size.into())]);
            always(extra, [("spoiler", false.into())]);
        }
        _ => {}
    }
    if component.is_select() {
        component.min_values.get_or_insert(1);
        component.max_values.get_or_insert(1);
    }
    for child in component.children_mut() {
        complete(child, media);
    }
}

/// A picture with its description.
fn shown(one: &mut Map<String, Value>, media: &impl Fn(&str) -> Media) {
    unfurl(one, "media", media);
    always(
        one,
        [("description", Value::Null), ("spoiler", false.into())],
    );
}

fn unfurl(
    one: &mut Map<String, Value>,
    key: &str,
    media: &impl Fn(&str) -> Media,
) -> Option<Media> {
    let sent = one.get_mut(key)?.as_object_mut()?;
    let found = media(sent.get("url")?.as_str()?);
    sent.insert("id".to_owned(), found.id.to_string().into());
    for key in ["url", "proxy_url"] {
        sent.insert(key.to_owned(), found.url.clone().into());
    }
    Some(found)
}

fn always<const N: usize>(one: &mut Map<String, Value>, keys: [(&str, Value); N]) {
    for (key, value) in keys {
        one.entry(key).or_insert(value);
    }
}

fn without_nulls(one: &mut Map<String, Value>) {
    one.retain(|_, value| !value.is_null());
    one.values_mut().for_each(clean);
}

fn clean(value: &mut Value) {
    match value {
        Value::Object(one) => without_nulls(one),
        Value::Array(all) => all.iter_mut().for_each(clean),
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn read_back(sent: Value) -> Value {
        let media = |url: &str| Media {
            id: Snowflake(7),
            url: url.replace("attachment://", "https://files.example/"),
            attached: Some(("a.txt".to_owned(), 3)),
        };
        let sent = serde_json::from_value(json!([sent])).unwrap();
        serde_json::to_value(&answered(sent, &media)[0]).unwrap()
    }

    #[test]
    fn a_file_says_where_and_how_large_it_is() {
        let sent = json!({"type": 13, "file": {"url": "attachment://a.txt"}, "name": null});
        let url = "https://files.example/a.txt";
        let file = json!({"id": "7", "url": url, "proxy_url": url});
        let whole = json!({"type": 13, "id": 1, "file": file, "name": "a.txt", "size": 3, "spoiler": false});
        assert_eq!(read_back(sent), whole);
    }

    #[test]
    fn what_was_said_stays_and_an_unknown_piece_only_loses_what_is_empty() {
        let sent = json!({"type": 14, "id": 9, "spacing": 2, "divider": false});
        assert_eq!(read_back(sent.clone()), sent);
        let sent = json!({"type": 99, "id": 9, "a": null, "b": [{"c": null, "d": 0}]});
        let left = json!({"type": 99, "id": 9, "b": [{"d": 0}]});
        assert_eq!(read_back(sent), left);
    }

    #[test]
    fn what_stands_beside_a_section_is_numbered_and_counted_too() {
        let button = json!({"type": 2, "style": 1, "custom_id": "a", "label": null});
        let sent =
            json!({"type": 9, "components": [{"type": 10, "content": "x"}], "accessory": button});
        let back = read_back(sent);
        let beside = json!({"type": 2, "id": 3, "style": 1, "custom_id": "a"});
        assert_eq!(back["accessory"], beside);
    }
}
