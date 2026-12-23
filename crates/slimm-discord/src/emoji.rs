// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Custom emoji, and the short form reactions and buttons use.

use serde::ser::SerializeMap;
use serde::{Deserialize, Deserializer, Serialize, Serializer};

use crate::ids::Snowflake;
use crate::user::User;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Emoji {
    pub id: Snowflake,
    pub name: String,
    pub roles: Vec<Snowflake>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user: Option<User>,
    pub require_colons: bool,
    pub managed: bool,
    pub animated: bool,
    pub available: bool,
}

/// An emoji inside another object: `id` is null for a Unicode one.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PartialEmoji {
    #[serde(deserialize_with = "real_id")]
    pub id: Option<Snowflake>,
    pub name: Option<String>,
    #[serde(
        skip_serializing_if = "std::ops::Not::not",
        deserialize_with = "crate::loose::flag"
    )]
    pub animated: bool,
}

/// Some libraries write a Unicode emoji with the id 0, which no custom one has.
fn real_id<'de, D: Deserializer<'de>>(from: D) -> Result<Option<Snowflake>, D::Error> {
    let id = Option::<Snowflake>::deserialize(from)?;
    Ok(id.filter(|id| *id != Snowflake(0)))
}

impl PartialEmoji {
    pub fn unicode(name: impl Into<String>) -> Self {
        Self {
            name: Some(name.into()),
            ..Self::default()
        }
    }

    pub fn custom(id: Snowflake, name: impl Into<String>, animated: bool) -> Self {
        Self {
            id: Some(id),
            name: Some(name.into()),
            animated,
        }
    }

    /// As a component has it, where a Unicode emoji has no `id` at all.
    #[expect(clippy::ref_option, reason = "serde passes a reference")]
    pub(crate) fn without_nulls<S: Serializer>(
        emoji: &Option<Self>,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        let mut map = serializer.serialize_map(None)?;
        if let Some(Self { id, name, animated }) = emoji {
            if let Some(id) = id {
                map.serialize_entry("id", id)?;
            }
            map.serialize_entry("name", name.as_deref().unwrap_or_default())?;
            if *animated {
                map.serialize_entry("animated", animated)?;
            }
        }
        map.end()
    }

    /// The form used in a reaction's address: the character itself, or `name:id`.
    pub fn parse_path(text: &str) -> Self {
        let bare = text.trim_start_matches("a:");
        match bare
            .rsplit_once(':')
            .map(|(n, id)| (n, Snowflake::parse(id)))
        {
            Some((name, Some(Snowflake(0)))) => Self::unicode(name),
            Some((name, Some(id))) => Self::custom(id, name, text.starts_with("a:")),
            _ => Self::unicode(text),
        }
    }
}

/// One emoji's count on a message.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Reaction {
    pub emoji: PartialEmoji,
    pub count: i64,
    pub count_details: ReactionCounts,
    pub burst_colors: Vec<String>,
    pub me: bool,
    pub me_burst: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ReactionCounts {
    pub burst: i64,
    pub normal: i64,
}

impl Reaction {
    pub fn new(emoji: PartialEmoji, count: i64, me: bool) -> Self {
        Self {
            emoji,
            count,
            count_details: ReactionCounts {
                burst: 0,
                normal: count,
            },
            me,
            ..Self::default()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_reaction_address_is_a_character_or_a_name_and_an_id() {
        assert_eq!(
            PartialEmoji::parse_path("\u{1f44d}"),
            PartialEmoji::unicode("\u{1f44d}")
        );
        let blob = PartialEmoji::custom(Snowflake(12), "blob", false);
        assert_eq!(PartialEmoji::parse_path("blob:12"), blob);
        let moving = PartialEmoji::custom(Snowflake(12), "blob", true);
        assert_eq!(PartialEmoji::parse_path("a:blob:12"), moving);
        assert_eq!(
            PartialEmoji::parse_path("a:b"),
            PartialEmoji::unicode("a:b")
        );
    }

    #[test]
    fn the_id_0_is_that_of_a_unicode_emoji() {
        let mark = "\u{23ee}";
        assert_eq!(
            PartialEmoji::parse_path(&format!("{mark}:0")),
            PartialEmoji::unicode(mark)
        );
        for id in [
            serde_json::json!(0),
            serde_json::json!("0"),
            serde_json::json!(null),
        ] {
            let sent = serde_json::json!({"id": id, "name": mark});
            let read: PartialEmoji = serde_json::from_value(sent).unwrap();
            assert_eq!(read, PartialEmoji::unicode(mark), "{id}");
        }
    }
}
