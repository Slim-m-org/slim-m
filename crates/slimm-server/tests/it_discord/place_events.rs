// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! In what order a bot hears of places, and that it hears of none it does not see.

use serde_json::{Value, json};

use super::channel_edit::{KEEPER, at};
use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, number};

/// Every event about a place up to the message `end`, as its name and the place it is about.
async fn told(world: &World, live: &mut Live) -> Vec<(String, String)> {
    world.say(json!({"content": "end"})).await;
    let mut told = Vec::new();
    loop {
        let frame = live.frame().await.unwrap();
        let name = frame["t"].as_str().unwrap_or_default();
        if name == "MESSAGE_CREATE" && frame["d"]["content"] == "end" {
            return told;
        }
        if name.starts_with("CHANNEL_") || name.starts_with("THREAD_") {
            let data = &frame["d"];
            let id = data["id"].as_str().or(data["channel_id"].as_str());
            told.push((name.to_owned(), id.unwrap_or_default().to_owned()));
        }
    }
}

fn named(told: &[(String, String)], id: &Value) -> Vec<String> {
    let about = told.iter().filter(|(_, one)| id == one);
    about.map(|(name, _)| name.clone()).collect()
}

#[tokio::test]
async fn places_are_told_of_in_the_order_they_happened() {
    let world = World::with("place-order", KEEPER).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let category = world.make_channel(json!({"name": "Desk", "type": 4})).await;
    let inside = json!({"name": "one", "parent_id": category["id"]});
    let channel = world.make_channel(inside).await;
    world
        .ok("PATCH", &at(&channel), json!({"name": "two"}))
        .await;
    let thread = json!({"name": "Talk", "type": 11});
    let thread = world
        .ok("POST", &format!("{}/threads", at(&channel)), thread)
        .await;
    world.ok("DELETE", &at(&channel), Value::Null).await;
    world.ok("DELETE", &at(&category), Value::Null).await;
    let told = told(&world, &mut live).await;
    let first = |name: &str, id: &Value| {
        let at = told
            .iter()
            .position(|(one, about)| one == name && id == about);
        at.unwrap_or_else(|| panic!("no {name} of {id} in {told:?}"))
    };
    let order = [
        first("CHANNEL_CREATE", &category["id"]),
        first("CHANNEL_CREATE", &channel["id"]),
        first("CHANNEL_UPDATE", &channel["id"]),
        first("THREAD_CREATE", &thread["id"]),
        first("CHANNEL_DELETE", &channel["id"]),
        first("CHANNEL_DELETE", &category["id"]),
    ];
    assert!(order.is_sorted(), "{told:?}");
    assert_eq!(
        named(&told, &channel["id"]).last().unwrap(),
        "CHANNEL_DELETE"
    );
    // The channel took it along, which goes without saying there.
    assert!(!named(&told, &thread["id"]).contains(&"THREAD_DELETE".to_owned()));
}

#[tokio::test]
async fn a_hidden_place_is_never_told_of_and_comes_whole_when_it_opens() {
    let world = World::with("place-hidden", 0).await;
    world.give_everyone(KEEPER).await;
    let admin = &world.app.admin.token;
    let staff = world.app.create_channel("staff").await;
    hide(&world, &staff).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let path = format!("/channels/{staff}");
    world
        .native(admin, "PATCH", &path, json!({"name": "crew"}))
        .await;
    let id = uuid::Uuid::now_v7();
    let body = json!({"id": id, "content": "secret"});
    world
        .native(admin, "POST", &format!("{path}/messages"), body)
        .await;
    let pin = format!("{path}/messages/{id}/pin");
    world.native(admin, "PUT", &pin, Value::Null).await;
    let thread = format!("{path}/messages/{id}/thread");
    world.native(admin, "POST", &thread, Value::Null).await;
    let heard = told(&world, &mut live).await;
    assert_eq!(heard, [], "of a channel it does not see");
    world.unhide(&staff).await;
    let staff_number = json!(number(&staff));
    assert_eq!(
        named(&told(&world, &mut live).await, &staff_number),
        ["CHANNEL_CREATE"]
    );
    hide(&world, &staff).await;
    assert_eq!(
        named(&told(&world, &mut live).await, &staff_number),
        ["CHANNEL_DELETE"]
    );
    world.native(admin, "DELETE", &path, Value::Null).await;
    assert_eq!(told(&world, &mut live).await, []);
}

/// Both go in one step here, as they also do for a session that is behind.
#[tokio::test]
async fn a_category_comes_before_its_channel_and_goes_after_it() {
    let world = World::with("place-both", 0).await;
    world.give_everyone(PLAIN).await;
    let admin = &world.app.admin.token;
    let desk = uuid::Uuid::now_v7().to_string();
    let body = json!({"id": desk, "name": "Desk"});
    world.native(admin, "POST", "/categories", body).await;
    let body = json!({"name": "staff", "kind": "text", "category_id": desk});
    let staff = world.native(admin, "POST", "/channels", body).await;
    let staff = staff["id"].as_str().unwrap();
    let mut live = Live::start(&world, EVERYTHING).await;
    let both = |name: &str, order: [&str; 2]| order.map(|id| (name.to_owned(), number(id)));
    hide(&world, staff).await;
    let gone = both("CHANNEL_DELETE", [staff, &desk]);
    assert_eq!(told(&world, &mut live).await, gone);
    world.unhide(staff).await;
    let back = both("CHANNEL_CREATE", [&desk, staff]);
    assert_eq!(told(&world, &mut live).await, back);
}

#[tokio::test]
async fn pins_are_told_of_where_they_are() {
    let world = World::with("place-pins", KEEPER).await;
    let said = world.say(json!({"content": "keep this"})).await;
    let general = format!("/channels/{}", world.general);
    let thread = json!({"name": "Talk", "type": 12});
    let thread = world
        .ok("POST", &format!("{general}/threads"), thread)
        .await;
    let reply = format!("{}/messages", at(&thread));
    let reply = world
        .ok("POST", &reply, json!({"content": "and this"}))
        .await;
    let mut live = Live::start(&world, EVERYTHING).await;
    for (place, message) in [
        (json!(world.general), &said),
        (thread["id"].clone(), &reply),
    ] {
        let path = format!(
            "/channels/{}/messages/pins/{}",
            place.as_str().unwrap(),
            message["id"].as_str().unwrap()
        );
        world.ok("PUT", &path, Value::Null).await;
        let told = live.next("CHANNEL_PINS_UPDATE").await;
        assert_eq!(
            (&told["channel_id"], &told["guild_id"]),
            (&place, &json!(world.guild))
        );
        assert!(told["last_pin_timestamp"].is_string());
        world.ok("DELETE", &path, Value::Null).await;
        let told = live.next("CHANNEL_PINS_UPDATE").await;
        assert_eq!(told["last_pin_timestamp"], Value::Null);
    }
}
