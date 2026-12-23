// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A command reaches its bot, or the person who gave it is told that it did not.

use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub, Renumbered};
use tokio::sync::broadcast::Receiver;
use uuid::Uuid;

use super::interactions::{Stage, stage, stage_in};
use super::socket::{EVERYTHING, Live, listen};
use super::support::app::{TestApp, builder};
use super::support::ws::{connect, read_frame};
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

/// With both connections open the command goes to the Discord-shaped one alone.
#[tokio::test]
async fn a_bots_native_socket_is_not_sent_the_command_either() {
    let command = json!({"name": "roll", "description": "x"});
    let mut stage = stage("delivery-both", command).await;
    let store = &stage.world.app.store;
    let context = store.authenticate_bot(&stage.world.bot).await.unwrap();
    let ticket = store.mint_ws_ticket(&context.unwrap()).await.unwrap().0;
    let mut native = connect(listen(&stage.world).await, &ticket).await;
    assert_eq!(say(&stage.world, Uuid::now_v7(), "/roll").await.0, 200);
    stage.interaction().await;
    let member = stage.world.app.member.token.clone();
    stage.world.person_says(&member, "after it").await;
    loop {
        let frame = read_frame(&mut native).await;
        assert_ne!(frame["type"], "interaction.created", "{frame}");
        if frame["type"] == "message.created" {
            break;
        }
    }
}

/// Time for a session to hear of what the test just did.
const SETTLE: std::time::Duration = std::time::Duration::from_millis(300);

/// The commands a connection is given before it has nothing more to say for a moment.
async fn commands_until_quiet(on: &mut Live) -> Vec<Value> {
    let mut given = Vec::new();
    let quiet = std::time::Duration::from_millis(700);
    while let Ok(Some(frame)) = tokio::time::timeout(quiet, on.frame()).await {
        if frame["t"] == "INTERACTION_CREATE" {
            given.push(frame["d"].clone());
        }
    }
    given
}

/// Signs in with a new process, and says what commands that one is given.
async fn commands_of_a_new_process(world: &World, shard: [u32; 2]) -> (Live, Vec<Value>) {
    let mut new = Live::open(listen(world).await, "").await;
    new.identify_as(&world.bot, EVERYTHING, shard).await;
    let given = commands_until_quiet(&mut new).await;
    (new, given)
}

/// The bot's process dies without a word, somebody runs its command, and a new process signs in.
#[tokio::test]
async fn a_command_waits_for_a_bots_new_process() {
    let command = json!({"name": "roll", "description": "x"});
    let Stage { world, live, .. } = stage("delivery-anew", command).await;
    live.cut();
    let id = Uuid::now_v7();
    assert_eq!(say(&world, id, "/roll").await.0, 200);
    let (new, given) = commands_of_a_new_process(&world, [0, 1]).await;
    assert_eq!(given.len(), 1, "{given:?}");
    assert_eq!(given[0]["data"]["name"], "roll");
    // It may have been what killed the bot, so nobody gets it a third time.
    new.cut();
    let (_, again) = commands_of_a_new_process(&world, [0, 1]).await;
    assert_eq!(again, Vec::<Value>::new());
}

