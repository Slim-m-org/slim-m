// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages laid out with the newer components, shown here as text, pictures and controls.

use serde_json::Value;
use slimm_discord::component::{ACTION_ROW, BUTTON, CONTAINER, Component, SECTION, TEXT_DISPLAY};
use slimm_discord::embed::{Embed, EmbedMedia};
use slimm_discord::error::FieldErrors;

use super::components::check_control;
use super::controls;
use crate::components::{MAX_BUTTONS_PER_ROW, MAX_ROWS};

const THUMBNAIL: u8 = 11;
const GALLERY: u8 = 12;
const COMPONENTS_MAX: usize = 40;
const TEXT_MAX: usize = 4000;
const PICTURES_MAX: usize = 10;

#[derive(Default)]
pub(super) struct Flat {
    pub(super) text: String,
    pub(super) pictures: Vec<Embed>,
    pub(super) rows: Vec<Component>,
}

pub(super) fn check(components: &[Component], wrong: &mut FieldErrors) {
    let (mut count, mut text) = (0, 0);
    for component in components {
        component.walk(&mut |one| {
            count += 1;
            text += one
                .content
                .as_ref()
                .map_or(0, |content| content.chars().count());
        });
    }
    if count > COMPONENTS_MAX {
        let said = "The total number of components may not exceed 40.";
        wrong.add("components", "BASE_TYPE_MAX_LENGTH", said);
    }
    if text > TEXT_MAX {
        let said = "The total text of all components may not exceed 4000 characters.";
        wrong.add("components", "BASE_TYPE_MAX_LENGTH", said);
    }
    for (index, component) in components.iter().enumerate() {
        for control in controls(component) {
            check_control(control, &format!("components.{index}"), wrong);
        }
    }
}

/// The layout in reading order: its texts, its pictures, and its controls in rows of five.
pub(super) fn flatten(components: &[Component]) -> Flat {
    let mut flat = Flat::default();
    let mut texts = Vec::new();
    for component in components {
        collect(component, &mut texts, &mut flat);
    }
    flat.text = texts.join("\n");
    flat.pictures.truncate(PICTURES_MAX);
    flat.rows = packed(flat.rows);
    flat
}

fn collect(component: &Component, texts: &mut Vec<String>, flat: &mut Flat) {
    match component.kind {
        TEXT_DISPLAY => texts.extend(component.content.clone()),
        ACTION_ROW => flat.rows.push(component.clone()),
        BUTTON => flat.rows.push(Component::row(vec![component.clone()])),
        SECTION | CONTAINER => {
            for child in &component.components {
                collect(child, texts, flat);
            }
            let beside = component.extra.get("accessory").cloned();
            if let Some(beside) = beside.and_then(|sent| serde_json::from_value(sent).ok()) {
                collect(&beside, texts, flat);
            }
        }
        THUMBNAIL => flat.pictures.extend(picture(component.extra.get("media"))),
        GALLERY => {
            let items = component.extra.get("items").and_then(Value::as_array);
            let media = items
                .into_iter()
                .flatten()
                .map(|item| picture(item.get("media")));
            flat.pictures.extend(media.flatten());
        }
        _ => {}
    }
}

fn picture(media: Option<&Value>) -> Option<Embed> {
    let url = media?
        .get("url")?
        .as_str()
        .filter(|url| url.starts_with("http"))?;
    Some(Embed {
        image: Some(EmbedMedia {
            url: Some(url.to_owned()),
            ..EmbedMedia::default()
        }),
        ..Embed::default()
    })
}

/// Joins short button rows, since a native message takes only five rows.
fn packed(rows: Vec<Component>) -> Vec<Component> {
    if rows.len() <= MAX_ROWS {
        return rows;
    }
    let buttons = |row: &Component| row.components.iter().all(|one| one.kind == BUTTON);
    let mut out: Vec<Component> = Vec::new();
    for row in rows {
        match out.last_mut() {
            Some(last)
                if buttons(last)
                    && buttons(&row)
                    && last.components.len() + row.components.len() <= MAX_BUTTONS_PER_ROW =>
            {
                last.components.extend(row.components);
            }
            _ => out.push(row),
        }
    }
    out.truncate(MAX_ROWS);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_container_becomes_text_pictures_and_rows() {
        let sent = json!([{"type": 17, "components": [
            {"type": 10, "content": "# Title"},
            {"type": 9, "components": [{"type": 10, "content": "body"}],
             "accessory": {"type": 2, "style": 1, "custom_id": "go", "label": "Go"}},
            {"type": 12, "items": [{"media": {"url": "https://example.org/a.png"}}]},
        ]}]);
        let flat = flatten(&serde_json::from_value::<Vec<Component>>(sent).unwrap());
        assert_eq!(flat.text, "# Title\nbody");
        assert_eq!(flat.pictures.len(), 1);
        assert_eq!(flat.rows[0].components[0].custom_id.as_deref(), Some("go"));
    }

    #[test]
    fn many_single_buttons_share_rows() {
        let one = |n: usize| {
            let button = json!({"type": 2, "custom_id": n.to_string()});
            json!({"type": 1, "components": [button]})
        };
        let rows: Vec<Component> =
            serde_json::from_value((0..12).map(one).collect::<Value>()).unwrap();
        assert_eq!(packed(rows).len(), 3);
    }
}
