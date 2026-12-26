// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The people and channels of a workspace, from the lists beside the messages.

use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound::{list, text};

use crate::numbers::{self, channel, ms_of, timeless};
use crate::words::{Named, Names, cut, topic};

const VIEW_CHANNEL: u64 = 1 << 10;
const SEND_MESSAGES: u64 = 1 << 11;
const READ_HISTORY: u64 = 1 << 16;
const SEND_IN_THREADS: u64 = 1 << 38;
/// Slack allows 80 characters in a name and 250 in a topic, and none of its ids has 20.
const LONGEST_NAME: usize = 128;
const LONGEST_TOPIC: usize = 1024;
const LONGEST_ID: usize = 64;
const LONGEST_ADDRESS: usize = 2048;
/// Slack takes 100 in a channel.
const MOST_PINS: usize = 1000;
/// Where a person's record says which workspace is theirs, as a number.
pub const WORKSPACE: &str = "slack_workspace";
/// The export lists them without saying whose they are. No workspace has this number.
pub const NOT_STATED: u64 = 0;
/// Drawings for whoever chose no picture of their own.
const DRAWN: [&str; 2] = ["https://secure.gravatar.com/", "https://a.slack-edge.com/"];

fn id_of(value: &Value) -> Option<String> {
    text(value).filter(|id| id.len() <= LONGEST_ID)
}

/// Somebody in the shape of a server's member. Their address and number stay in the file.
pub struct Person {
    pub id: String,
    pub named: Named,
    pub member: Value,
    pub picture: Option<String>,
}

impl Person {
    pub fn read(value: &Value) -> Option<Self> {
        let id = id_of(&value["id"])?;
        let profile = &value["profile"];
        let names = [
            &profile["display_name"],
            &profile["real_name"],
            &value["real_name"],
            &value["name"],
        ];
        let name = names
            .into_iter()
            .filter_map(text)
            .find(|name| !name.trim().is_empty());
        let name = cut(
            name.unwrap_or_else(|| "Somebody at Slack".to_owned()),
            LONGEST_NAME,
        );
        let username = text(&value["name"]).unwrap_or_else(|| id.to_lowercase());
        let number = numbers::person(&id);
        let home = id_of(&value["team_id"]).map_or(NOT_STATED, |team| numbers::workspace(&team).0);
        let sizes = ["image_512", "image_192", "image_72"];
        let picture = sizes.iter().find_map(|size| text(&profile[*size]));
        let is_drawn = |address: &String| DRAWN.iter().any(|from| address.starts_with(from));
        let is_real = |address: &String| address.len() <= LONGEST_ADDRESS && !is_drawn(address);
        let picture = picture.filter(is_real);
        let is_program = value["is_bot"] == true || id == "USLACKBOT";
        let member = json!({ "user": {
            "id": number,
            "username": cut(username, LONGEST_NAME),
            "global_name": name,
            "bot": is_program,
            "avatar": picture.as_ref().map(|address| timeless("picture", address)),
        }, "roles": [], WORKSPACE: home });
        Some(Self {
            named: Named { number, name },
            member,
            picture,
            id,
        })
    }
}

/// A channel as the export lists it.
pub struct Channel {
    pub id: String,
    pub named: Named,
    pub is_private: bool,
    pub is_archived: bool,
    /// Whether the folder of its name is its own. Another channel may be called the same.
    pub has_folder: bool,
    is_general: bool,
    about: String,
    /// Those of a private one; everybody reads the others.
    pub members: Vec<String>,
    /// The time of each pinned message and when it was pinned.
    pub pins: Vec<(String, i64)>,
}

impl Channel {
    pub fn read(value: &Value, is_private: bool) -> Option<Self> {
        // Conversations between single people stand in lists of their own, and are not read in any.
        if value["is_im"] == true || value["is_mpim"] == true {
            return None;
        }
        let id = id_of(&value["id"])?;
        let name = text(&value["name"]).unwrap_or_else(|| id.to_lowercase());
        let name = cut(name, LONGEST_NAME);
        let members = if is_private {
            list(&value["members"])
        } else {
            &[]
        };
        let about = text(&value["topic"]["value"]).or_else(|| text(&value["purpose"]["value"]));
        let pin = |pin: &Value| {
            let ts = text(&pin["id"]).filter(|ts| ms_of(ts).is_some())?;
            let at = pin["created"]
                .as_i64()
                .filter(|s| (1..4_000_000_000).contains(s));
            Some((
                ts.clone(),
                at.map_or_else(|| ms_of(&ts), |s| Some(s * 1000))?,
            ))
        };
        Some(Self {
            named: Named {
                number: channel(&id, value["created"].as_i64()),
                name,
            },
            is_private,
            is_archived: value["is_archived"] == true,
            has_folder: true,
            is_general: value["is_general"] == true,
            about: cut(about.unwrap_or_default(), LONGEST_TOPIC),
            members: members.iter().filter_map(id_of).collect(),
            pins: list(&value["pins"])
                .iter()
                .take(MOST_PINS)
                .filter_map(pin)
                .collect(),
            id,
        })
    }

