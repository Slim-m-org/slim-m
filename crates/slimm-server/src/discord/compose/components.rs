// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Buttons and menus a bot sends, made into the native ones.
//!
//! Native buttons draw only the Space's own emoji and always have a label; native
//! menus hold texts only. The nearest native control is shown, and what the bot asked for
//! is kept so that it reads its own message back unchanged.

use std::collections::HashMap;

use slimm_discord::component::{
    ACTION_ROW, BUTTON, CHANNEL_SELECT, Component, MENTIONABLE_SELECT, ROLE_SELECT, STRING_SELECT,
    STYLE_DANGER, STYLE_LINK, STYLE_PRIMARY, STYLE_SECONDARY, STYLE_SUCCESS, USER_SELECT,
};
use slimm_discord::emoji::PartialEmoji;
use slimm_discord::error::FieldErrors;
use slimm_discord::ids::Snowflake;
use slimm_discord::text::with_standard_emoji;

use super::controls;
use crate::components::{
    Button, ButtonStyle, ComponentRow, MAX_BUTTONS_PER_ROW, MAX_LABEL_CHARS, MAX_ROWS, Select,
    SelectOption,
};
use crate::discord::extras::{ControlExtra, Extras};
use crate::discord::view::View;
use crate::hidden_chars::{draws_nothing, plain_label};
use crate::ids::UserId;

const OPTIONS_MAX: usize = 25;
/// Discord lets an option run longer than a native label or description may.
const OPTION_TEXT_MAX: usize = 100;
/// Stands in for a button that has neither a label nor an emoji with a name.
const NO_LABEL: &str = "\u{b7}";

pub(super) fn check(rows: &[Component], wrong: &mut FieldErrors) {
    if rows.len() > MAX_ROWS {
        wrong.add(
            "components",
            "BASE_TYPE_BAD_LENGTH",
            "Must be between 1 and 5 in length.",
        );
    }
    let mut seen = std::collections::HashSet::new();
    for (index, row) in rows.iter().enumerate() {
        let at = format!("components.{index}");
        if row.kind != ACTION_ROW {
            let said = "Value of field \"type\" must be one of (1,).";
            wrong.add(&format!("{at}.type"), "UNION_TYPE_CHOICES", said);
            continue;
        }
        if row.components.is_empty() || row.components.len() > MAX_BUTTONS_PER_ROW {
            let said = "Must be between 1 and 5 in length.";
            wrong.add(&format!("{at}.components"), "BASE_TYPE_BAD_LENGTH", said);
        }
        for (number, one) in row.components.iter().enumerate() {
            let at = format!("{at}.components.{number}");
            check_control(one, &at, wrong);
            if let Some(id) = &one.custom_id
                && !seen.insert(id)
            {
                let said = "Component custom id cannot be duplicated";
                wrong.add(
                    &format!("{at}.custom_id"),
                    "COMPONENT_CUSTOM_ID_DUPLICATED",
                    said,
                );
            }
        }
    }
}

pub(super) fn check_control(one: &Component, at: &str, wrong: &mut FieldErrors) {
    let field = |name: &str| format!("{at}.{name}");
    if one.kind == BUTTON {
        check_button(one, at, wrong);
    } else if one.is_select() {
        if one.custom_id.is_none() {
            wrong.required(&field("custom_id"));
        }
        let options = one.options.as_deref().unwrap_or_default();
        if one.kind == STRING_SELECT && !(1..=OPTIONS_MAX).contains(&options.len()) {
            let said = "Must be between 1 and 25 in length.";
            wrong.add(&field("options"), "BASE_TYPE_BAD_LENGTH", said);
        }
        for (number, option) in options.iter().enumerate() {
            let part = |name: &str| field(&format!("options.{number}.{name}"));
            wrong.length(&part("label"), &option.label, 1, OPTION_TEXT_MAX);
            wrong.length(&part("value"), &option.value, 1, OPTION_TEXT_MAX);
            let about = option.description.as_deref().unwrap_or("");
            wrong.length(&part("description"), about, 0, OPTION_TEXT_MAX);
        }
    } else {
        let said = "Value of field \"type\" must be one of (2, 3, 5, 6, 7, 8).";
        wrong.add(&field("type"), "UNION_TYPE_CHOICES", said);
    }
    if let Some(id) = &one.custom_id {
        wrong.length(&field("custom_id"), id, 1, 100);
    }
}

