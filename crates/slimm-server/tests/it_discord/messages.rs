// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages: sending, reading in pages, changing, deleting, reactions and pins.

use serde_json::{Value, json};

use super::world::{World, make_bot};

fn ids(page: &Value) -> Vec<String> {
    let all = page.as_array().unwrap().iter();
    all.map(|one| one["id"].as_str().unwrap().to_owned())
        .collect()
}

#[tokio::test]
async fn a_message_is_sent_read_changed_and_deleted() {
    let world = World::start("message").await;
    let sent = world
        .say(json!({"content": "hello", "nonce": "77", "enforce_nonce": true}))
        .await;
    assert_eq!(
        (&sent["nonce"], &sent["author"]["id"]),
        (&json!("77"), &json!(world.bot_id))
    );
    let path = format!(
        "/channels/{}/messages/{}",
        world.general,
        sent["id"].as_str().unwrap()
    );
    assert_eq!(world.get(&path).await["content"], "hello");
    let changed = world.ok("PATCH", &path, json!({"content": "bye"})).await;
    assert_eq!(changed["content"], "bye");
    assert!(changed["edited_timestamp"].is_string());
    world.ok("DELETE", &path, Value::Null).await;
    world.refused(("GET", &path), Value::Null, 404, 10008).await;
}

#[tokio::test]
async fn pages_before_after_and_around_come_newest_first() {
    let world = World::start("pages").await;
    let mut sent = Vec::new();
    for turn in 0..7 {
        let one = world.say(json!({"content": format!("{turn}")})).await;
        sent.push(one["id"].as_str().unwrap().to_owned());
    }
    let base = format!("/channels/{}/messages", world.general);
    let page = |from: &[&String]| from.iter().map(|id| (*id).clone()).collect::<Vec<_>>();
    let newest = ids(&world.get(&format!("{base}?limit=2")).await);
    assert_eq!(newest, page(&[&sent[6], &sent[5]]));
    let before = ids(&world
        .get(&format!("{base}?limit=2&before={}", sent[3]))
        .await);
    assert_eq!(before, page(&[&sent[2], &sent[1]]));
    let after = ids(&world
        .get(&format!("{base}?limit=2&after={}", sent[3]))
        .await);
    assert_eq!(after, page(&[&sent[5], &sent[4]]));
    let around = ids(&world
        .get(&format!("{base}?limit=3&around={}", sent[3]))
        .await);
    assert_eq!(around, page(&[&sent[4], &sent[3], &sent[2]]));
    let none = world.get(&format!("{base}?after={}", sent[6])).await;
    assert_eq!(none, json!([]));
    world
        .refused(
            ("GET", &format!("{base}?limit=101")),
            Value::Null,
            400,
            50035,
        )
        .await;
}

#[tokio::test]
async fn a_reply_names_what_it_answers() {
    let world = World::start("reply").await;
    let asked = world.person_says(&world.app.member.token, "anyone?").await;
    let asked = super::world::number(asked["id"].as_str().unwrap());
    let body = json!({"content": "me", "message_reference": {"message_id": asked}});
    let sent = world.say(body).await;
    assert_eq!(
        (&sent["type"], &sent["message_reference"]["message_id"]),
        (&json!(19), &json!(asked))
    );
    assert_eq!(sent["referenced_message"]["content"], "anyone?");
}

