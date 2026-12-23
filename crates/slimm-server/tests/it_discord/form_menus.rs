// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Forms with more in them than texts, as bots send them and as they get them back.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::hidden::closed_channel;
use super::interactions::{Stage, stage_in};
use super::support::app::TestApp;
use super::support::ws::{Client, read_frame_of_type};
use super::world::{PLAIN, Reply, World, number};

/// A bot whose command the member just ran, and who can be shown a form for it.
pub struct Form {
    pub stage: Stage,
    pub client: Client,
    pub asked: Value,
    /// What the member's app was sent.
    pub shown: Value,
}

impl Form {
    pub async fn ready(app: TestApp) -> Self {
        let world = World::in_app(app, PLAIN).await;
        let mut stage = stage_in(world, json!({"name": "ask", "description": "x"})).await;
        let client = stage.client().await;
        let asked = stage.run(json!([]), None).await;
        Self {
            stage,
            client,
            asked,
            shown: Value::Null,
        }
    }

    pub async fn send(&self, components: Value) -> Reply {
        let data = json!({"custom_id": "m", "title": "Settings", "components": components});
        let answer = json!({"type": 9, "data": data});
        self.stage.answer(&self.asked, answer).await
    }

    /// Each component in a label of its own.
    pub async fn open(&mut self, components: Vec<Value>) {
        let label = |one| json!({"type": 18, "label": "L", "component": one});
        let reply = self.send(components.into_iter().map(label).collect()).await;
        assert!(reply.status.is_success(), "{}", reply.body);
        self.shown = read_frame_of_type(&mut self.client, "interaction.form").await;
    }

    pub async fn submit(&self, answers: Value) -> (u16, Value) {
        self.submit_as(&Uuid::now_v7().to_string(), answers).await
    }

    pub async fn submit_as(&self, id: &str, mut answers: Value) -> (u16, Value) {
        let world = &self.stage.world;
        let origin = self.shown["interaction_id"].as_str().unwrap();
        let path = format!(
            "/channels/{}/interactions/{origin}/submit",
            world.general_uuid
        );
        answers["id"] = json!(id);
        if answers["fields"].is_null() {
            answers["fields"] = json!({});
        }
        let member = &world.app.member.token;
        let (status, said) = world.app.call("POST", &path, member, Some(answers)).await;
        (status.as_u16(), said)
    }

    /// Sends the choices, and answers what the bot is told.
    pub async fn filled(&mut self, choices: Value) -> Value {
        let (status, said) = self.submit(json!({"choices": choices})).await;
        assert_eq!(status, 200, "{said}");
        self.stage.interaction().await["data"].take()
    }
}

async fn form(name: &str, components: Vec<Value>) -> Form {
    let mut form = Form::ready(TestApp::start(name).await).await;
    form.open(components).await;
    form
}

fn options(values: &[&str]) -> Value {
    values
        .iter()
        .map(|value| json!({"label": value, "value": value}))
        .collect()
}

/// The shapes real bots send: nulls and empty lists for what they do not use, and no numbers.
#[tokio::test]
async fn every_kind_of_choice_is_shown_and_comes_back() {
    let mut form = form(
        "form-kinds",
        vec![
            json!({"type": 3, "custom_id": "sites", "options": options(&["a", "b", "c"]),
                "placeholder": "Pick", "min_values": 0, "max_values": 3, "required": false,
                "disabled": false, "channel_types": [], "default_values": []}),
            json!({"type": 21, "custom_id": "action", "required": true, "options": [
                {"label": "Ban", "value": "ban", "description": null},
                {"label": "Kick", "value": "kick", "default": true}]}),
            json!({"type": 22, "custom_id": "more", "options": options(&["x", "y"]),
                "min_values": 0, "max_values": 2, "required": false}),
            json!({"type": 23, "custom_id": "reset", "default": false}),
            json!({"type": 4, "custom_id": "why", "style": 1, "required": false}),
        ],
    )
    .await;
    let fields = &form.shown["form"]["fields"];
    let kinds: Vec<_> = (0..5).map(|at| fields[at]["kind"].clone()).collect();
    let expected = json!(["select", "radio", "checkboxes", "checkbox", null]);
    assert_eq!(json!(kinds), expected);
    assert_eq!(fields[0]["prompt"], "Pick");
    assert_eq!(fields[1]["options"][1]["default"], true);

    let back = form.filled(json!({"sites": ["c", "a"], "more": []})).await;
    let said = |at: usize| back["components"][at]["component"].clone();
    let expected = json!({"type": 3, "id": 2, "custom_id": "sites", "values": ["c", "a"]});
    assert_eq!(
        (back["components"][0]["type"].as_u64(), said(0)),
        (Some(18), expected)
    );
    // Untouched, so what the bot chose.
    assert_eq!(
        said(1),
        json!({"type": 21, "id": 4, "custom_id": "action", "value": "kick"})
    );
    assert_eq!(said(2)["values"], json!([]));
    assert_eq!(said(3)["value"], false);
    assert_eq!(said(4)["value"], "");
    assert!(back.get("resolved").is_none(), "{back}");
}

