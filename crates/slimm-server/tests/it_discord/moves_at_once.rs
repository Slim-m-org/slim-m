// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moves made at the same time. Bots send one call for each channel and wait for all of them.

use futures_util::future::join_all;
use serde_json::{Value, json};

use super::channel_edit::{KEEPER, at, order};
use super::world::World;

#[tokio::test]
async fn channels_moved_at_once_all_arrive() {
    let world = World::with("moves-channels", KEEPER).await;
    let desk = world.make_channel(json!({"name": "desk", "type": 4})).await;
    let mut made = Vec::new();
    for name in ["a", "b", "c", "d", "e", "f"] {
        made.push(world.make_channel(json!({"name": name})).await);
    }
    for parent in [&desk["id"], &Value::Null] {
        let paths: Vec<String> = made.iter().map(at).collect();
        let to = json!({"parent_id": parent});
        let moves = paths.iter().map(|path| world.ok("PATCH", path, to.clone()));
        for moved in join_all(moves).await {
            assert_eq!(moved["parent_id"], *parent);
        }
        let mut inside = order(&world, parent).await;
        inside.retain(|name| name.len() == 1);
        inside.sort();
        assert_eq!(inside, ["a", "b", "c", "d", "e", "f"]);
    }
}

#[tokio::test]
async fn categories_moved_at_once_all_arrive() {
    let world = World::with("moves-categories", KEEPER).await;
    let mut made = Vec::new();
    for name in ["a", "b", "c", "d"] {
        made.push(world.make_channel(json!({"name": name, "type": 4})).await);
    }
    let (one, other) = (at(&made[0]), at(&made[3]));
    let listed = world.get(&world.channels()).await;
    let listed = listed.as_array().unwrap().iter();
    let end = listed.filter(|one| one["type"] == 4).count() - 1;
    // To opposite ends, so that it does not matter which is first.
    for (to, away) in [(end, 0), (0, end), (end, 0)] {
        tokio::join!(
            world.ok("PATCH", &one, json!({"position": to})),
            world.ok("PATCH", &other, json!({"position": away})),
        );
        let places = [world.get(&one).await, world.get(&other).await];
        let places = places.map(|one| one["position"].as_u64().unwrap() as usize);
        assert_eq!(places, [to, away]);
    }
}

#[tokio::test]
async fn a_move_leaves_what_a_person_moves_at_the_same_time() {
    let world = World::with("moves-person", KEEPER).await;
    let desk = world.make_channel(json!({"name": "desk", "type": 4})).await;
    let theirs = world.make_channel(json!({"name": "theirs"})).await;
    let moved = world.make_channel(json!({"name": "moved"})).await;
    let admin = &world.app.admin.token;
    let listed = world.native(admin, "GET", "/categories", Value::Null).await;
    let mut listed = listed.as_array().unwrap().iter();
    let desk_here = &listed.find(|one| one["name"] == "desk").unwrap()["id"];
    let theirs_here = world.native_of(&theirs).await;
    let moved_here = world.native_of(&moved).await;
    let (theirs_at, moved_at) = (at(&theirs), at(&moved));
    // With another change first, so that the move falls into the time of the order.
    for n in 0..8 {
        let change = json!({"topic": "x".repeat(n % 4 + 1), "position": n % 2});
        world
            .ok("PATCH", &theirs_at, json!({"parent_id": null}))
            .await;
        let order = json!({"categories": [
            {"category_id": null, "channel_ids": [world.general_uuid, moved_here]},
            {"category_id": desk_here, "channel_ids": [theirs_here]},
        ]});
        tokio::join!(
            world.native(admin, "PUT", "/channels/order", order),
            world.ok("PATCH", &moved_at, change),
        );
        assert_eq!(world.get(&theirs_at).await["parent_id"], desk["id"]);
    }
}