#[tokio::test]
async fn an_embed_or_buttons_alone_make_a_message() {
    let world = World::start("embed-only").await;
    let embed = json!({"title": "Score", "description": "3 : 1", "color": 0x33AA55,
        "fields": [{"name": "Round", "value": "2", "inline": true}],
        "image": {}, "thumbnail": {}, "footer": {}, "author": {}, "url": null});
    let sent = world.say(json!({"embeds": [embed]})).await;
    assert_eq!(sent["content"], "");
    let shown = &sent["embeds"][0];
    assert_eq!(
        (&shown["title"], &shown["color"]),
        (&json!("Score"), &json!(0x33AA55))
    );
    assert!(shown.get("image").is_none());

    let listed = format!("/channels/{}/messages?limit=1", world.general_uuid);
    let native = world.member_reads(&listed).await;
    let newest = native.as_array().unwrap().last().unwrap();
    assert_eq!(
        (&newest["content"], &newest["embeds"][0]["title"]),
        (&json!(""), &json!("Score"))
    );

    let row = json!({"type": 1, "components": [{"type": 2, "style": 1, "label": "Go", "custom_id": "go"}]});
    let sent = world.say(json!({"components": [row]})).await;
    assert_eq!(sent["components"][0]["components"][0]["custom_id"], "go");
}

#[tokio::test]
async fn an_edit_may_leave_only_the_embed() {
    let world = World::start("edit-embed").await;
    let sent = world
        .say(json!({"content": "loading", "embeds": [{"title": "a"}]}))
        .await;
    let path = format!(
        "/channels/{}/messages/{}",
        world.general,
        sent["id"].as_str().unwrap()
    );
    let changed = world
        .ok(
            "PATCH",
            &path,
            json!({"content": "", "embeds": [{"title": "b"}]}),
        )
        .await;
    assert_eq!(
        (&changed["content"], &changed["embeds"][0]["title"]),
        (&json!(""), &json!("b"))
    );
    let kept = world.ok("PATCH", &path, json!({"content": "text"})).await;
    assert_eq!(
        kept["embeds"][0]["title"], "b",
        "what an edit does not name stays"
    );
}

#[tokio::test]
async fn many_messages_go_at_once() {
    let world = World::start("bulk").await;
    let mut sent = Vec::new();
    for turn in 0..4 {
        sent.push(world.say(json!({"content": format!("{turn}")})).await["id"].clone());
    }
    let path = format!("/channels/{}/messages/bulk-delete", world.general);
    world
        .ok("POST", &path, json!({"messages": &sent[..3]}))
        .await;
    let left = world
        .get(&format!("/channels/{}/messages", world.general))
        .await;
    assert_eq!(ids(&left), [sent[3].as_str().unwrap()]);
    world
        .refused(("POST", &path), json!({"messages": []}), 400, 50016)
        .await;
}

#[tokio::test]
async fn messages_older_than_two_weeks_do_not_go_in_bulk() {
    let world = World::start("bulk-old").await;
    let path = format!("/channels/{}/messages/bulk-delete", world.general);
    let from = |days: i64| {
        let at = super::world::now_ms() - days * 24 * 60 * 60 * 1000 - 60_000;
        // Discord counts from the start of 2015.
        let low = (at - 1_420_070_400_000) << 22;
        json!({"messages": [low.to_string(), (low + 1).to_string()]})
    };
    world.refused(("POST", &path), from(14), 400, 50034).await;
    world.ok("POST", &path, from(13)).await;
}

#[tokio::test]
async fn reactions_are_added_listed_and_taken_back() {
    let world = World::start("reactions").await;
    let sent = world.say(json!({"content": "vote"})).await;
    let path = format!(
        "/channels/{}/messages/{}",
        world.general,
        sent["id"].as_str().unwrap()
    );
    let yes = "%E2%9C%85";
    world
        .ok("PUT", &format!("{path}/reactions/{yes}/@me"), Value::Null)
        .await;
    let who = world.get(&format!("{path}/reactions/{yes}")).await;
    assert_eq!(who[0]["id"], world.bot_id);
    let shown = world.get(&path).await;
    assert_eq!(
        (
            &shown["reactions"][0]["me"],
            &shown["reactions"][0]["count"]
        ),
        (&json!(true), &json!(1))
    );
    world
        .ok(
            "DELETE",
            &format!("{path}/reactions/{yes}/@me"),
            Value::Null,
        )
        .await;
    assert!(world.get(&path).await.get("reactions").is_none());
}

