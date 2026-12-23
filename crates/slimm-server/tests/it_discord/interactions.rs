// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A command run from a client, a press, a form and suggestions, and every way to answer them.

use serde_json::{Value, json};
use uuid::Uuid;

use super::description::is_a;
use super::socket::{EVERYTHING, Live, listen};
use super::support::ws::{Client, connect, read_frame_of_type};
use super::world::World;

/// A world with a live bot and one registered command.
pub struct Stage {
    pub world: World,
    pub live: Live,
    pub command: Value,
}

pub async fn stage(name: &str, command: Value) -> Stage {
    stage_in(World::start(name).await, command).await
}

pub async fn stage_in(world: World, command: Value) -> Stage {
    let base = format!(
        "/applications/{}/guilds/{}/commands",
        world.bot_id, world.guild
    );
    let command = world.ok("POST", &base, command).await;
    let live = Live::start(&world, EVERYTHING).await;
    Stage {
        world,
        live,
        command,
    }
}

impl Stage {
    fn commands(&self) -> String {
        format!("/channels/{}/app-commands", self.world.general_uuid)
    }

    /// The command's own id, as a client learns it.
    pub async fn command_uuid(&self) -> String {
        let all = self.world.member_reads(&self.commands()).await;
        all[0]["id"]
            .as_str()
            .expect("one command on offer")
            .to_owned()
    }

    /// The member runs the command; what the bot is sent.
    pub async fn run(&mut self, options: Value, target: Option<&str>) -> Value {
        let path = format!("{}/{}/run", self.commands(), self.command_uuid().await);
        let body = json!({"id": Uuid::now_v7(), "options": options, "target_id": target});
        let member = self.world.app.member.token.clone();
        self.world.native(&member, "POST", &path, body).await;
        self.interaction().await
    }

    /// The member's own client.
    pub async fn client(&self) -> Client {
        self.client_of(&self.world.app.member.token).await
    }

    pub async fn client_of(&self, token: &str) -> Client {
        let store = &self.world.app.store;
        let context = store.authenticate(token).await;
        let ticket = store.mint_ws_ticket(&context.unwrap().unwrap()).await;
        connect(listen(&self.world).await, &ticket.unwrap().0).await
    }

    pub async fn interaction(&mut self) -> Value {
        let sent = self.live.next("INTERACTION_CREATE").await;
        assert_eq!(sent["application_id"], self.world.bot_id);
        sent
    }

    pub async fn answer(&self, to: &Value, answer: Value) -> super::world::Reply {
        let (id, token) = (to["id"].as_str().unwrap(), to["token"].as_str().unwrap());
        let path = format!("/interactions/{id}/{token}/callback?with_response=1");
        self.world.call("POST", &path, answer).await
    }

    pub fn webhook(&self, of: &Value) -> String {
        format!(
            "/webhooks/{}/{}",
            self.world.bot_id,
            of["token"].as_str().unwrap()
        )
    }

    /// The member presses a control on a message named by its Discord id.
    pub async fn press(&mut self, message: &Value, custom_id: &str, values: Value) -> Value {
        let id = message["id"].as_str().unwrap().parse().unwrap();
        let (low, high) = slimm_discord::ids::Snowflake(id).uuid_range();
        let path = format!("/channels/{}/messages?limit=50", self.world.general_uuid);
        let listed = self.world.member_reads(&path).await;
        let uuids = listed
            .as_array()
            .unwrap()
            .iter()
            .map(|one| one["id"].as_str().unwrap());
        let uuid = uuids.filter_map(|id| Uuid::parse_str(id).ok()).find(|id| {
            (low..=high).contains(id) && super::world::number(&id.to_string()) == message["id"]
        });
        self.press_uuid(
            &uuid.expect("a public message").to_string(),
            custom_id,
            values,
        )
        .await
    }