fn check_button(one: &Component, at: &str, wrong: &mut FieldErrors) {
    let link = one.style == Some(STYLE_LINK);
    if !one
        .style
        .is_some_and(|style| (STYLE_PRIMARY..=STYLE_LINK).contains(&style))
    {
        let said = "Value must be one of (1, 2, 3, 4, 5).";
        wrong.add(&format!("{at}.style"), "BASE_TYPE_CHOICES", said);
    }
    if link && one.url.is_none() {
        wrong.add(at, "BUTTON_COMPONENT_URL_REQUIRED", "A url is required");
    }
    if !link && one.custom_id.is_none() {
        wrong.add(
            at,
            "BUTTON_COMPONENT_CUSTOM_ID_REQUIRED",
            "A custom id is required",
        );
    }
    let label = one.label.as_deref().unwrap_or("");
    wrong.length(&format!("{at}.label"), label, 0, MAX_LABEL_CHARS);
}

/// The names of the Space's own emoji that some controls use, by their number.
pub(super) type Emoji = HashMap<Snowflake, String>;

/// Looked up only when a control names one.
pub(super) async fn emoji_for(view: &View, components: &[Component]) -> anyhow::Result<Emoji> {
    let mut wanted = false;
    for component in components {
        component.walk(&mut |one| wanted |= one.emoji.as_ref().is_some_and(|e| e.id.is_some()));
    }
    match wanted {
        true => Ok(view.emoji_names().await?.into_iter().collect()),
        false => Ok(Emoji::new()),
    }
}

pub(super) async fn to_rows(
    view: &View,
    rows: Vec<Component>,
    (emoji, extras): (&Emoji, &mut Extras),
) -> anyhow::Result<Vec<ComponentRow>> {
    let mut native = Vec::with_capacity(rows.len());
    for row in &rows {
        let mut made = ComponentRow {
            buttons: Vec::new(),
            select: None,
        };
        for one in controls(row) {
            if one.kind == BUTTON {
                made.buttons.push(button(one, emoji, extras));
                continue;
            }
            let menu = menu(view, one, extras).await?;
            // The native side refuses an empty menu, and a menu nobody can use is no loss.
            if !menu.options.is_empty() {
                made.select = Some(menu);
            }
        }
        if made.select.is_some() || !made.buttons.is_empty() {
            native.push(made);
        }
    }
    Ok(native)
}

/// The plain text a control shows. A custom emoji has no character of its own, so
/// beside a text it is left out and alone it is written by name.
pub(crate) fn label(text: Option<&str>, emoji: Option<&PartialEmoji>) -> String {
    let text = text
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(with_standard_emoji);
    let name = emoji.and_then(|e| Some((e.id, e.name.as_deref().filter(|n| !n.is_empty())?)));
    let whole = match (name, text) {
        (Some((None, mark)), Some(text)) => format!("{} {text}", with_standard_emoji(mark)),
        (Some((None, mark)), None) => with_standard_emoji(mark),
        (Some((Some(_), name)), None) => format!(":{name}:"),
        (_, Some(text)) => text,
        (None, None) => NO_LABEL.to_owned(),
    };
    match plain_label(&whole) {
        plain if draws_nothing(&plain) => NO_LABEL.to_owned(),
        plain => plain.chars().take(MAX_LABEL_CHARS).collect(),
    }
}

/// Smaller text on a control, left out when there is nothing to see.
pub(crate) fn small_text(text: Option<&String>) -> Option<String> {
    let plain = plain_label(&with_standard_emoji(text?));
    (!draws_nothing(&plain)).then_some(plain)
}

