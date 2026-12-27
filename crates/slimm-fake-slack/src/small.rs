// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A workspace from 2014 with one of everything, small enough to be compared by hand.

use serde_json::{Value, json};

use crate::zip::{Raw, of};

/// 14 August 2014, before the first number Discord ever gave.
pub const BEGAN: i64 = 1_408_000_000;

fn person(id: &str, name: &str, shown: &str) -> Value {
    json!({ "id": id, "team_id": "T0HARBOUR", "name": name, "deleted": false, "is_bot": false,
        "profile": { "real_name": shown, "display_name": "", "email": format!("{name}@harbour.example"),
            "phone": "+1 555 0100", "image_72": "https://secure.gravatar.com/avatar/0.jpg" } })
}

/// Every file of the export. `at` is where links to files lead, `is_full` adds what only an
/// approved export of a larger plan has.
pub fn export(at: &str, is_full: bool) -> Vec<(String, Value)> {
    let mut ann = person("U0ANN", "ann", "Ann Lee");
    ann["profile"]["display_name"] = json!("ann");
    ann["profile"]["image_512"] = json!(format!("{at}/faces/ann.png"));
    let mut cem = person("U0CEM", "cem", "Cem Aydin");
    cem["deleted"] = json!(true);
    let mut robot = person("U0ROBOT", "deploys", "Deploys");
    robot["is_bot"] = json!(true);
    let everybody = json!([ann, person("U0BEN", "ben", "Ben Okoro"), cem, robot]);
    let file = |id: &str, name: &str| {
        json!({ "id": id, "name": name, "title": name, "size": 400, "mode": "hosted",
            "url_private": format!("{at}/files-pri/{id}/{name}?t=xoxe-made-up"),
            "url_private_download": format!("{at}/files-pri/{id}/{name}?t=xoxe-made-up") })
    };
    let ts = |after: i64| format!("{}.000200", BEGAN + after);
    let general = json!([
        { "type": "message", "subtype": "channel_join", "user": "U0ANN", "text": "<@U0ANN> has joined the channel", "ts": ts(0) },
        { "type": "message", "user": "U0ANN", "text": "Hello *all*, see <#C0CREW|old-crew> &amp; <https://harbour.example/a?b=1&amp;c=2|the plan>, <@U0BEN>", "ts": ts(10),
          "reactions": [{ "name": "+1::skin-tone-3", "users": ["U0BEN"], "count": 1 }, { "name": "harbour", "users": ["U0BEN", "U0CEM"], "count": 2 }] },
        { "type": "message", "user": "U0BEN", "text": "Which boat?", "ts": ts(20), "thread_ts": ts(20), "reply_count": 2, "reply_users": ["U0ANN"], "latest_reply": ts(40) },
        { "type": "message", "user": "U0ANN", "text": "The *blue* one", "ts": ts(30), "thread_ts": ts(20), "parent_user_id": "U0BEN" },
        { "type": "message", "subtype": "thread_broadcast", "user": "U0ANN", "text": "Decided: blue", "ts": ts(40), "thread_ts": ts(20) },
        { "type": "message", "user": "U0CEM", "text": "fixed text", "ts": ts(50), "edited": { "user": "U0CEM", "ts": ts(55) }, "pinned_to": ["C0GENERAL"] },
        { "type": "message", "user": "U0ANN", "text": "the report", "ts": ts(60), "upload": true,
          "files": [file("F0REPORT", "report.txt"), file("F0GONE", "lost.txt"), { "id": "F0OLD", "mode": "tombstone" }] },
        { "type": "message", "subtype": "bot_message", "bot_id": "B0BUILD", "username": "Build", "text": "", "ts": ts(70),
          "attachments": [{ "title": "Build 7", "title_link": "https://ci.harbour.example/7", "text": "passed", "color": "good" }] },
        { "type": "message", "user": "U0BEN", "text": "fallback", "ts": ts(80), "blocks": [{ "type": "rich_text", "elements": [
            { "type": "rich_text_section", "elements": [{ "type": "text", "text": "Bring:", "style": { "bold": true } }] },
            { "type": "rich_text_list", "style": "ordered", "indent": 0, "elements": [
                { "type": "rich_text_section", "elements": [{ "type": "text", "text": "rope" }] },
                { "type": "rich_text_section", "elements": [{ "type": "emoji", "name": "tada" }] }] },
            { "type": "rich_text_quote", "elements": [{ "type": "text", "text": "ahoy" }] },
            { "type": "rich_text_preformatted", "elements": [{ "type": "text", "text": "let x = 1;" }] }] }] },
        { "type": "message", "subtype": "me_message", "user": "U0BEN", "text": "waves", "ts": ts(90) },
        { "type": "message", "subtype": "tombstone", "user": "USLACKBOT", "text": "This message was deleted.", "ts": ts(95) },
    ]);
    let channel = |id: &str, name: &str| {
        json!({ "id": id, "name": name, "created": BEGAN - 100, "creator": "U0ANN", "is_archived": false,
            "is_general": false, "members": ["U0ANN", "U0BEN"], "topic": { "value": "" }, "purpose": { "value": "" } })
    };
    let mut first = channel("C0GENERAL", "general");
    first["is_general"] = json!(true);
    first["topic"]["value"] = json!("Ask <@U0ANN> &amp; be kind");
    first["pins"] = json!([{ "id": ts(50), "type": "C", "created": BEGAN + 58, "user": "U0ANN", "owner": "U0CEM" }]);
    let mut crew = channel("C0CREW", "old-crew");
    crew["is_archived"] = json!(true);
    let later = json!([{ "type": "message", "user": "U0ANN", "text": "years later", "ts": "1700000000.000100" }]);
    let mut files = vec![
        ("users.json", everybody),
        ("channels.json", json!([crew, first])),
        ("general/2014-08-14.json", general),
        ("general/2023-11-14.json", later),
        (
            "old-crew/2014-08-14.json",
            json!([{ "type": "message", "user": "U0BEN", "text": "bye", "ts": ts(5) }]),
        ),
        ("integration_logs.json", json!([])),
    ];
    if is_full {
        let mut captains = channel("G0CAPTAINS", "captains");
        captains["members"] = json!(["U0ANN"]);
        let secret =
            |text: &str| json!([{ "type": "message", "user": "U0ANN", "text": text, "ts": ts(7) }]);
        files.extend([
            ("groups.json", json!([captains])),
            ("dms.json", json!([{ "id": "D0AB", "created": BEGAN, "members": ["U0ANN", "U0BEN"] }])),
            ("mpims.json", json!([{ "id": "G0MP", "name": "mpdm-ann--ben--cem-1", "created": BEGAN, "members": ["U0ANN", "U0BEN", "U0CEM"] }])),
            ("captains/2014-08-14.json", secret("for captains")),
            ("D0AB/2014-08-14.json", secret("only between two")),
            ("mpdm-ann--ben--cem-1/2014-08-14.json", secret("only between three")),
        ]);
    }
    files
        .into_iter()
        .map(|(name, value)| (name.to_owned(), value))
        .collect()
}

pub fn packed(files: &[(String, Value)]) -> Vec<u8> {
    let pack = |(name, value): &(String, Value)| Raw::deflated(name, value.to_string().as_bytes());
    of(&files.iter().map(pack).collect::<Vec<_>>())
}
