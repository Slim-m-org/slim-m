// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the host answers, as far as this server passes it on. A field it does not know stays out,
//! so nothing about a person gets through by itself.

use serde::{Deserialize, Deserializer, Serialize};

use crate::hidden_chars::name_from_elsewhere;

const LONGEST_NAME: usize = 100;
const LONGEST_WORD: usize = 40;
const LONGEST_ADDRESS: usize = 2000;
const MOST_ENTRIES: usize = 200;

/// A name people gave something, on one line and without hidden characters.
fn name<'de, D: Deserializer<'de>>(from: D) -> Result<String, D::Error> {
    Ok(name_from_elsewhere(
        &String::deserialize(from)?,
        LONGEST_NAME,
    ))
}

fn maybe_name<'de, D: Deserializer<'de>>(from: D) -> Result<Option<String>, D::Error> {
    let text = Option::<String>::deserialize(from)?;
    Ok(text.map(|text| name_from_elsewhere(&text, LONGEST_NAME)))
}

/// One of the words both sides know. Apps pass over one that is new to them.
fn word<'de, D: Deserializer<'de>>(from: D) -> Result<String, D::Error> {
    let text = String::deserialize(from)?;
    Ok(short_word(&text))
}

fn maybe_word<'de, D: Deserializer<'de>>(from: D) -> Result<Option<String>, D::Error> {
    Ok(Option::<String>::deserialize(from)?.map(|text| short_word(&text)))
}

fn short_word(text: &str) -> String {
    let is_letter = |letter: &char| letter.is_ascii_alphanumeric() || *letter == '_';
    text.chars().filter(is_letter).take(LONGEST_WORD).collect()
}

fn address<'de, D: Deserializer<'de>>(from: D) -> Result<String, D::Error> {
    let text = String::deserialize(from)?;
    match text.len() <= LONGEST_ADDRESS && super::is_web(&text) {
        true => Ok(text),
        false => Err(serde::de::Error::custom("not an address")),
    }
}

fn maybe_address<'de, D: Deserializer<'de>>(from: D) -> Result<Option<String>, D::Error> {
    #[derive(Deserialize)]
    struct Address(#[serde(deserialize_with = "address")] String);
    Ok(Option::<Address>::deserialize(from)?.map(|it| it.0))
}

/// How the move, the way back and what else the host does for this Space stand.
#[derive(Debug, Default, Serialize, Deserialize)]
pub struct State {
    pub bot: Option<Bot>,
    #[serde(rename = "move")]
    pub moving: Option<Move>,
    pub servers: Option<Servers>,
    pub ask: Option<Ask>,
    pub trip: Option<Trip>,
    pub came: Option<Came>,
    pub way_back: Option<WayBack>,
    pub post: Option<Post>,
    #[serde(default)]
    pub notes: Option<Notes>,
    /// Absent from a host that keeps nothing in step.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sync: Option<Sync>,
}

/// How keeping a copied server in step stands (docs/discord-compat/link.md).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Sync {
    pub(crate) is_offered: bool,
    /// none, asked, refused, on, held or ended.
    #[serde(deserialize_with = "word")]
    pub(crate) state: String,
    #[serde(default, deserialize_with = "maybe_word")]
    pub(crate) why: Option<String>,
    #[serde(default)]
    pub(crate) ask: Option<SyncAsk>,
}