/// What the bot has answered, or has seen by its own word, was not lost with its process.
#[tokio::test]
async fn a_new_process_is_not_given_what_the_old_one_had() {
    let command = json!({"name": "roll", "description": "x"});
    let mut stage = stage("delivery-had", command).await;
    assert_eq!(say(&stage.world, Uuid::now_v7(), "/roll").await.0, 200);
    let seen = stage.interaction().await;
    let beat = json!({"op": 1, "d": stage.live.seen});
    stage.live.send(beat).await;
    stage.live.op(11).await;
    assert_eq!(say(&stage.world, Uuid::now_v7(), "/roll").await.0, 200);
    let answered = stage.interaction().await;
    let done = stage.answer(&answered, json!({"type": 5})).await;
    assert!(done.status.is_success(), "{}", done.body);
    assert_eq!(say(&stage.world, Uuid::now_v7(), "/roll").await.0, 200);
    let lost = stage.interaction().await;
    let Stage { world, live, .. } = stage;
    live.cut();
    let (_, given) = commands_of_a_new_process(&world, [0, 1]).await;
    let ids: Vec<&Value> = given.iter().map(|one| &one["id"]).collect();
    assert_eq!(ids, [&lost["id"]], "seen: {seen}");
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

/// The bot closes its connection for good with a command unconfirmed, and signs in again later.
#[tokio::test]
async fn a_command_waits_for_a_start_after_a_goodbye() {
    let command = json!({"name": "roll", "description": "x"});
    let Stage { world, live, .. } = stage("delivery-after-goodbye", command).await;
    assert_eq!(say(&world, Uuid::now_v7(), "/roll").await.0, 200);
    tokio::time::sleep(SETTLE).await;
    live.leave().await;
    tokio::time::sleep(SETTLE).await;
    let (_, given) = commands_of_a_new_process(&world, [0, 1]).await;
    assert_eq!(given.len(), 1, "{given:?}");
}

/// Of two parts and another bot, a waiting command goes to the right part of the right bot.
#[tokio::test]
async fn a_waiting_command_goes_to_the_right_part_of_the_right_bot() {
    let command = json!({"name": "roll", "description": "x"});
    let Stage { world, live, .. } = stage("delivery-part", command).await;
    assert_eq!(say(&world, Uuid::now_v7(), "/roll").await.0, 200);
    tokio::time::sleep(SETTLE).await;
    live.leave().await;
    tokio::time::sleep(SETTLE).await;
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let guild: u64 = world.guild.parse().unwrap();
    let right = u32::try_from((guild >> 22) % 2).unwrap();
    let parts = [
        (&other, [0, 1]),
        (&world.bot, [1 - right, 2]),
        (&world.bot, [right, 2]),
        (&world.bot, [right, 2]),
    ];
    let mut heard = Vec::new();
    for (token, shard) in parts {
        let mut new = Live::open(listen(&world).await, "").await;
        new.identify_as(token, EVERYTHING, shard).await;
        heard.push(commands_until_quiet(&mut new).await.len());
    }
    assert_eq!(heard, [0, 0, 1, 0]);
}

/// The server starts the session anew while the bot works on a command. The bot is alive and
/// says in its RESUME that it has it, so it must not get it again when it identifies.
#[tokio::test]
async fn a_bot_that_resumes_a_session_the_server_ended_is_not_told_twice() {
    let hub = Hub::new();
    let app = TestApp::start_with("delivery-anew-resume", |state| state.hub(hub.clone())).await;
    let state = builder(app.store.clone()).hub(hub).build();
    let world = World::in_app(app, PLAIN).await;
    let command = json!({"name": "roll", "description": "x"});
    let mut stage = stage_in(world, command).await;
    stage.run(json!([]), None).await;
    state.discord_renumbered(Renumbered::Server);
    stage.live.op(7).await;
    let Stage { world, live, .. } = stage;
    let (session, seen) = live.cut();
    let mut back = Live::open(listen(&world).await, "").await;
    let resume = json!({"token": world.bot, "session_id": session, "seq": seen});
    back.send(json!({"op": 6, "d": resume})).await;
    assert_eq!(back.op(9).await["d"], false);
    back.identify(&world.bot, EVERYTHING).await;
    assert_eq!(commands_until_quiet(&mut back).await, Vec::<Value>::new());
}

/// Two copies are told of a command, one says that it has it, and the other dies without a word.
#[tokio::test]
async fn what_another_copy_has_confirmed_is_not_handed_on() {
    let command = json!({"name": "roll", "description": "x"});
    let mut stage = stage("delivery-copy", command).await;
    let mut copy = Live::open(listen(&stage.world).await, "").await;
    copy.identify(&stage.world.bot, EVERYTHING).await;
    assert_eq!(say(&stage.world, Uuid::now_v7(), "/roll").await.0, 200);
    stage.interaction().await;
    copy.next("INTERACTION_CREATE").await;
    copy.send(json!({"op": 1, "d": copy.seen})).await;
    copy.op(11).await;
    let Stage { world, live, .. } = stage;
    live.cut();
    tokio::time::sleep(SETTLE).await;
    let (_, given) = commands_of_a_new_process(&world, [0, 1]).await;
    assert_eq!(given, Vec::<Value>::new());
}

/// The old session is still waiting for its bot when the new one starts.
#[tokio::test]
async fn a_start_next_to_a_waiting_session_is_told_each_command_once() {
    let command = json!({"name": "roll", "description": "x"});
    let Stage { world, live, .. } = stage("delivery-next-to", command).await;
    live.cut();
    assert_eq!(say(&world, Uuid::now_v7(), "/roll").await.0, 200);
    let mut new = Live::open(listen(&world).await, "").await;
    new.identify(&world.bot, EVERYTHING).await;
    assert_eq!(say(&world, Uuid::now_v7(), "/roll").await.0, 200);
    let mut ids: Vec<String> = commands_until_quiet(&mut new)
        .await
        .iter()
        .map(|one| one["id"].as_str().unwrap().to_owned())
        .collect();
    let told = ids.len();
    ids.sort();
    ids.dedup();
    assert_eq!((told, ids.len()), (2, 2), "{ids:?}");
}

/// The event a session took over can still be on its way to it from the server.
#[tokio::test]
async fn a_command_that_arrives_after_it_was_handed_on_is_told_once() {
    let hub = Hub::new();
    let app = TestApp::start_with("delivery-late", |state| state.hub(hub.clone())).await;
    let world = World::in_app(app, PLAIN).await;
    let command = json!({"name": "roll", "description": "x"});
    let Stage { world, live, .. } = stage_in(world, command).await;
    let mut lasting = hub.subscribe();
    assert_eq!(say(&world, Uuid::now_v7(), "/roll").await.0, 200);
    let event = loop {
        let event = lasting.recv().await.unwrap().into_inner();
        if matches!(event, Event::InteractionCreated { .. }) {
            break event;
        }
    };
    live.cut();
    let (mut new, given) = commands_of_a_new_process(&world, [0, 1]).await;
    assert_eq!(given.len(), 1, "{given:?}");
    hub.publish(event);
    assert_eq!(commands_until_quiet(&mut new).await, Vec::<Value>::new());
}

/// A number this session never reached is another session's, and says nothing about this one.
#[tokio::test]
async fn a_resume_with_a_number_never_reached_does_not_confirm_a_command() {
    let command = json!({"name": "roll", "description": "x"});
    let mut stage = stage("delivery-too-high", command).await;
    assert_eq!(say(&stage.world, Uuid::now_v7(), "/roll").await.0, 200);
    let lost = stage.interaction().await;
    let Stage { world, live, .. } = stage;
    let (session, seen) = live.cut();
    let mut back = Live::open(listen(&world).await, "").await;
    let resume = json!({"token": world.bot, "session_id": session, "seq": seen + 7});
    back.send(json!({"op": 6, "d": resume})).await;
    assert_eq!(back.op(9).await["d"], false);
    back.identify(&world.bot, EVERYTHING).await;
    let given = commands_until_quiet(&mut back).await;
    let ids: Vec<&Value> = given.iter().map(|one| &one["id"]).collect();
    assert_eq!(ids, [&lost["id"]]);
}

/// Neither of a session that still waited when the bot left, nor of one that was over by then.
#[tokio::test]
async fn a_bot_that_left_and_came_back_is_not_given_its_old_commands() {
    for is_over in [false, true] {
        let command = json!({"name": "roll", "description": "x"});
        let name = format!("delivery-left-{is_over}");
        let mut stage = stage(&name, command).await;
        assert_eq!(say(&stage.world, Uuid::now_v7(), "/roll").await.0, 200);
        stage.interaction().await;
        let Stage {
            mut world, live, ..
        } = stage;
        if is_over {
            live.leave().await;
        } else {
            live.cut();
        }
        tokio::time::sleep(SETTLE).await;
        let guild = format!("/users/@me/guilds/{}", world.guild);
        world.ok("DELETE", &guild, Value::Null).await;
        let again = format!("/bots/{}/token", world.bot_uuid);
        let admin = &world.app.admin.token;
        let made = world.native(admin, "POST", &again, json!({})).await;
        made["token"].as_str().unwrap().clone_into(&mut world.bot);
        let (_, given) = commands_of_a_new_process(&world, [0, 1]).await;
        assert_eq!(given, Vec::<Value>::new(), "{name}");
    }
}