pub(super) fn button(sent: &Component, emoji: &Emoji, extras: &mut Extras) -> Button {
    let number = sent.emoji.as_ref().and_then(|emoji| emoji.id);
    let ours = number.and_then(|number| emoji.get(&number)).cloned();
    let named = match (&sent.emoji, &ours) {
        (Some(sent), Some(name)) => Some(PartialEmoji {
            name: Some(name.clone()),
            ..sent.clone()
        }),
        (sent, _) => sent.clone(),
    };
    let shown = label(sent.label.as_deref(), named.as_ref());
    let link = sent.style == Some(STYLE_LINK);
    let kept = ControlExtra {
        no_label: sent.label.is_none(),
        label: sent.label.clone().filter(|label| *label != shown),
        emoji: sent.emoji.clone(),
        ..ControlExtra::default()
    };
    let button = Button {
        label: shown,
        style: match sent.style {
            Some(STYLE_LINK) => ButtonStyle::Link,
            Some(STYLE_SECONDARY) => ButtonStyle::Secondary,
            Some(STYLE_SUCCESS) => ButtonStyle::Success,
            Some(STYLE_DANGER) => ButtonStyle::Danger,
            _ => ButtonStyle::Primary,
        },
        custom_id: sent.custom_id.clone().filter(|_| !link),
        url: sent.url.clone().filter(|_| link),
        emoji: ours,
        disabled: sent.disabled,
    };
    if kept != ControlExtra::default()
        && let Some(name) = button.custom_id.as_ref().or(button.url.as_ref())
    {
        extras.controls.insert(name.clone(), kept);
    }
    button
}

async fn menu(view: &View, sent: &Component, extras: &mut Extras) -> anyhow::Result<Select> {
    let id = sent.custom_id.clone().unwrap_or_default();
    let mut kept = ControlExtra::default();
    let options = if sent.kind == STRING_SELECT {
        texts_menu(sent, &mut kept)
    } else {
        kept.kind = Some(sent.kind);
        kept.channel_types = sent.extra.get("channel_types").cloned();
        filled(view, sent.kind).await?
    };
    if kept != ControlExtra::default() {
        extras.controls.insert(id.clone(), kept);
    }
    let count = u8::try_from(options.len()).unwrap_or(u8::MAX).max(1);
    let bound = |value: Option<i64>, low: u8| {
        let value = value.and_then(|value| u8::try_from(value).ok());
        value.unwrap_or(1).clamp(low, count)
    };
    let max_values = bound(sent.max_values, 1);
    Ok(Select {
        custom_id: id,
        placeholder: small_text(sent.placeholder.as_ref()),
        options,
        min_values: bound(sent.min_values, 0).min(max_values),
        max_values,
        disabled: sent.disabled,
    })
}

fn texts_menu(sent: &Component, kept: &mut ControlExtra) -> Vec<SelectOption> {
    let mut options = Vec::new();
    for option in sent.options.as_deref().unwrap_or_default() {
        let shown = label(Some(&option.label), option.emoji.as_ref());
        if shown != option.label {
            kept.option_labels
                .insert(option.value.clone(), option.label.clone());
        }
        if let Some(emoji) = &option.emoji {
            kept.option_emoji
                .insert(option.value.clone(), emoji.clone());
        }
        let about = small_text(option.description.as_ref());
        options.push(SelectOption {
            label: shown,
            value: option.value.clone(),
            description: about,
        });
    }
    options
}