#[tokio::test]
async fn people_roles_and_channels_come_with_the_objects_behind_them() {
    let app = TestApp::start("form-ids").await;
    let role = app.create_role("Fans", 0).await;
    let voice = app.create_channel("lounge").await;
    let (member, admin) = (app.member.id.to_string(), app.admin.id.to_string());
    let given = format!("/members/{admin}/roles/{role}");
    let (status, _) = app.call("PUT", &given, &app.admin.token, None).await;
    assert!(status.is_success(), "{status}");
    let mut form = Form::ready(app).await;
    form.open(vec![
        json!({"type": 5, "custom_id": "who", "max_values": 5,
            "default_values": [{"id": number(&member), "type": "user"}]}),
        json!({"type": 6, "custom_id": "role"}),
        json!({"type": 7, "custom_id": "either", "max_values": 2}),
        json!({"type": 8, "custom_id": "where", "channel_types": [0, 5]}),
    ])
    .await;
    let first = &form.shown["form"]["fields"][0];
    assert_eq!(
        (&first["kind"], &first["default_values"]),
        (&json!("people"), &json!([member]))
    );
    assert_eq!(
        form.shown["form"]["fields"][3]["channel_kinds"],
        json!(["text", "canvas"])
    );

    let choices =
        json!({"who": [admin, member], "role": [role], "either": [role, admin], "where": [voice]});
    let back = form.filled(choices).await;
    let values = |at: usize| back["components"][at]["component"]["values"].clone();
    let (admin, role, voice) = (number(&admin), number(&role), number(&voice));
    assert_eq!(values(0), json!([admin, number(&member)]));
    assert_eq!(values(1), json!([role]));
    assert_eq!(values(2), json!([role, admin]));
    assert_eq!(values(3), json!([voice]));
    let found = &back["resolved"];
    assert_eq!(found["users"].as_object().unwrap().len(), 2);
    assert!(found["users"][&admin]["username"].is_string(), "{found}");
    assert!(found["members"][&admin].is_object(), "{found}");
    assert_eq!(found["roles"][&role]["name"], "Fans");
    assert_eq!(found["channels"][&voice]["name"], "lounge");
}

#[tokio::test]
async fn a_category_can_be_chosen() {
    let app = TestApp::start("form-category").await;
    let admin = app.admin.token.clone();
    let body = json!({"name": "Games"});
    let (_, made) = app.call("POST", "/categories", &admin, Some(body)).await;
    let category = made["id"].as_str().expect("a category").to_owned();
    let channel = app.create_channel("lobby").await;
    let mut form = Form::ready(app).await;
    let menu = json!({"type": 8, "custom_id": "where", "channel_types": [4], "min_values": 0});
    form.open(vec![menu]).await;
    let of = |id: &str| json!({"choices": {"where": [id]}});
    // An empty one is listed to nobody but whoever manages channels.
    assert_eq!(form.submit(of(&category)).await.0, 400);
    let app = &form.stage.world.app;
    let body = json!({"name": "chess", "category_id": category});
    let (status, said) = app.call("POST", "/channels", &admin, Some(body)).await;
    assert!(status.is_success(), "{status} {said}");
    assert_eq!(form.submit(of(&channel)).await.0, 400, "no category");
    let back = form.filled(json!({"where": [category]})).await;
    let id = number(&category);
    assert_eq!(back["components"][0]["component"]["values"], json!([id]));
    assert_eq!(back["resolved"]["channels"][&id]["type"], 4);
}