#[tokio::test]
async fn pins_and_typing_work_under_both_addresses() {
    let world = World::start("pins").await;
    let sent = world.say(json!({"content": "rules"})).await;
    let id = sent["id"].as_str().unwrap();
    let base = format!("/channels/{}", world.general);
    let typing = format!("{base}/typing");
    let typed = world.call("POST", &typing, Value::Null).await;
    assert_eq!(typed.status, 204);
    assert_eq!(typed.headers["content-type"], "text/html; charset=utf-8");
    world
        .ok("PUT", &format!("{base}/pins/{id}"), Value::Null)
        .await;
    assert_eq!(ids(&world.get(&format!("{base}/pins")).await), [id]);
    world
        .ok("DELETE", &format!("{base}/messages/pins/{id}"), Value::Null)
        .await;
    world
        .ok("PUT", &format!("{base}/messages/pins/{id}"), Value::Null)
        .await;
    let pins = world.get(&format!("{base}/messages/pins")).await;
    assert_eq!(pins["items"][0]["message"]["id"], id);
}

#[tokio::test]
async fn nobody_changes_what_another_said() {
    let world = World::start("others").await;
    let (other, _) = make_bot(&world.app, "second", super::world::PLAIN).await;
    let sent = world.say(json!({"content": "mine"})).await;
    let path = format!(
        "/channels/{}/messages/{}",
        world.general,
        sent["id"].as_str().unwrap()
    );
    let reply = world
        .call_as(&other, "PATCH", &path, json!({"content": "theirs"}))
        .await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["code"]),
        (403, &json!(50005))
    );
}

#[tokio::test]
async fn invisible_text_arranges_a_card_instead_of_being_refused() {
    let world = World::start("blank-field").await;
    let fields = json!([{"name": "\u{200b}", "value": "shown"}, {"name": "head", "value": "\u{200b}\u{200b}"}]);
    let embed = json!({"title": "two\nlines \u{1F9D1}\u{200D}\u{1F4BB}", "fields": fields});
    let sent = world.say(json!({"embeds": [embed]})).await;
    assert_eq!(
        (
            &sent["embeds"][0]["type"],
            &sent["embeds"][0]["fields"][0]["name"]
        ),
        (&json!("rich"), &json!("\u{200b}"))
    );
    let native = world
        .member_reads(&format!("/channels/{}/messages", world.general_uuid))
        .await;
    assert_eq!(
        native[0]["embeds"][0]["title"],
        "two lines \u{1F9D1}\u{200D}\u{1F4BB}"
    );
}

/// Libraries page by numbers made from a time, and by zero for the beginning.
#[tokio::test]
async fn paging_by_a_moment_leaves_out_no_message() {
    let world = World::start("messages-moment").await;
    let base = format!("/channels/{}/messages", world.general);
    let mut times = Vec::new();
    for turn in 0..7 {
        times.push(super::world::now_ms());
        world.say(json!({"content": format!("{turn}")})).await;
        tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    }
    let moment = |ms: i64| (ms as u64 - slimm_discord::ids::EPOCH_MS) << 22;
    let read = async |query: String| -> Vec<String> {
        let page = world.get(&format!("{base}?limit=100&{query}")).await;
        let texts = page.as_array().unwrap().iter();
        texts
            .map(|one| one["content"].as_str().unwrap().to_owned())
            .collect()
    };
    assert_eq!(read("after=0".into()).await.len(), 7);
    assert_eq!(
        read(format!("after={}", moment(times[0] - 5000)))
            .await
            .len(),
        7
    );
    let later = moment(times[6] + 60_000);
    assert_eq!(read(format!("after={later}")).await.len(), 0);
    assert_eq!(read(format!("before={later}")).await.len(), 7);
    for (at, time) in times.iter().enumerate() {
        assert_eq!(read(format!("after={}", moment(*time))).await.len(), 7 - at);
        assert_eq!(read(format!("before={}", moment(*time))).await.len(), at);
    }
}
