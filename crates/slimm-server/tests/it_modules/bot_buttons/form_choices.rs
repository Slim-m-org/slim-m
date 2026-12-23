// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Choices and files in a native bot's form.
//! See docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.

use super::*;

struct Open {
    w: World,
    bot: Client,
    alice: Client,
    press: String,
}

impl Open {
    async fn with(fields: Value) -> Self {
        let w = world().await;
        let sent = posted(&w).await;
        let addr = serve(w.state.clone()).await;
        let bot = connect(&w, addr, &w.bot.1).await;
        let alice = connect(&w, addr, &w.alice.1).await;
        let (_, _, press) = press(&w, &w.alice.1, &sent, "hit").await;
        let open = Self {
            w,
            bot,
            alice,
            press,
        };
        let form = json!({"custom_id": "set", "title": "Settings", "fields": fields});
        let (status, said) = open.call("form", &open.w.bot.1, form).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{said}");
        open
    }

    async fn call(&self, verb: &str, token: &str, body: Value) -> (StatusCode, Value) {
        let path = format!(
            "/channels/{}/interactions/{}/{verb}",
            self.w.channel, self.press
        );
        call(&self.w, "POST", &path, token, Some(body)).await
    }

    async fn submit(&self, fields: Value, choices: Value) -> (StatusCode, Value) {
        let body = json!({"id": Uuid::now_v7(), "fields": fields, "choices": choices});
        self.call("submit", &self.w.alice.1, body).await
    }

    async fn heard(&mut self) -> Value {
        loop {
            let frame = frame_of_kind(&mut self.bot, "interaction.created").await;
            let frame = frame.expect("the bot hears the submission");
            if frame["kind"] == "form_submit" {
                return frame;
            }
        }
    }
}

#[tokio::test]
async fn the_app_is_shown_the_fields_and_the_bot_hears_what_was_chosen() {
    let mut open = Open::with(json!([
        {"custom_id": "why", "label": "Why", "required": false},
        {"custom_id": "day", "label": "Day", "kind": "select", "description": "Which one",
            "placeholder": "Pick a day", "max_values": 2, "options": [
                {"label": "Monday", "value": "mon", "default": true},
                {"label": "Tuesday", "value": "tue", "description": "second"}]},
        {"custom_id": "who", "label": "Who", "kind": "people", "required": false},
        {"custom_id": "loud", "label": "Loud", "kind": "checkbox"},
    ]))
    .await;
    let shown = frame_of_kind(&mut open.alice, "interaction.form")
        .await
        .unwrap();
    let day = &shown["form"]["fields"][1];
    assert_eq!(
        (&day["kind"], &day["prompt"]),
        (&json!("select"), &json!("Pick a day"))
    );
    assert_eq!(
        (&day["min_values"], &day["max_values"]),
        (&json!(1), &json!(2))
    );
    assert_eq!(day["placeholder"], "Update the app to answer this");

    let bob = open.w.bob.0.to_string();
    let choices = json!({"day": ["tue", "mon"], "who": [bob], "loud": ["true"]});
    let (status, said) = open.submit(json!({"why": "so"}), choices.clone()).await;
    assert_eq!(status, StatusCode::OK, "{said}");
    let heard = open.heard().await;
    assert_eq!(
        (&heard["fields"], &heard["choices"]),
        (&json!({"why": "so"}), &choices)
    );
    assert!(heard.get("attachments").is_none(), "{heard}");
}

#[tokio::test]
async fn a_choice_that_was_not_offered_is_refused_and_the_form_stays_open() {
    let fields = json!([{"custom_id": "day", "label": "Day", "kind": "radio", "options": [
        {"label": "Monday", "value": "mon"}, {"label": "Tuesday", "value": "tue"}]}]);
    let open = Open::with(fields).await;
    for (why, choices) in [
        ("nothing", json!({})),
        ("not offered", json!({"day": ["fri"]})),
        ("two of one", json!({"day": ["mon", "tue"]})),
        ("no such field", json!({"day": ["mon"], "night": ["x"]})),
    ] {
        let (status, _) = open.submit(json!({}), choices).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{why}");
    }
    let (status, _) = open.submit(json!({}), json!({"day": ["mon"]})).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn a_native_bot_fetches_a_file_with_its_token() {
    let fields = json!([{"custom_id": "proof", "label": "Proof", "kind": "files"}]);
    let mut open = Open::with(fields).await;
    let upload = Request::post("/attachments?filename=note.txt")
        .header("authorization", format!("Bearer {}", open.w.alice.1))
        .body(Body::from("my proof"));
    let router = http::router(open.w.state.clone());
    let answer = router.oneshot(upload.unwrap()).await.unwrap();
    let bytes = axum::body::to_bytes(answer.into_body(), 1 << 16)
        .await
        .unwrap();
    let file: Value = serde_json::from_slice(&bytes).unwrap();
    let id = file["id"].as_str().unwrap().to_owned();
    let path = format!("/attachments/{id}");
    let (before, _) = call(&open.w, "GET", &path, &open.w.bot.1, None).await;
    assert_eq!(before, StatusCode::NOT_FOUND);
    let (status, said) = open.submit(json!({}), json!({"proof": [id]})).await;
    assert_eq!(status, StatusCode::OK, "{said}");
    let heard = open.heard().await;
    assert_eq!(heard["choices"]["proof"], json!([id]));
    assert_eq!(heard["attachments"][0]["filename"], "note.txt");
    assert_eq!(heard["attachments"][0]["id"], id);
    for (token, expected) in [
        (&open.w.bot.1, StatusCode::OK),
        (&open.w.other_bot.1, StatusCode::NOT_FOUND),
        (&open.w.bob.1, StatusCode::NOT_FOUND),
    ] {
        assert_eq!(call(&open.w, "GET", &path, token, None).await.0, expected);
    }
}