    pub async fn press_uuid(&mut self, message: &str, custom_id: &str, values: Value) -> Value {
        let path = format!(
            "/channels/{}/messages/{message}/interactions",
            self.world.general_uuid
        );
        let mut body = json!({"id": Uuid::now_v7(), "custom_id": custom_id});
        if !values.is_null() {
            body["values"] = values;
        }
        let member = self.world.app.member.token.clone();
        self.world.native(&member, "POST", &path, body).await;
        self.interaction().await
    }
}

pub fn button(id: &str) -> Value {
    json!({"type": 1, "components": [{"type": 2, "style": 1, "label": "Press", "custom_id": id}]})
}

#[tokio::test]
async fn a_command_arrives_with_its_options_and_is_answered() {
    let options = json!([
        {"type": 1, "name": "give", "description": "x", "options": [
            {"type": 6, "name": "to", "description": "x", "required": true},
            {"type": 7, "name": "where", "description": "x"},
            {"type": 8, "name": "role", "description": "x"},
            {"type": 4, "name": "amount", "description": "x", "choices": [{"name": "Two", "value": 2}]},
            {"type": 10, "name": "weight", "description": "x"},
            {"type": 5, "name": "loud", "description": "x"},
            {"type": 3, "name": "why", "description": "x"}]}]);
    let command = json!({"name": "coin", "description": "x", "options": options});
    let mut stage = stage("run", command).await;
    let member = stage.world.app.member.id.to_string();
    let role = stage.world.app.create_role("Fans", 0).await;
    let given = json!([{"name": "give", "type": 1, "options": [
        {"name": "to", "type": 6, "value": member},
        {"name": "where", "type": 7, "value": stage.world.general_uuid},
        {"name": "role", "type": 8, "value": role},
        {"name": "amount", "type": 4, "value": 2},
        {"name": "weight", "type": 10, "value": 1.5},
        {"name": "loud", "type": 5, "value": true},
        {"name": "why", "type": 3, "value": "for @member"}]}]);
    let sent = stage.run(given, None).await;
    assert_eq!(
        (&sent["type"], &sent["data"]["id"]),
        (&json!(2), &stage.command["id"])
    );
    assert_eq!(sent["data"]["guild_id"], stage.world.guild);
    let inner = &sent["data"]["options"][0]["options"];
    let number = stage.world.member_number();
    assert_eq!(inner[0]["value"], number);
    assert_eq!(inner[6]["value"], format!("for <@{number}>"));
    let resolved = &sent["data"]["resolved"];
    assert_eq!(resolved["users"][&number]["username"], "member");
    assert!(resolved["channels"][&stage.world.general]["permissions"].is_string());
    assert_eq!(resolved["roles"].as_object().unwrap().len(), 1);
    assert_eq!(sent["member"]["user"]["id"], number);

    let reply = stage
        .answer(&sent, json!({"type": 4, "data": {"content": "Given"}}))
        .await;
    assert_eq!(reply.status, 200);
    assert_eq!(reply.body["resource"]["message"]["content"], "Given");
    let again = stage
        .answer(&sent, json!({"type": 4, "data": {"content": "Given"}}))
        .await;
    assert_eq!(
        (again.status.as_u16(), &again.body["code"]),
        (400, &json!(40060))
    );
}

/// YAGPDB takes back every deferred answer and says what it has to say after it.
#[tokio::test]
async fn a_deferred_answer_can_be_taken_back_before_it_came() {
    let mut stage = stage("defer-back", json!({"name": "slow", "description": "x"})).await;
    for flags in [0, 64] {
        let sent = stage.run(json!([]), None).await;
        let later = json!({"type": 5, "data": {"flags": flags}});
        assert_eq!(stage.answer(&sent, later).await.status, 200);
        let original = format!("{}/messages/@original", stage.webhook(&sent));
        let world = &stage.world;
        world.ok("DELETE", &original, Value::Null).await;
        for method in ["GET", "DELETE"] {
            let gone = (method, original.as_str());
            world.refused(gone, Value::Null, 404, 10008).await;
        }
        let said = json!({"content": "After all"});
        let said = world.ok("POST", &stage.webhook(&sent), said).await;
        assert_eq!(
            (&said["content"], &said["flags"]),
            (&json!("After all"), &json!(0))
        );
    }
}

