// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where a copied message is, by Discord's number of it, and nothing about a hidden one.

use axum::http::StatusCode;
use serde_json::Value;
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::ids::ChannelId;
use slimm_server::permissions::Permissions;

use super::api::{ask, token_with};
use super::world::Side;

#[tokio::test(flavor = "multi_thread")]
async fn a_copied_message_is_found_only_by_who_may_see_it() {
    let spec = Spec {
        messages: 200,
        people: 10,
        files: false,
        ..Spec::default()
    };
    let side = Side::new("import-copied-places", spec).await;
    let channel = side.fake.world().channels[6].id;
    let said = side.fake.say(channel, 3, "look here");
    side.copy(Options::default()).await;

    let token = token_with(&side, Permissions::NONE).await;
    let path = format!("/copied-messages/{said}");
    let (status, found) = ask(&side, &token, ("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{found}");
    let here = side.id(Kind::Channel, channel).await;
    let message = side.id(Kind::Message, said).await;
    assert_eq!(found["channel_id"], here.to_string().as_str());
    assert_eq!(found["message_id"], message.to_string().as_str());

    let never = ("GET", "/copied-messages/4242");
    let unknown = ask(&side, &token, never, Value::Null).await;
    assert_eq!(unknown.0, StatusCode::NOT_FOUND);

    let store = &side.state.store;
    let everyone = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1");
    let everyone = everyone.fetch_one(&side.pool).await.unwrap();
    let (none, view) = (Permissions::NONE, Permissions::VIEW_CHANNEL);
    let rule = store.set_role_overwrite(ChannelId(here), everyone, none, view);
    rule.await.unwrap();
    let hidden = ask(&side, &token, ("GET", &path), Value::Null).await;
    assert_eq!(
        hidden, unknown,
        "hidden and never copied must read the same"
    );
}
