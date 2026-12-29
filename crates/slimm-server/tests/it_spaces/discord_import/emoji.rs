// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reactions with a server's own emoji after the copy, beside those given here.

use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::ids::MessageId;

use super::api::owner;
use super::world::Side;
use crate::support::app::call_as;

/// A copy of a server where nine people gave one message `emoji`, and that message here.
async fn copied(name: &str, emoji: impl Fn(&Side) -> Value) -> (Side, String, MessageId) {
    let spec = Spec {
        messages: 300,
        people: 20,
        ..Spec::default()
    };
    let side = Side::new(name, spec).await;
    side.with_keeper().await;
    let number = {
        let world = side.fake.world();
        let mut texts = world.channels.iter().filter(|c| c.kind == 0);
        texts.find_map(|chan| world.ids(chan).last()).unwrap()
    };
    let given = json!([{ "emoji": emoji(&side), "count": 9 }]);
    side.fake.change(number, json!({ "reactions": given }));
    side.copy(Options::default()).await;
    let token = owner(&side).await;
    let message = MessageId(side.id(Kind::Message, number).await);
    (side, token, message)
}

async fn react(side: &Side, token: &str, message: MessageId, emoji: &str) {
    let app = slimm_server::http::router(side.state.clone());
    let emoji: String = url::form_urlencoded::byte_serialize(emoji.as_bytes()).collect();
    let uri = format!("/messages/{message}/reactions/{emoji}");
    let (status, said) = call_as(&app, "PUT", &uri, token, None::<Value>).await;
    assert!(status.is_success(), "{status} {said}");
}

async fn shown(side: &Side, message: MessageId) -> Vec<(String, i64)> {
    let all = side.state.store.reactions_for_message(message, side.admin);
    let all = all.await.unwrap().into_iter();
    all.map(|one| (one.emoji, one.count)).collect()
}

fn own_emoji(side: &Side) -> Value {
    let id = side.fake.world().emoji[0].to_string();
    json!({ "id": id, "name": "Party_0", "animated": false })
}

#[tokio::test(flavor = "multi_thread")]
async fn control_a_standard_emoji_picked_here_joins_the_copied_count() {
    let thumb = |_: &Side| json!({ "id": null, "name": "\u{1F44D}" });
    let (side, token, message) = copied("import-emoji-joins", thumb).await;
    react(&side, &token, message, "\u{1F44D}").await;
    assert_eq!(shown(&side, message).await, [("\u{1F44D}".to_owned(), 10)]);
}

/// Every app draws a reaction by the `:name:` it goes by, and the picker sends one the same way.
#[tokio::test(flavor = "multi_thread")]
async fn a_servers_own_emoji_picked_here_joins_the_copied_count() {
    let (side, token, message) = copied("import-emoji-own", own_emoji).await;
    let list = side.state.store.list_custom_emoji().await.unwrap();
    assert!(list.iter().any(|one| one.name == "party_0"), "the control");
    react(&side, &token, message, ":party_0:").await;
    assert_eq!(shown(&side, message).await, [(":party_0:".to_owned(), 10)]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copied_reaction_goes_by_the_name_of_its_emoji() {
    let (side, _, message) = copied("import-emoji-key", own_emoji).await;
    assert_eq!(shown(&side, message).await, [(":party_0:".to_owned(), 9)]);
}
