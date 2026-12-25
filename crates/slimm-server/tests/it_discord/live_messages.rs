// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever watches or sent a new message is told exactly what the next reader of the channel is,
//! whatever a bot or a webhook gave it.

use serde_json::json;
use uuid::Uuid;

use super::guild::PICTURE;
use super::layouts::{laid_out, seen};
use super::pointed_pictures::world;
use super::support::ws::{connect, read_frame_of_type, serve_router, ticket_only};
use super::webhooks::{address, make};

#[tokio::test]
async fn a_new_message_shows_the_same_live_as_read_back() {
    let world = world("live-as-read", false).await;
    let addr = serve_router(world.app.router.clone()).await;
    let ticket = ticket_only(&world.app.store, "watcher").await;
    let mut watcher = connect(addr, &ticket).await;
    let hook = make(&world, "Bridge").await;
    let pictured = {
        let path = format!("/channels/{}/webhooks", world.general);
        let asked = json!({"name": "Painter", "avatar": PICTURE});
        world.ok("POST", &path, asked).await
    };
    let native = format!("/channels/{}/messages", world.general_uuid);
    let member = world.app.member.id.to_string();
    let layout = laid_out(json!([{"type": 10, "content": "laid out"}]));

    for (what, has) in [
        ("words", None),
        ("a bot's words", None),
        ("a layout", Some("layout")),
        ("a webhook's name", Some("webhook_username")),
        ("a webhook's picture", Some("webhook_avatar_token")),
        ("a re-post", Some("repost_of_author_id")),
        ("words after all that", None),
    ] {
        let body = json!({"id": Uuid::now_v7(), "content": what});
        let mut answered = None;
        match what {
            "a bot's words" => drop(world.say(json!({"content": what})).await),
            "a layout" => drop(world.say(layout.clone()).await),
            "a webhook's name" | "a webhook's picture" => {
                let hook = match what {
                    "a webhook's name" => &hook,
                    _ => &pictured,
                };
                let path = format!("{}?wait=true", address(hook));
                let reply = world.bare("POST", &path, json!({"content": what})).await;
                assert_eq!(reply.status, 200, "{}", reply.body);
            }
            "a re-post" => {
                let mut body = body;
                body["repost_of_author_id"] = json!(member);
                answered = Some(world.native(&world.bot, "POST", &native, body).await);
            }
            _ => {
                let token = &world.app.member.token;
                answered = Some(world.native(token, "POST", &native, body).await);
            }
        }
        let live = read_frame_of_type(&mut watcher, "message.created").await;
        let read = seen(&world).await;
        let (live, read) = (&live["message"], &read);
        assert_eq!(live["id"], read["id"], "{what}");
        for field in [
            "layout",
            "webhook_username",
            "webhook_avatar_token",
            "repost_of_author_id",
            "via_command",
            "module_origin",
        ] {
            assert_eq!(live[field], read[field], "{field} of {what}");
            if let Some(answered) = &answered {
                assert_eq!(
                    answered[field], read[field],
                    "{field} told to who sent {what}"
                );
            }
            let is_its_own = has == Some(field);
            assert!(!is_its_own || !live[field].is_null(), "{field} of {what}");
        }
    }
}
