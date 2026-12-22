// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A command reaches its bot, or the person who gave it is told that it did not.

use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub};
use tokio::sync::broadcast::Receiver;
use uuid::Uuid;

use super::interactions::{Stage, stage, stage_in};
use super::socket::{EVERYTHING, Live, listen};
use super::support::app::TestApp;
use super::support::ws::connect;
use super::world::{PLAIN, World, make_bot, number};

/// Sends `text` as the member under `id`; the status and the refusal's code.
async fn say(world: &World, id: Uuid, text: &str) -> (u16, Value) {
    let path = format!("/channels/{}/messages", world.general_uuid);
    let body = json!({"id": id, "content": text});
    let member = &world.app.member.token;
    let (status, said) = world.app.call("POST", &path, member, Some(body)).await;
    (status.as_u16(), said["code"].clone())
}

fn refused() -> (u16, Value) {
    (409, json!("command_refused"))
}

async fn is_offered_as_away(world: &World) -> [bool; 2] {
    let mut away = [false; 2];
    for (found, list) in away.iter_mut().zip(["app-commands", "bot-commands"]) {
        let path = format!("/channels/{}/{list}", world.general_uuid);
        *found = world.member_reads(&path).await[0]["offline"]
            .as_bool()
            .unwrap();
    }
    away
}

/// The bot's connection breaks, somebody runs its command, and it comes back.
#[tokio::test]
async fn a_command_waits_for_a_bot_that_lost_its_connection() {
    let command = json!({"name": "roll", "description": "x"});
    let Stage { world, live, .. } = stage("delivery-resume", command).await;
    let (session, seen) = live.cut();
    assert_eq!(is_offered_as_away(&world).await, [false; 2]);
    assert_eq!(say(&world, Uuid::now_v7(), "/roll").await.0, 200);

    let mut back = Live::open(listen(&world).await, "").await;
    back.seen = seen;
    let resume = json!({"token": world.bot, "session_id": session, "seq": seen});
    back.send(json!({"op": 6, "d": resume})).await;
    let run = back.next("INTERACTION_CREATE").await;
    assert_eq!(run["data"]["name"], "roll");
}

/// A bot that says goodbye does not come back to its session, so nothing waits for it.
#[tokio::test]
async fn a_command_is_refused_once_the_bot_said_goodbye() {
    let command = json!({"name": "roll", "description": "x"});
    let Stage { world, live, .. } = stage("delivery-goodbye", command).await;
    live.leave().await;
    let gone = async {
        while is_offered_as_away(&world).await != [true; 2] {
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
    };
    let within = std::time::Duration::from_secs(5);
    tokio::time::timeout(within, gone).await.unwrap();
    assert_eq!(say(&world, Uuid::now_v7(), "/roll").await, refused());
}

/// The native socket has no frame for a command.
#[tokio::test]
async fn a_bot_on_the_native_socket_alone_hears_no_command() {
    let world = World::start("delivery-native").await;
    let base = format!("/applications/{}/commands", world.bot_id);
    let command = json!({"name": "roll", "description": "x"});
    world.ok("POST", &base, command).await;
    let store = &world.app.store;
    let context = store.authenticate_bot(&world.bot).await.unwrap().unwrap();
    let ticket = store.mint_ws_ticket(&context).await.unwrap().0;
    let _native = connect(listen(&world).await, &ticket).await;
    assert_eq!(is_offered_as_away(&world).await, [true; 2]);
    assert_eq!(say(&world, Uuid::now_v7(), "/roll").await, refused());
}

/// The first try stored the command and broke off; by the second the bot has taken it back.
#[tokio::test]
async fn a_repeated_send_says_so_when_the_command_is_gone() {
    let command = json!({"name": "roll", "description": "x"});
    let mut stage = stage("delivery-gone", command).await;
    let id = Uuid::now_v7();
    assert_eq!(say(&stage.world, id, "/roll").await.0, 200);
    stage.interaction().await;
    sqlx::query("UPDATE interactions SET handed_over_at = NULL")
        .execute(&stage.world.app.pool)
        .await
        .unwrap();
    let path = format!(
        "/applications/{}/guilds/{}/commands/{}",
        stage.world.bot_id,
        stage.world.guild,
        stage.command["id"].as_str().unwrap()
    );
    stage.world.ok("DELETE", &path, Value::Null).await;
    assert_eq!(say(&stage.world, id, "/roll").await, refused());
    // Nor does it go to another bot that has a command of that name.
    let (token, second) = make_bot(&stage.world.app, "second", PLAIN).await;
    let base = format!("/applications/{}/commands", number(&second));
    let same = json!({"name": "roll", "description": "x"});
    let made = stage.world.call_as(&token, "POST", &base, same).await;
    assert_eq!(made.status, 201);
    let mut other = Live::open(listen(&stage.world).await, "").await;
    other.identify(&token, EVERYTHING).await;
    assert_eq!(say(&stage.world, Uuid::now_v7(), "/roll").await.0, 200);
    other.next("INTERACTION_CREATE").await;
    assert_eq!(say(&stage.world, id, "/roll").await, refused());
}

/// Cursors and previews travel where a session that is behind skips; a command may not.
#[tokio::test]
async fn a_command_travels_with_what_is_never_skipped() {
    let hub = Hub::new();
    let app = TestApp::start_with("delivery-class", |state| state.hub(hub.clone())).await;
    let world = World::in_app(app, PLAIN).await;
    let command = json!({"name": "roll", "description": "x"});
    let mut stage = stage_in(world, command).await;
    let (mut lasting, mut fleeting) = (hub.subscribe(), hub.subscribe_ephemeral());
    assert_eq!(say(&stage.world, Uuid::now_v7(), "/roll").await.0, 200);
    stage.interaction().await;
    assert_eq!((commands(&mut lasting), commands(&mut fleeting)), (1, 0));
}

fn commands(from: &mut Receiver<Event>) -> usize {
    let events = std::iter::from_fn(|| from.try_recv().ok());
    let commands = events.filter(|event| matches!(event, Event::InteractionCreated { .. }));
    commands.count()
}