/// Hidden things answer as things that never were, and a refusal costs the person nothing.
#[tokio::test]
async fn only_what_the_person_may_see_can_be_chosen() {
    let app = TestApp::start("form-hidden").await;
    let empty = app.create_role("Secret", 0).await;
    let mut form = Form::ready(app).await;
    let world = &form.stage.world;
    let staff = closed_channel(world).await;
    let everyone = world.guild.clone();
    let menus = vec![
        json!({"type": 8, "custom_id": "where", "required": false,
            "default_values": [{"id": number(&staff), "type": "channel"}]}),
        json!({"type": 6, "custom_id": "role", "required": false,
            "default_values": [{"id": number(&empty), "type": "role"}]}),
        json!({"type": 7, "custom_id": "either", "required": false,
            "default_values": [{"id": everyone, "type": "role"}]}),
        json!({"type": 5, "custom_id": "who", "required": false}),
    ];
    form.open(menus).await;
    for at in 0..3 {
        let field = &form.shown["form"]["fields"][at];
        assert!(field.get("default_values").is_none(), "{field}");
    }
    let nobody = Uuid::now_v7().to_string();
    let mut said = Vec::new();
    for (field, id) in [
        ("where", &staff),
        ("where", &nobody),
        ("role", &empty),
        ("role", &nobody),
        ("who", &nobody),
        ("either", &nobody),
    ] {
        let mut choices = json!({});
        choices[field] = json!([id]);
        let (status, answer) = form.submit(json!({"choices": choices})).await;
        assert_eq!(status, 400, "{field} {answer}");
        said.push(answer);
    }
    assert_eq!(said[0], said[1], "a hidden channel is like none");
    assert_eq!(said[2], said[3], "a role nobody has is like none");
    let back = form.filled(json!({})).await;
    assert_eq!(back["components"][0]["component"]["values"], json!([]));
}

#[tokio::test]
async fn a_channel_the_bot_does_not_see_is_told_apart() {
    let mut form = Form::ready(TestApp::start("form-bot-blind").await).await;
    let world = &form.stage.world;
    let app = &world.app;
    let staff = closed_channel(world).await;
    let allow = json!({"allow": Permissions::VIEW_CHANNEL.bits(), "deny": 0});
    let path = format!("/channels/{staff}/overwrites/member/{}", app.member.id);
    world.native(&app.admin.token, "PUT", &path, allow).await;
    form.open(vec![json!({"type": 8, "custom_id": "where"})])
        .await;
    let (status, said) = form.submit(json!({"choices": {"where": [staff]}})).await;
    assert_eq!(status, 400);
    assert!(said.to_string().contains("the bot cannot see"), "{said}");
}

#[tokio::test]
async fn an_app_that_knows_only_texts_is_told_to_update() {
    let required = json!({"type": 3, "custom_id": "x", "options": options(&["a"])});
    let ticked = json!({"type": 23, "custom_id": "y", "default": true});
    let form = form("form-old-app", vec![required, ticked]).await;
    let field = &form.shown["form"]["fields"][0];
    assert_eq!(field["placeholder"], "Update the app to answer this");
    let (status, said) = form.submit(json!({"fields": {"x": "a", "y": ""}})).await;
    assert_eq!(status, 400);
    assert!(said.to_string().contains("update the app"), "{said}");
}

#[tokio::test]
async fn a_text_between_the_fields_names_people_as_the_app_does() {
    let mut form = Form::ready(TestApp::start("form-text").await).await;
    let member = form.stage.world.member_number();
    let text = json!({"type": 10, "content": format!("Hello <@{member}> :tada:")});
    let input = json!({"type": 4, "custom_id": "a", "style": 1, "label": "A"});
    let row = json!({"type": 1, "components": [input]});
    let reply = form.send(json!([row, text])).await;
    assert!(reply.status.is_success(), "{}", reply.body);
    form.shown = read_frame_of_type(&mut form.client, "interaction.form").await;
    let texts = json!([{"at": 1, "text": "Hello @member \u{1f389}"}]);
    assert_eq!(form.shown["form"]["texts"], texts);
}

#[tokio::test]
async fn what_the_server_cannot_show_is_refused_and_the_bot_may_try_again() {
    let mut form = Form::ready(TestApp::start("form-refused").await).await;
    let colour = json!({"type": 28, "custom_id": "c"});
    let label = json!([{"type": 18, "label": "L", "component": colour}]);
    let reply = form.send(label).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["code"]),
        (400, &json!(50035))
    );
    form.open(vec![json!({"type": 23, "custom_id": "x"})]).await;
}