    /// In the order Slack shows them, below the one everybody is in.
    pub fn order(&self) -> (bool, String) {
        (!self.is_general, self.named.name.to_lowercase())
    }

    pub fn placed(&self, position: usize, workspace: Snowflake, names: &Names) -> Value {
        let (everyone, person) = ((0, workspace), 1);
        let rule = |(kind, target): (u8, Snowflake), allow: u64, deny: u64| json!({ "type": kind, "id": target, "allow": allow.to_string(), "deny": deny.to_string() });
        let quiet = match self.is_archived {
            true => SEND_MESSAGES | SEND_IN_THREADS,
            false => 0,
        };
        let mut rules = Vec::new();
        if self.is_private || self.is_archived {
            let hidden = if self.is_private { VIEW_CHANNEL } else { 0 };
            rules.push(rule(everyone, 0, hidden | quiet));
        }
        if self.is_private {
            let members = self.members.iter().filter_map(|id| names.people.get(id));
            rules.extend(
                members.map(|known| rule((person, known.number), VIEW_CHANNEL | READ_HISTORY, 0)),
            );
        }
        json!({
            "id": self.named.number,
            "type": 0,
            "name": self.named.name,
            "topic": topic(&self.about, names),
            "position": position,
            "parent_id": self.is_archived.then(|| archive(workspace)),
            "permission_overwrites": rules,
        })
    }
}

/// The category that holds what was archived.
fn archive(workspace: Snowflake) -> Snowflake {
    timeless("archive", &workspace.to_string())
}

pub fn archive_category(workspace: Snowflake) -> Value {
    json!({ "id": archive(workspace), "type": 4, "name": "Archived", "position": 0 })
}

/// The workspace in the shape of a server. Everybody reads and writes in a public channel.
pub fn guild(workspace: Snowflake, name: &str) -> Value {
    let rights = VIEW_CHANNEL | SEND_MESSAGES | READ_HISTORY | SEND_IN_THREADS;
    json!({
        "id": workspace,
        "name": name,
        "roles": [{ "id": workspace, "name": "@everyone", "permissions": rights.to_string() }],
        "emojis": [],
        "default_message_notifications": 1,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_person_comes_without_their_address() {
        let person = Person::read(
            &json!({ "id": "U1", "name": "ann", "deleted": true, "profile": {
            "email": "ann@example.com", "phone": "1", "display_name": "", "real_name": "Ann B",
            "image_192": "https://avatars.slack-edge.com/a.png" } }),
        );
        let person = person.unwrap();
        assert_eq!(person.member[WORKSPACE], NOT_STATED);
        let text = person.member.to_string();
        assert!(text.contains("Ann B") && !text.contains("example.com") && !text.contains("phone"));
        assert_eq!(
            person.picture.as_deref(),
            Some("https://avatars.slack-edge.com/a.png")
        );
    }

    #[test]
    fn a_person_belongs_to_the_workspace_the_list_says() {
        let of = |team: &str| {
            Person::read(&json!({ "id": "U1", "name": "ann", "team_id": team }))
                .unwrap()
                .member[WORKSPACE]
                .clone()
        };
        assert_eq!(of("T1"), numbers::workspace("T1").0);
        assert_ne!(of("T1"), of("T2"));
    }

    #[test]
    fn a_private_channel_lets_in_its_members_alone() {
        let ann = Person::read(&json!({ "id": "U1", "name": "ann" })).unwrap();
        let names = Names {
            people: [("U1".to_owned(), ann.named.clone())].into(),
            ..Names::default()
        };
        let value =
            json!({ "id": "G1", "name": "crew", "members": ["U1", "U7"], "is_archived": true });
        let placed = Channel::read(&value, true)
            .unwrap()
            .placed(0, Snowflake(5), &names);
        let rules = placed["permission_overwrites"].as_array().unwrap();
        assert_eq!(rules.len(), 2);
        assert_eq!(
            rules[0]["deny"],
            (VIEW_CHANNEL | SEND_MESSAGES | SEND_IN_THREADS).to_string()
        );
        assert_eq!(rules[1]["id"], json!(ann.named.number));
        assert_eq!(placed["parent_id"], archive_category(Snowflake(5))["id"]);
    }

    #[test]
    fn little_of_a_channel_is_held() {
        let value = json!({ "id": "C1", "name": "a".repeat(5000), "members": ["U1"],
            "topic": { "value": "b".repeat(50_000) }, "pins": vec![json!({ "id": "1.1" }); 5000] });
        let channel = Channel::read(&value, false).unwrap();
        assert_eq!(channel.named.name.len(), LONGEST_NAME);
        assert!(channel.members.is_empty() && channel.pins.len() <= MOST_PINS);
        assert!(channel.about.len() <= LONGEST_TOPIC);
        assert!(Channel::read(&json!({ "id": "C".repeat(65), "name": "x" }), false).is_none());
        for kind in ["is_im", "is_mpim"] {
            assert!(Channel::read(&json!({ "id": "D1", "name": "x", kind: true }), true).is_none());
        }
    }
}