/// The page on which the owner of the Discord server agrees.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncAsk {
    #[serde(deserialize_with = "address")]
    pub(crate) url: String,
    pub(crate) until: i64,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Bot {
    #[serde(deserialize_with = "name")]
    pub(crate) name: String,
    is_offered: bool,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Move {
    #[serde(deserialize_with = "word")]
    state: String,
    #[serde(deserialize_with = "name")]
    server: String,
    counts: Option<Counts>,
    free_bytes: Option<i64>,
    #[serde(default, deserialize_with = "maybe_word")]
    trouble: Option<String>,
    left_at: Option<i64>,
    /// Absent from a host that does not take the choice of `optimize_files` at the start.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    can_optimize_files: bool,
}

#[derive(Debug, Serialize, Deserialize)]
struct Counts {
    messages: Option<i64>,
    channels: Option<i64>,
    hidden_channels: Option<i64>,
    people: Option<i64>,
    file_bytes: Option<i64>,
    seconds: Option<i64>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Servers {
    #[serde(deserialize_with = "word")]
    known: String,
    #[serde(default, deserialize_with = "servers")]
    list: Vec<Server>,
}

fn servers<'de, D: Deserializer<'de>>(from: D) -> Result<Vec<Server>, D::Error> {
    let mut list = Vec::<Server>::deserialize(from)?;
    list.truncate(MOST_ENTRIES);
    Ok(list)
}

#[derive(Debug, Serialize, Deserialize)]
struct Server {
    #[serde(deserialize_with = "word")]
    guild: String,
    #[serde(deserialize_with = "name")]
    name: String,
    is_theirs: bool,
    #[serde(default, deserialize_with = "maybe_name")]
    taken_by: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Ask {
    #[serde(deserialize_with = "address")]
    url: String,
    until: i64,
    #[serde(default, deserialize_with = "maybe_name")]
    server: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Trip {
    #[serde(rename = "for", deserialize_with = "word")]
    pub(crate) purpose: String,
    #[serde(deserialize_with = "word")]
    pub(crate) said: String,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Came {
    #[serde(deserialize_with = "name")]
    name: String,
    /// The host's word for this one, said again with the answer.
    #[serde(default)]
    which: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct WayBack {
    since: i64,
    opens_page: bool,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Post {
    #[serde(deserialize_with = "word")]
    state: String,
    #[serde(default, deserialize_with = "maybe_address")]
    url: Option<String>,
}

/// Words the owner has to know.
#[derive(Debug, Default, Serialize)]
pub struct Notes(Vec<String>);

impl Notes {
    pub fn add(&mut self, word: &str) {
        self.0.push(word.to_owned());
    }
}

impl<'de> Deserialize<'de> for Notes {
    fn deserialize<D: Deserializer<'de>>(from: D) -> Result<Self, D::Error> {
        let words = Vec::<String>::deserialize(from)?;
        let words = words.iter().take(MOST_ENTRIES).map(|text| short_word(text));
        Ok(Self(words.collect()))
    }
}

/// A page of the host to open in a browser.
#[derive(Debug, Serialize, Deserialize)]
pub struct Page {
    #[serde(deserialize_with = "address")]
    pub(crate) url: String,
    /// How long it opens for.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) seconds: Option<i64>,
}

/// [`State`], and who said yes to being the owner.
#[derive(Debug, Deserialize)]
pub struct Person<W> {
    #[serde(flatten)]
    pub state: State,
    pub person: Option<W>,
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    fn examples() -> Value {
        serde_json::from_str(include_str!("../../tests/fixtures/host_line.json")).unwrap()
    }

    #[test]
    fn every_example_comes_through_as_it_was() {
        for (name, example) in examples()["states"].as_object().unwrap() {
            let state: State = serde_json::from_value(example.clone()).expect(name);
            assert_eq!(&serde_json::to_value(state).unwrap(), example, "{name}");
        }
    }

    #[test]
    fn what_this_server_does_not_know_stays_out() {
        let mut example = examples()["states"]["done"].clone();
        example["person"] = json!({ "id": "80351110224678912" });
        example["move"]["owner_id"] = json!("80351110224678912");
        example["notes"] = json!(["closing", "a new <b>word</b>"]);
        let state: State = serde_json::from_value(example).unwrap();
        let said = serde_json::to_value(state).unwrap();
        assert!(!said.to_string().contains("80351110224678912"), "{said}");
        assert_eq!(said["notes"], json!(["closing", "anewbwordb"]));
    }

    #[test]
    fn an_address_that_no_browser_should_open_is_no_answer() {
        for url in ["javascript:alert(1)", "slimm://x", "", "/in"] {
            let page = json!({ "url": url, "seconds": 60 });
            assert!(serde_json::from_value::<Page>(page).is_err(), "{url}");
        }
    }
}