#[tokio::test]
async fn a_deferred_answer_is_filled_in_followed_up_and_removed() {
    let mut stage = stage("defer", json!({"name": "slow", "description": "x"})).await;
    let sent = stage.run(json!([]), None).await;
    let reply = stage.answer(&sent, json!({"type": 5})).await;
    assert_eq!(reply.body["interaction"]["response_message_loading"], true);
    let promised = reply.body["interaction"]["response_message_id"].clone();
    let original = format!("{}/messages/@original", stage.webhook(&sent));
    let world = &stage.world;
    assert_eq!(world.get(&original).await["id"], promised);
    let filled = world
        .ok("PATCH", &original, json!({"content": "Done"}))
        .await;
    assert_eq!(
        (&filled["id"], &filled["content"]),
        (&promised, &json!("Done"))
    );
    assert_eq!(
        filled["interaction_metadata"]["user"]["id"],
        world.member_number()
    );

    let more = world
        .ok("POST", &stage.webhook(&sent), json!({"content": "And"}))
        .await;
    let more = format!(
        "{}/messages/{}",
        stage.webhook(&sent),
        more["id"].as_str().unwrap()
    );
    assert_eq!(
        world
            .ok("PATCH", &more, json!({"content": "And more"}))
            .await["content"],
        "And more"
    );
    world.ok("DELETE", &more, Value::Null).await;
    world.ok("DELETE", &original, Value::Null).await;
    world
        .refused(("GET", &original), Value::Null, 404, 10008)
        .await;
}

#[tokio::test]
async fn a_press_and_a_choice_reach_the_bot_and_change_the_message() {
    let mut stage = stage("press", json!({"name": "x", "description": "x"})).await;
    let menu = json!({"type": 1, "components": [{"type": 3, "custom_id": "pick",
        "options": [{"label": "One", "value": "1"}, {"label": "Two", "value": "2"}]}]});
    let shown = stage
        .world
        .say(json!({"content": "Game", "components": [button("go"), menu]}))
        .await;
    let press = stage.press(&shown, "go", Value::Null).await;
    assert_eq!(
        (&press["type"], &press["data"]["component_type"]),
        (&json!(3), &json!(2))
    );
    assert_eq!(press["message"]["id"], shown["id"]);

    let changed = stage
        .answer(&press, json!({"type": 7, "data": {"content": "Round 2"}}))
        .await;
    let message = &changed.body["resource"]["message"];
    assert_eq!(
        (&message["id"], &message["content"]),
        (&shown["id"], &json!("Round 2"))
    );
    assert_eq!(
        message["components"].as_array().unwrap().len(),
        2,
        "unnamed controls stay"
    );
    let again = stage.answer(&press, json!({"type": 6})).await;
    assert_eq!(
        again.body["code"], 40060,
        "an update without controls is an answer"
    );

    let choice = stage.press(&shown, "pick", json!(["2"])).await;
    assert_eq!(
        (&choice["data"]["component_type"], &choice["data"]["values"]),
        (&json!(3), &json!(["2"]))
    );
    assert_eq!(stage.answer(&choice, json!({"type": 6})).await.status, 200);
}

#[tokio::test]
async fn an_update_without_controls_tells_the_person_it_was_answered() {
    let mut stage = stage("update-ack", json!({"name": "x", "description": "x"})).await;
    let mut client = stage.client().await;
    let shown = stage
        .world
        .say(json!({"content": "Game", "components": [button("go")]}))
        .await;
    let press = stage.press(&shown, "go", Value::Null).await;
    stage
        .answer(&press, json!({"type": 7, "data": {"content": "seen"}}))
        .await;
    let frame = read_frame_of_type(&mut client, "interaction.answered").await;
    assert!(frame["interaction_id"].is_string(), "{frame}");
}

