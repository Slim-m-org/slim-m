// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Embeds a bot sends: Discord's limits, and the native form.

use serde_json::{Value, json};
use slimm_discord::embed::Embed;
use slimm_discord::error::FieldErrors;
use slimm_discord::text::{NativeNames, to_native, with_standard_emoji};

use crate::discord::extras::EmbedExtra;
use crate::hidden_chars::{SPACER, draws_nothing, one_line};

const EMBEDS_MAX: usize = 10;
const FIELDS_MAX: usize = 25;
const TOTAL_MAX: usize = 6000;

pub(super) fn texts(embed: &Embed) -> impl Iterator<Item = &str> {
    let fields = embed.fields.iter();
    let fields = fields
        .flat_map(|field| [field.name.as_deref(), field.value.as_deref()])
        .flatten();
    let heads = [embed.title.as_deref(), embed.description.as_deref()];
    let author = embed.author.as_ref().map(|author| author.name.as_str());
    let footer = embed.footer.as_ref().map(|footer| footer.text.as_str());
    let heads = heads.into_iter().chain([author, footer]).flatten();
    heads.chain(fields)
}

pub(super) fn check(embeds: &[Embed], wrong: &mut FieldErrors) {
    if embeds.len() > EMBEDS_MAX {
        wrong.add(
            "embeds",
            "BASE_TYPE_MAX_LENGTH",
            "Must be 10 or fewer in length.",
        );
    }
    let mut total = 0;
    for (index, embed) in embeds.iter().enumerate() {
        check_one(embed, &format!("embeds.{index}"), wrong);
        total += texts(embed).map(|text| text.chars().count()).sum::<usize>();
    }
    if total > TOTAL_MAX {
        let said = "Embed size exceeds maximum size of 6000";
        wrong.add("embeds", "MAX_EMBED_SIZE_EXCEEDED", said);
    }
}

fn check_one(embed: &Embed, at: &str, wrong: &mut FieldErrors) {
    let at = |field: &str| format!("{at}.{field}");
    let author = embed.author.as_ref().map(|author| &author.name);
    let footer = embed.footer.as_ref().map(|footer| &footer.text);
    for (field, text, max) in [
        ("title", embed.title.as_ref(), 256),
        ("description", embed.description.as_ref(), 4096),
        ("author.name", author, 256),
        ("footer.text", footer, 2048),
    ] {
        wrong.length(&at(field), text.map_or("", String::as_str), 0, max);
    }
    if embed.fields.len() > FIELDS_MAX {
        wrong.add(
            &at("fields"),
            "BASE_TYPE_MAX_LENGTH",
            "Must be 25 or fewer in length.",
        );
    }
    for (number, field) in embed.fields.iter().enumerate() {
        for (part, text, max) in [("name", &field.name, 256), ("value", &field.value, 1024)] {
            let place = at(&format!("fields.{number}.{part}"));
            match text {
                None => wrong.required(&place),
                Some(text) => wrong.length(&place, text, 0, max),
            }
        }
    }
    if embed.time().is_err() {
        let said = "Could not parse the timestamp. Should be ISO8601.";
        wrong.add(&at("timestamp"), "DATE_TIME_TYPE_PARSE", said);
    }
    for (part, url) in links(embed) {
        let known = ["http://", "https://", "attachment://"];
        if !known.iter().any(|scheme| url.starts_with(scheme)) {
            let said = "Scheme must be one of ('http', 'https').";
            wrong.add(&at(part), "URL_TYPE_INVALID_SCHEME", said);
        }
    }
}

fn links(embed: &Embed) -> impl Iterator<Item = (&'static str, &str)> {
    let image = embed.image.as_ref().and_then(|image| image.url.as_deref());
    let thumbnail = embed
        .thumbnail
        .as_ref()
        .and_then(|thumb| thumb.url.as_deref());
    let author = embed
        .author
        .as_ref()
        .and_then(|author| author.url.as_deref());
    let all = [
        ("url", embed.url.as_deref()),
        ("image.url", image),
        ("thumbnail.url", thumbnail),
        ("author.url", author),
    ];
    let set = all
        .into_iter()
        .filter_map(|(part, url)| url.map(|url| (part, url)));
    set.filter(|(_, url)| !url.is_empty())
}

/// The bodies the native send takes, and what to keep beside each.
pub(crate) fn to_bodies(sent: Vec<Embed>, names: &NativeNames) -> (Vec<Value>, Vec<EmbedExtra>) {
    let mut native = Vec::with_capacity(sent.len());
    let mut kept = Vec::with_capacity(sent.len());
    for mut embed in sent {
        embed.kind = Some("rich".to_owned());
        let embed = embed.echoed();
        let shown = translated(&embed, names);
        native.push(body(&shown));
        kept.push(EmbedExtra::new(embed, &shown));
    }
    (native, kept)
}

