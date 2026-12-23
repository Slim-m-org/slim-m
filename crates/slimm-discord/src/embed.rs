// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Embeds, as a bot sends them and reads them back.

use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Embed {
    #[serde(rename = "type", skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub title: Option<String>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub description: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_number"
    )]
    pub color: Option<i64>,
    /// ISO 8601 text; some libraries send epoch milliseconds instead.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timestamp: Option<Value>,
    #[serde(
        skip_serializing_if = "Vec::is_empty",
        deserialize_with = "null_is_empty"
    )]
    pub fields: Vec<EmbedField>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub author: Option<EmbedAuthor>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub footer: Option<EmbedFooter>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub image: Option<EmbedMedia>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub thumbnail: Option<EmbedMedia>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub video: Option<EmbedMedia>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider: Option<EmbedProvider>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct EmbedField {
    /// Discord takes an empty name or value, and refuses an absent one.
    #[serde(deserialize_with = "crate::loose::maybe_text")]
    pub name: Option<String>,
    #[serde(deserialize_with = "crate::loose::maybe_text")]
    pub value: Option<String>,
    #[serde(deserialize_with = "crate::loose::flag")]
    pub inline: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct EmbedAuthor {
    #[serde(deserialize_with = "crate::loose::text")]
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub icon_url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub proxy_icon_url: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct EmbedFooter {
    #[serde(deserialize_with = "crate::loose::text")]
    pub text: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub icon_url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub proxy_icon_url: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct EmbedMedia {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub proxy_url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub width: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub height: Option<i64>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct EmbedProvider {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
}

impl Embed {
    pub fn timestamp_ms(&self) -> Option<i64> {
        match self.timestamp.as_ref()? {
            Value::String(text) => crate::time::parse(text),
            Value::Number(number) => number.as_i64(),
            _ => None,
        }
    }

    /// The form Discord sends back: a `rich` type, and one spelling of the time.
    pub fn echoed(mut self) -> Self {
        self.kind = Some(self.kind.unwrap_or_else(|| "rich".to_owned()));
        self.timestamp = self.timestamp_ms().map(|ms| crate::time::iso(ms).into());
        self
    }
}

/// Reads `null` as an empty list, which several libraries send for "nothing here".
pub(crate) fn null_is_empty<'de, D, T>(from: D) -> Result<Vec<T>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de>,
{
    Ok(Option::<Vec<T>>::deserialize(from)?.unwrap_or_default())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_sent_embed_reads_back_with_one_time_form() {
        let sent = serde_json::json!({
            "title": "Hi", "fields": null, "timestamp": "2016-04-30T11:18:25Z",
            "footer": {"text": "f", "icon_url": "https://example.org/i.png"},
        });
        let back =
            serde_json::to_value(serde_json::from_value::<Embed>(sent).unwrap().echoed()).unwrap();
        assert_eq!(back["type"], "rich");
        assert_eq!(back["timestamp"], "2016-04-30T11:18:25.000000+00:00");
        assert_eq!(back["footer"]["icon_url"], "https://example.org/i.png");
        assert!(back.get("fields").is_none());
    }

    #[test]
    fn a_number_is_a_time_too() {
        let embed: Embed = serde_json::from_value(serde_json::json!({"timestamp": 5})).unwrap();
        assert_eq!(embed.timestamp_ms(), Some(5));
    }
}