#[tokio::test]
async fn a_form_opens_and_its_answers_come_back() {
    let mut stage = stage("modal", json!({"name": "report", "description": "x"})).await;
    let mut client = stage.client().await;
    let sent = stage.run(json!([]), None).await;
    let modal = json!({"custom_id": "form", "title": "Report", "components": [
        {"type": 1, "components": [{"type": 4, "custom_id": "what", "label": "What", "style": 2}]}]});
    assert!(
        stage
            .answer(&sent, json!({"type": 9, "data": modal}))
            .await
            .status
            .is_success()
    );
    let opened = read_frame_of_type(&mut client, "interaction.form").await;
    let path = format!(
        "/channels/{}/interactions/{}/submit",
        stage.world.general_uuid,
        opened["interaction_id"].as_str().unwrap()
    );
    let body = json!({"id": Uuid::now_v7(), "fields": {"what": "broken"}});
    let member = stage.world.app.member.token.clone();
    stage.world.native(&member, "POST", &path, body).await;
    let back = stage.interaction().await;
    assert_eq!(
        (&back["type"], &back["data"]["custom_id"]),
        (&json!(5), &json!("form"))
    );
    assert_eq!(
        back["data"]["components"][0]["components"][0]["value"],
        "broken"
    );
    let reply = stage
        .answer(&back, json!({"type": 4, "data": {"content": "Thanks"}}))
        .await;
    assert_eq!(reply.status, 200);
}

#[tokio::test]
async fn suggestions_come_from_the_bot_while_the_person_waits() {
    let options = json!([{"type": 3, "name": "city", "description": "x", "autocomplete": true}]);
    let mut stage = stage(
        "suggest",
        json!({"name": "weather", "description": "x", "options": options}),
    )
    .await;
    let id = stage.command_uuid().await;
    let path = format!("{}/{id}/suggestions", stage.commands());
    let body = json!({"options": [{"name": "city", "type": 3, "value": "be", "focused": true}]});
    let (router, member) = (
        stage.world.app.router.clone(),
        stage.world.app.member.token.clone(),
    );
    let asking = tokio::spawn(async move {
        super::support::app::call(&router, "POST", &path, Some(&member), Some(body)).await
    });
    let question = stage.interaction().await;
    assert_eq!(
        (
            &question["type"],
            &question["data"]["options"][0]["focused"]
        ),
        (&json!(4), &json!(true))
    );
    let choices = json!({"choices": [{"name": "Berlin", "value": "berlin"}]});
    let reply = stage
        .answer(&question, json!({"type": 8, "data": choices}))
        .await;
    assert!(reply.status.is_success());
    let (status, shown) = asking.await.unwrap();
    assert_eq!((status.as_u16(), shown), (200, choices));
}

#[tokio::test]
async fn a_menu_command_carries_its_target() {
    let mut stage = stage("target", json!({"name": "Quote", "type": 3})).await;
    let said = stage
        .world
        .person_says(&stage.world.app.member.token, "wise words")
        .await;
    let sent = stage.run(json!([]), said["id"].as_str()).await;
    let target = sent["data"]["target_id"].as_str().unwrap();
    assert_eq!(
        sent["data"]["resolved"]["messages"][target]["content"],
        "wise words"
    );
    is_a(
        "MessageResponse",
        &sent["data"]["resolved"]["messages"][target],
    );
}

#[tokio::test]
async fn a_token_is_good_for_its_own_interaction_only() {
    let mut stage = stage("token", json!({"name": "x", "description": "x"})).await;
    let sent = stage.run(json!([]), None).await;
    let other = stage.run(json!([]), None).await;
    stage
        .answer(&sent, json!({"type": 4, "data": {"content": "a"}}))
        .await;
    stage
        .answer(&other, json!({"type": 4, "data": {"content": "b"}}))
        .await;
    let theirs = stage
        .world
        .get(&format!("{}/messages/@original", stage.webhook(&other)))
        .await;
    let path = format!(
        "{}/messages/{}",
        stage.webhook(&sent),
        theirs["id"].as_str().unwrap()
    );
    stage
        .world
        .refused(("GET", &path), Value::Null, 404, 10008)
        .await;
    let forged = format!(
        "/webhooks/{}/{}x",
        stage.world.bot_id,
        sent["token"].as_str().unwrap()
    );
    stage
        .world
        .refused(("POST", &forged), json!({"content": "c"}), 404, 10015)
        .await;
}