/// The same embed with its mentions written the native way. An embed never pings anybody.
fn translated(embed: &Embed, names: &NativeNames) -> Embed {
    let text = |text: &mut String| *text = with_standard_emoji(&to_native(text, names, None));
    let heading = |head: &mut String| {
        text(head);
        let line = one_line(head);
        // A blank name is a spacer, which the native form knows too.
        if !line.trim().is_empty() {
            *head = line;
        }
    };
    let mut shown = embed.clone();
    shown.title.iter_mut().for_each(heading);
    shown.description.iter_mut().for_each(text);
    shown
        .author
        .iter_mut()
        .for_each(|author| heading(&mut author.name));
    shown
        .footer
        .iter_mut()
        .for_each(|footer| heading(&mut footer.text));
    for field in &mut shown.fields {
        field.name.iter_mut().for_each(heading);
        field.value.iter_mut().for_each(text);
        for part in [&mut field.name, &mut field.value] {
            // Empty is fine on Discord, and the native form writes it as a spacer.
            if part.as_ref().is_none_or(|text| draws_nothing(text)) {
                *part = Some(SPACER.to_owned());
            }
        }
    }
    shown
}

/// Libraries send empty objects for parts nobody set; those are left out, as Discord does.
fn body(embed: &Embed) -> Value {
    let web = |url: Option<&String>| {
        let url = url.filter(|url| url.starts_with("http"));
        url.map(|url| json!({"url": url}))
    };
    let link = |url: &&String| url.starts_with("http");
    let author = embed
        .author
        .as_ref()
        .filter(|author| !draws_nothing(&author.name));
    let footer = embed
        .footer
        .as_ref()
        .filter(|footer| !draws_nothing(&footer.text));
    let fields = embed
        .fields
        .iter()
        .map(|field| json!({"name": field.name, "value": field.value, "inline": field.inline}));
    json!({
        "title": embed.title.as_ref().filter(|title| !draws_nothing(title)),
        "description": embed.description,
        "url": embed.url.as_ref().filter(link),
        "color": embed.color,
        "timestamp": embed.timestamp_ms(),
        "author": author.map(|a| json!({"name": a.name, "url": a.url.as_ref().filter(link)})),
        "footer": footer.map(|f| json!({"text": f.text})),
        "image": web(embed.image.as_ref().and_then(|image| image.url.as_ref())),
        "thumbnail": web(embed.thumbnail.as_ref().and_then(|thumb| thumb.url.as_ref())),
        "fields": fields.collect::<Vec<_>>(),
    })
}

/// The address of each picture in embeds of the native form.
pub(super) fn pictures(embeds: &mut [Value]) -> impl Iterator<Item = &mut String> {
    let parts = embeds.iter_mut().filter_map(Value::as_object_mut);
    let parts = parts.flat_map(|embed| embed.iter_mut());
    let pictures = parts.filter(|(name, _)| *name == "image" || *name == "thumbnail");
    pictures.filter_map(|(_, picture)| match picture.get_mut("url") {
        Some(Value::String(url)) => Some(url),
        _ => None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn embed(json: Value) -> Embed {
        serde_json::from_value(json).unwrap()
    }

    #[test]
    fn each_mistake_is_named_at_its_place() {
        let sent = embed(json!({
            "title": "x".repeat(257),
            "fields": [{"value": "v"}],
            "image": {"url": "ftp://x"},
        }));
        let mut wrong = FieldErrors::default();
        check(&[sent], &mut wrong);
        let said = serde_json::to_value(wrong.into_body()).unwrap();
        let first = &said["errors"]["embeds"]["0"];
        let code = |place: &Value| place["_errors"][0]["code"].clone();
        assert_eq!(code(&first["title"]), "BASE_TYPE_MAX_LENGTH");
        assert_eq!(code(&first["fields"]["0"]["name"]), "BASE_TYPE_REQUIRED");
        assert_eq!(code(&first["image"]["url"]), "URL_TYPE_INVALID_SCHEME");
    }

    #[test]
    fn empty_parts_are_left_out_and_not_refused() {
        let sent = embed(json!({
            "description": "x", "image": {}, "thumbnail": {}, "author": {}, "footer": {},
        }));
        let mut wrong = FieldErrors::default();
        check(std::slice::from_ref(&sent), &mut wrong);
        assert!(wrong.is_empty());
        let native = body(&sent);
        for part in ["image", "thumbnail", "author", "footer"] {
            assert!(native[part].is_null(), "{part}");
        }
    }
}
