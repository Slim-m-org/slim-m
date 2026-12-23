// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Forms with more than text fields, answered by an app that can draw them and
//! refused where it cannot.

use serde_json::{Value, json};
use uuid::Uuid;

use super::interactions::{Stage, button, stage};
use super::support::app::call;
use super::support::ws::read_frame_of_type;

fn label(name: &str, component: Value) -> Value {
    json!({"type": 18, "label": name, "description": "Say it", "component": component})
}

fn modal() -> Value {
    json!({"custom_id": "form", "title": "Report", "components": [
        {"type": 10, "content": "Be kind."},
        label("What", json!({"type": 4, "custom_id": "what", "style": 1})),
        label("Which", json!({"type": 3, "custom_id": "which", "min_values": 1, "max_values": 2,
            "options": [{"label": "One", "value": "1"}, {"label": "Two", "value": "2"},
                        {"label": "Three", "value": "3"}]})),
        label("Who", json!({"type": 5, "custom_id": "who"}))]})
}

/// Presses a button from an app that says it draws such forms, or does not.
async fn press(stage: &mut Stage, rich: bool) -> Value {
    let shown = stage
        .world
        .say(json!({"content": "x", "components": [button("open")]}))
        .await;
    let path = format!("/channels/{}/messages?limit=1", stage.world.general_uuid);
    let id = stage.world.member_reads(&path).await[0]["id"].clone();
    assert!(shown["id"].is_string());
    let path = format!(
        "/channels/{}/messages/{}/interactions",
        stage.world.general_uuid,
        id.as_str().unwrap()
    );
    let body = json!({"id": Uuid::now_v7(), "custom_id": "open", "rich_forms": rich});
    let member = stage.world.app.member.token.clone();
    stage.world.native(&member, "POST", &path, body).await;
    stage.interaction().await
}

#[tokio::test]
async fn every_kind_of_field_comes_back_as_it_was_answered() {
    let mut stage = stage("form-kinds", json!({"name": "x", "description": "x"})).await;
    let mut client = stage.client().await;
    let press = press(&mut stage, true).await;
    let reply = stage
        .answer(&press, json!({"type": 9, "data": modal()}))
        .await;
    assert!(reply.status.is_success(), "{}", reply.body);
    let opened = read_frame_of_type(&mut client, "interaction.form").await;
    let kinds: Vec<_> = opened["form"]["fields"]
        .as_array()
        .unwrap_or_else(|| panic!("{opened}"))
        .iter()
        .map(|one| one["kind"].as_str().unwrap_or("text").to_owned())
        .collect();
    assert_eq!(kinds, ["note", "text", "select", "person"]);
    let member = stage.world.app.member.id.to_string();
    let submit = format!(
        "/channels/{}/interactions/{}/submit",
        stage.world.general_uuid,
        opened["interaction_id"].as_str().unwrap()
    );
    let token = stage.world.app.member.token.clone();
    let answers = |which: Value| {
        json!({"id": Uuid::now_v7(), "fields": {"what": "broken"},
               "choices": {"which": which, "who": [member]}})
    };
    for wrong in [json!(["4"]), json!([]), json!(["1", "2", "3"])] {
        let router = &stage.world.app.router;
        let body = Some(answers(wrong));
        let (status, said) = call(router, "POST", &submit, Some(&token), body).await;
        assert_eq!(status, 400, "{said}");
    }
    let body = answers(json!(["1", "3"]));
    stage.world.native(&token, "POST", &submit, body).await;
    let back = stage.interaction().await;
    let parts = &back["data"]["components"];
    let of = |id: &str| {
        let all = parts.as_array().unwrap().iter();
        let mut inner = all.map(|one| &one["component"]);
        inner
            .find(|one| one["custom_id"] == id)
            .unwrap_or_else(|| panic!("{id} in {parts}"))
            .clone()
    };
    assert_eq!(of("what")["value"], "broken");
    assert_eq!(of("which")["values"], json!(["1", "3"]));
    let number = stage.world.member_number();
    assert_eq!(of("who")["values"], json!([number]));
    let resolved = &back["data"]["resolved"]["users"][&number];
    assert_eq!(resolved["username"], "member", "{back}");
}

#[tokio::test]
async fn an_app_that_cannot_draw_the_form_is_not_sent_it() {
    let mut stage = stage("form-old", json!({"name": "x", "description": "x"})).await;
    let press = press(&mut stage, false).await;
    let reply = stage
        .answer(&press, json!({"type": 9, "data": modal()}))
        .await;
    assert!(reply.status.is_client_error(), "{}", reply.body);
    let said = json!({"type": 4, "data": {"content": "Please update", "flags": 64}});
    let reply = stage.answer(&press, said).await;
    assert_eq!(reply.status, 200, "the bot can still say why");
}