/// Discord's bits for sending messages, banning people and administering.
const SEND: u64 = 1 << 11;
const BAN: u64 = 1 << 2;
const ADMIN: u64 = 1 << 3;

#[tokio::test]
async fn a_persons_permissions_are_the_ones_of_their_roles_right_now() {
    let mut stage = stage("permissions", json!({"name": "who", "description": "x"})).await;
    let held = |sent: &Value| -> u64 {
        sent["member"]["permissions"]
            .as_str()
            .unwrap()
            .parse()
            .unwrap()
    };
    let before = stage.run(json!([]), None).await;
    assert_eq!(held(&before) & (SEND | BAN | ADMIN), SEND);

    let ban = slimm_server::permissions::Permissions::BAN_MEMBERS.bits();
    let role = stage.world.app.create_role("Wardens", ban).await;
    let path = format!("/members/{}/roles/{role}", stage.world.app.member.id);
    let admin = stage.world.app.admin.token.clone();
    stage.world.native(&admin, "PUT", &path, Value::Null).await;
    let after = stage.run(json!([]), None).await;
    assert_eq!(held(&after) & (SEND | BAN | ADMIN), SEND | BAN);
    assert_eq!(
        after["member"]["roles"],
        json!([super::world::number(&role)])
    );
}

#[tokio::test]
async fn a_refused_answer_may_be_given_again_and_a_given_one_may_not() {
    let mut stage = stage("answer-again", json!({"name": "x", "description": "x"})).await;
    let sent = stage.run(json!([]), None).await;
    let long = json!({"type": 4, "data": {"content": "x".repeat(2001)}});
    assert_eq!(stage.answer(&sent, long).await.status, 400);
    let good = json!({"type": 4, "data": {"content": "short"}});
    assert_eq!(stage.answer(&sent, good.clone()).await.status, 200);
    let again = stage.answer(&sent, good).await;
    assert_eq!(again.body["code"], 40060, "{}", again.body);
    let path = format!("/channels/{}/messages", stage.world.general);
    assert_eq!(stage.world.get(&path).await.as_array().unwrap().len(), 1);
}

/// The message is out by the time the mark fails. A refusal would have the bot send it again.
#[tokio::test]
async fn an_answer_that_cannot_be_marked_is_still_given_once() {
    for private in [false, true] {
        let name = format!("unmarked-{private}");
        let mut stage = stage(&name, json!({"name": "x", "description": "x"})).await;
        let sent = stage.run(json!([]), None).await;
        let broken = "CREATE TRIGGER no_mark BEFORE UPDATE OF answered_at ON interactions
                      BEGIN SELECT RAISE(ABORT, 'injected'); END";
        sqlx::query(broken)
            .execute(&stage.world.app.pool)
            .await
            .unwrap();
        let flags = if private { 64 } else { 0 };
        let answer = json!({"type": 4, "data": {"content": "once", "flags": flags}});
        let given = stage.answer(&sent, answer.clone()).await;
        assert_eq!(given.status, 200, "{}", given.body);
        let again = stage.answer(&sent, answer).await;
        assert_eq!(again.body["code"], 40060, "{}", again.body);

        let hook = stage.webhook(&sent);
        let more = json!({"content": "more", "flags": flags});
        stage.world.ok("POST", &hook, more).await;
        let path = format!("/channels/{}/messages", stage.world.general);
        let public = stage.world.get(&path).await.as_array().unwrap().len();
        assert_eq!(public, if private { 0 } else { 2 });
    }
}
