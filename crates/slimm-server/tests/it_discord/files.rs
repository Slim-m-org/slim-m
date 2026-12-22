// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files, sent as a form with the message beside them.

use axum::body::Body;
use axum::http::Request;
use serde_json::json;

use super::description::judge;
use super::world::World;

fn form(payload: &str, files: &[(&str, &str, &str)]) -> String {
    let mut body = format!(
        "--b\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n{payload}\r\n"
    );
    for (field, name, text) in files {
        body += &format!(
            "--b\r\nContent-Disposition: form-data; name=\"{field}\"; filename=\"{name}\"\r\nContent-Type: text/plain\r\n\r\n{text}\r\n"
        );
    }
    body + "--b--\r\n"
}

#[tokio::test]
async fn a_file_alone_makes_a_message_and_can_be_fetched() {
    let world = World::start("files").await;
    let path = format!("/channels/{}/messages", world.general);
    let payload = json!({"attachments": [{"id": 0, "description": "the list"}]}).to_string();
    let request = Request::post(format!("/api/v10{path}"))
        .header("authorization", format!("Bot {}", world.bot))
        .header("host", "bots.example")
        .header("content-type", "multipart/form-data; boundary=b")
        .body(Body::from(form(
            &payload,
            &[("files[0]", "list.txt", "one two")],
        )));
    let reply = world.raw(request.unwrap()).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    judge("POST", &path, reply.status, &reply.body);
    let file = &reply.body["attachments"][0];
    assert_eq!(
        (&file["filename"], &file["size"]),
        (&json!("list.txt"), &json!(7))
    );

    let url = file["url"].as_str().unwrap();
    let local = url
        .split_once("bots.example")
        .expect("an address on this host")
        .1;
    let fetched = world
        .raw(Request::get(local).body(Body::empty()).unwrap())
        .await;
    assert_eq!(fetched.status, 200);
}
