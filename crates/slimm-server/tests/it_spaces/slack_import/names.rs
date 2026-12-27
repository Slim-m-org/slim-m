// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Names that are written one way at Slack and another way here or by whoever looks for them.

use serde_json::{Value, json};
use slimm_fake_slack::{files, small};

use super::world::Desk;

#[tokio::test(flavor = "multi_thread")]
async fn a_hyphen_in_an_emoji_is_the_underscore_it_has_here() {
    let desk = Desk::new("slack-emoji-hyphen").await;
    let form = axum::extract::Request::builder()
        .method("POST")
        .uri("/emoji?name=party-parrot")
        .header("authorization", format!("Bearer {}", desk.token))
        .header("content-type", "image/png");
    let picture = axum::body::Body::from(files::picture());
    let app = slimm_server::http::router(desk.state.clone());
    let made = tower::ServiceExt::oneshot(app, form.body(picture).unwrap()).await;
    assert!(made.unwrap().status().is_success());
    let mut export = small::export(&desk.at, false);
    let day = json!([{ "type": "message", "user": "U0BEN", "text": "yes :party-parrot:", "ts": "1700050000.000100",
        "reactions": [{ "name": "party-parrot", "users": ["U0ANN"], "count": 1 }] }]);
    export.push(("general/2023-11-15.json".to_owned(), day));
    desk.copy(&small::packed(&export)).await;
    let said = desk.said("general").await;
    assert_eq!(said.last().unwrap().1, "yes :party_parrot:");
    let own = "SELECT COUNT(*) FROM imported_reactions r JOIN custom_emoji e
                ON lower(hex(e.id)) = replace(r.emoji, '-', '') WHERE e.name = 'party_parrot'";
    assert_eq!(desk.count(own).await, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn plain_letters_find_an_accented_name() {
    let desk = Desk::new("slack-accents").await;
    let mut export = small::export(&desk.at, false);
    for (name, value) in &mut export {
        if name == "users.json" {
            value[1]["profile"]["real_name"] = json!("Bj\u{f6}rn S\u{f8}\u{df} Okoro");
        }
    }
    desk.copy(&small::packed(&export)).await;
    for q in ["bjorn", "BJ%C3%96RN", "soss", "okoro"] {
        let path = format!("/imported-people?q={q}");
        let (_, found) = desk.ask(("GET", &path), Value::Null).await;
        assert_eq!(
            found[0]["display_name"], "Bj\u{f6}rn S\u{f8}\u{df} Okoro",
            "{q}: {found}"
        );
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_japanese_emoji_keeps_its_name() {
    let desk = Desk::new("slack-emoji-japanese").await;
    let name = "\u{3042}\u{308a}";
    let mut export = small::export(&desk.at, false);
    let day = json!([{ "type": "message", "user": "U0BEN", "text": "fallback", "ts": "1700050000.000100",
        "blocks": [{ "type": "rich_text", "elements": [{ "type": "rich_text_section", "elements": [
            { "type": "emoji", "name": name }, { "type": "text", "text": " hi" }] }] }] }]);
    export.push(("general/2023-11-15.json".to_owned(), day));
    desk.copy(&small::packed(&export)).await;
    let said = desk.said("general").await;
    assert_eq!(said.last().unwrap().1, format!(":{name}: hi"));
}
