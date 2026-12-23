// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Asking what a member or a role may do in one channel.

use serde_json::{Value, json};
use slimm_discord::permissions::{ALL, MANAGE_THREADS, VIEW_CHANNEL};
use slimm_server::permissions::Permissions;

use super::channel_edit::{KEEPER, at};
use super::hidden::{deny, hide};
use super::world::{PLAIN, World, number};

const SEND: u64 = 1 << 11;

impl World {
    async fn rights_at(&self, channel: &Value, whose: &str) -> u64 {
        let path = format!("{}/permissions/{whose}", at(channel));
        let said = self.get(&path).await;
        said["permissions"].as_str().unwrap().parse().unwrap()
    }
}

#[tokio::test]
async fn rights_in_a_channel_count_its_overwrites() {
    let world = World::with("channel-rights", KEEPER).await;
    let channel = world.make_channel(json!({"name": "desk"})).await;
    let member = format!("member/{}", world.member_number());
    let owner = format!("member/{}", number(&world.app.admin.id.to_string()));
    let everyone = format!("role/{}", world.guild);
    assert_eq!(world.rights_at(&channel, &owner).await, ALL);
    for whose in [&member, &everyone] {
        let held = world.rights_at(&channel, whose).await;
        assert_eq!(held & (SEND | VIEW_CHANNEL), SEND | VIEW_CHANNEL, "{whose}");
    }
    let row = |id: &str| format!("{}/permissions/{id}", at(&channel));
    let mute = json!({"type": 0, "allow": "0", "deny": SEND.to_string()});
    let let_in = json!({"type": 1, "allow": SEND.to_string(), "deny": "0"});
    // In this order: a bot gives only what it has there itself.
    world.ok("PUT", &row(&world.member_number()), let_in).await;
    world.ok("PUT", &row(&world.guild), mute).await;
    assert_eq!(world.rights_at(&channel, &everyone).await & SEND, 0);
    assert_eq!(world.rights_at(&channel, &member).await & SEND, SEND);
    // The bot's own are those it is shown everywhere else.
    let own = format!("member/{}", world.bot_id);
    let own = world.rights_at(&channel, &own).await;
    assert_eq!(own & VIEW_CHANNEL, VIEW_CHANNEL);
}

/// Where a command is given counts for what it says of the bot as well, by the same way.
#[tokio::test]
async fn a_right_kept_beside_the_role_counts_where_the_channel_leaves_it() {
    let world = World::start("channel-rights-kept").await;
    world.approve(PLAIN, json!(["manage_threads"])).await;
    let own = format!("member/{}", world.bot_id);
    let general = json!({"id": world.general});
    let held = world.rights_at(&general, &own).await;
    assert_eq!(held & MANAGE_THREADS, MANAGE_THREADS);
    deny(&world, &world.general_uuid, Permissions::MANAGE_CHANNELS).await;
    let held = world.rights_at(&general, &own).await;
    assert_eq!(held & MANAGE_THREADS, 0);
}

#[tokio::test]
async fn it_answers_for_a_thread_and_for_nobody_unknown() {
    let world = World::with("channel-rights-refused", KEEPER).await;
    let (_, thread) = world.thread_on_message("one").await;
    let member = format!("member/{}", world.member_number());
    let everyone = format!("role/{}", world.guild);
    for whose in [&member, &everyone] {
        assert_ne!(world.rights_at(&thread, whose).await & VIEW_CHANNEL, 0);
    }
    let general = format!("/channels/{}/permissions", world.general);
    for (whose, code) in [("member/5", 10013), ("role/5", 10011)] {
        let path = format!("{general}/{whose}");
        world.refused(("GET", &path), Value::Null, 404, code).await;
    }
    let me = format!("{general}/member/@me");
    world.refused(("GET", &me), Value::Null, 400, 50035).await;
    let staff = world.app.create_channel("staff").await;
    hide(&world, &staff).await;
    let path = format!("/channels/{}/permissions/{member}", number(&staff));
    world.refused(("GET", &path), Value::Null, 403, 50001).await;
}

/// A role counts together with what everybody has.
#[tokio::test]
async fn a_role_is_answered_with_what_its_holder_could_do() {
    let world = World::with("channel-rights-role", KEEPER).await;
    let staff = world.app.create_role("staff", 0).await;
    let boss = Permissions::ADMINISTRATOR.bits();
    let boss = world.app.create_role("boss", boss).await;
    let (staff, boss) = (
        format!("role/{}", number(&staff)),
        format!("role/{}", number(&boss)),
    );
    let everyone = format!("role/{}", world.guild);
    let general = json!({"id": world.general});
    let held = world.rights_at(&general, &staff).await;
    assert_ne!(held & VIEW_CHANNEL, 0);
    assert_eq!(held, world.rights_at(&general, &everyone).await);
    assert_eq!(world.rights_at(&general, &boss).await, ALL);

    let (_, thread) = world.thread_on_message("one").await;
    deny(&world, &world.general_uuid, Permissions::ADD_REACTIONS).await;
    let above = world.rights_at(&general, &staff).await;
    assert_ne!(above, held);
    assert_eq!(
        world.rights_at(&thread, &staff).await,
        above,
        "its channel's"
    );
}

#[tokio::test]
async fn who_does_not_see_a_place_can_do_nothing_there() {
    let world = World::with("channel-rights-unseen", KEEPER).await;
    let member = format!("member/{}", world.member_number());
    let everyone = format!("role/{}", world.guild);
    let desk = world.make_channel(json!({"name": "desk"})).await;
    let row = |id: &str| format!("{}/permissions/{id}", at(&desk));
    let let_in = json!({"type": 1, "allow": VIEW_CHANNEL.to_string(), "deny": "0"});
    let hidden = json!({"type": 0, "allow": "0", "deny": VIEW_CHANNEL.to_string()});
    world.ok("PUT", &row(&world.bot_id), let_in).await;
    world.ok("PUT", &row(&world.guild), hidden).await;
    let secret = world.private_thread("Ticket").await;
    let to = json!({"recipient_id": world.member_number()});
    let private = world.ok("POST", "/users/@me/channels", to).await;
    for (place, whose) in [
        (&desk, &member),
        (&desk, &everyone),
        (&secret, &member),
        (&secret, &everyone),
        (&private, &everyone),
    ] {
        let held = world.rights_at(place, whose).await;
        assert_eq!(held, 0, "{whose} in {}", place["name"]);
    }
    assert_ne!(world.rights_at(&private, &member).await & SEND, 0);
}