/// The first people, roles or channels, for a menu that Discord's client fills itself.
async fn filled(view: &View, kind: u8) -> anyhow::Result<Vec<SelectOption>> {
    let mut found: Vec<(String, String)> = Vec::new();
    if kind == USER_SELECT || kind == MENTIONABLE_SELECT {
        for person in view.member_people(None, OPTIONS_MAX).await? {
            let id = view.ids().user(UserId(person.id)).await?;
            let name = person.nickname.unwrap_or(person.account_display_name);
            found.push((id.to_string(), name));
        }
    }
    if kind == ROLE_SELECT || kind == MENTIONABLE_SELECT {
        for role in view.roles().await?.iter().filter(|role| !role.is_everyone) {
            let id = view.ids().role(role.id).await?;
            found.push((id.to_string(), role.name.clone()));
        }
    }
    if kind == CHANNEL_SELECT {
        for (channel, _) in view.visible().await? {
            if channel.parent_message_id.is_none() && !channel.name.is_empty() {
                let id = view.ids().channel(channel.id).await?;
                found.push((id.to_string(), channel.name.clone()));
            }
        }
    }
    let first = found.into_iter().take(OPTIONS_MAX);
    Ok(first
        .map(|(value, name)| SelectOption {
            label: name.chars().take(MAX_LABEL_CHARS).collect(),
            value,
            description: None,
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn made(sent: Value) -> (Button, Extras) {
        let mut extras = Extras::default();
        let button = button(
            &serde_json::from_value(sent).unwrap(),
            &Emoji::from([(Snowflake(7), "ours".to_owned())]),
            &mut extras,
        );
        (button, extras)
    }

    #[test]
    fn a_green_button_with_only_an_emoji_still_has_a_label() {
        let emoji = json!({"id": null, "name": "\u{2705}"});
        let (made, extras) =
            made(json!({"type": 2, "style": 3, "custom_id": "ok", "emoji": emoji}));
        assert_eq!(
            (made.label.as_str(), made.style),
            ("\u{2705}", ButtonStyle::Success)
        );
        assert!(extras.controls["ok"].no_label);
    }

    #[test]
    fn an_emoji_shows_in_a_label_whichever_way_it_was_written() {
        let beside = json!({"type": 2, "style": 1, "custom_id": "a", "label": "Go",
            "emoji": {"name": "\u{1f389}"}});
        assert_eq!(made(beside).0.label, "\u{1f389} Go");
        let inside = json!({"type": 2, "style": 1, "custom_id": "a", "label": ":tada: Go"});
        let (shown, extras) = made(inside);
        assert_eq!(shown.label, "\u{1f389} Go");
        assert_eq!(extras.controls["a"].label.as_deref(), Some(":tada: Go"));
    }

    #[test]
    fn only_an_emoji_this_space_has_is_drawn_and_it_goes_by_its_name_here() {
        let sent = |id: &str| {
            json!({"type": 2, "style": 1, "custom_id": "a",
                "emoji": {"id": id, "name": "Theirs"}})
        };
        let ours = made(sent("7")).0;
        assert_eq!(
            (ours.emoji.as_deref(), ours.label.as_str()),
            (Some("ours"), ":ours:")
        );
        let unknown = made(sent("8")).0;
        assert_eq!((unknown.emoji, unknown.label.as_str()), (None, ":Theirs:"));
    }

    #[test]
    fn a_plain_button_needs_nothing_kept() {
        let (made, extras) = made(json!({"type": 2, "style": 4, "custom_id": "no", "label": "No"}));
        assert_eq!(made.style, ButtonStyle::Danger);
        assert!(extras.controls.is_empty());
    }

    #[test]
    fn a_button_without_an_id_is_refused_at_its_place() {
        let rows = json!([{"type": 1, "components": [{"type": 2, "style": 1, "label": "x"}]}]);
        let mut wrong = FieldErrors::default();
        check(
            &serde_json::from_value::<Vec<Component>>(rows).unwrap(),
            &mut wrong,
        );
        let said = serde_json::to_value(wrong.into_body()).unwrap();
        let place = &said["errors"]["components"]["0"]["components"]["0"]["_errors"][0]["code"];
        assert_eq!(place, "BUTTON_COMPONENT_CUSTOM_ID_REQUIRED");
    }
}
