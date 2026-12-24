// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who somebody is stands in many places of what Discord sends, and nobody here reads it there.

use serde_json::{Map, Value};

/// Fields that name a person, by their number or whole.
const PERSON: [&str; 11] = [
    "owner",
    "owner_id",
    "creator",
    "creator_id",
    "user",
    "user_id",
    "member",
    "members",
    "participants",
    "target_user",
    "authorizing_integration_owners",
];

/// Takes out of something that is kept beside a message or a server who has to do with it.
pub fn without_people(fields: &mut Map<String, Value>) {
    fields.retain(|name, value| !PERSON.contains(&name.as_str()) && !is_person(value));
    fields.values_mut().for_each(look_into);
}

fn look_into(value: &mut Value) {
    match value {
        Value::Object(fields) => without_people(fields),
        Value::Array(items) => {
            items.retain(|item| !is_person(item));
            items.iter_mut().for_each(look_into);
        }
        _ => {}
    }
}

fn is_person(value: &Value) -> bool {
    value["username"].is_string() && !value["id"].is_null()
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn people_go_wherever_they_stand_and_the_rest_stays() {
        let ann = json!({ "id": "1", "username": "ann", "avatar": "a1" });
        let mut kept = json!({
            "name": "party", "creator": ann, "creator_id": "1", "user": ann, "owner_id": "1",
            "interaction_metadata": { "id": "5", "user": ann, "target_user": ann },
            "resolved": { "users": { "1": ann }, "roles": { "2": { "id": "2", "name": "a" } } },
            "attachments": { "7": { "title": "clip", "clip_participants": [ann] } },
            "embeds": [{ "author": { "name": "Ann" }, "description": "<@1>" }],
        });
        let Value::Object(fields) = &mut kept else {
            panic!()
        };
        without_people(fields);
        assert_eq!(
            kept,
            json!({
                "name": "party",
                "interaction_metadata": { "id": "5" },
                "resolved": { "users": {}, "roles": { "2": { "id": "2", "name": "a" } } },
                "attachments": { "7": { "title": "clip", "clip_participants": [] } },
                "embeds": [{ "author": { "name": "Ann" }, "description": "<@1>" }],
            })
        );
    }
}
