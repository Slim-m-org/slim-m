// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whom a mention in a copied message means, wherever the message is read.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{self, Options};
use slimm_server::hub::Event;
use slimm_server::ids::{MessageId, UserId};
use tokio::sync::broadcast::Receiver;
use uuid::Uuid;

use super::api::{ask, owner};
use super::claims::{link_only, links, until};
use super::erase::erased;
use super::world::Side;

/// Two people of the made-up server with one name between them.
const TWINS: (u64, u64) = (6, 76);
const NAME: &str = "\u{1d1b}\u{26a}\u{274}\u{28f} \u{1d04}\u{1d00}\u{1d18}s";

async fn side(prefix: &str) -> Side {
    let spec = Spec {
        messages: 600,
        people: 80,
        ..Spec::default()
    };
    let side = Side::new(prefix, spec).await;
    side.with_keeper().await;
    side
}

async fn read(side: &Side, token: &str, path: &str) -> Value {
    let (status, shown) = ask(side, token, ("GET", path), Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{path}: {shown}");
    shown
}

/// Every mention that `part` says something about: how it reads, and whose it is.
fn meant(part: &Value, text: &Value) -> Vec<(String, Uuid)> {
    let units: Vec<u16> = text.as_str().unwrap().encode_utf16().collect();
    let all = part["copied_mentions"].as_array().cloned();
    all.unwrap_or_default()
        .iter()
        .map(|one| {
            let words = one["text"].as_str().unwrap();
            let start = one["start"].as_u64().unwrap() as usize;
            let there = &units[start..start + words.encode_utf16().count()];
            assert_eq!(String::from_utf16(there).unwrap(), words);
            let whose = one["user_id"].as_str().unwrap().parse().unwrap();
            (words.to_owned(), whose)
        })
        .collect()
}

fn in_text(message: &Value) -> Vec<(String, Uuid)> {
    meant(message, &message["content"])
}

fn found(list: &Value, id: Uuid) -> Value {
    let mut all = list.as_array().unwrap().iter();
    let id = id.to_string();
    let one = all.find(|m| m["id"] == *id || m["parent_message_id"] == *id);
    one.expect("the message is in the list").clone()
}

struct Said {
    side: Side,
    token: String,
    /// The channel and the message here.
    at: Uuid,
    message: Uuid,
    who: (Uuid, Uuid),
}

/// A copied message that mentions both twins, and types their name as well.
async fn said(prefix: &str, more: impl FnOnce(&Side, u64, u64)) -> Said {
    let side = side(prefix).await;
    let world = side.fake.world();
    let at = world.channels[7].id;
    let (one, other) = (world.people.id(TWINS.0), world.people.id(TWINS.1));
    let text = format!("askwhom \u{1f600} <@{one}> or <@!{other}>, not \\@{NAME}");
    let number = side.fake.say(at, 4, &text);
    more(&side, at, number);
    side.copy(Options::default()).await;
    let token = owner(&side).await;
    let id = async |kind, number| side.id(kind, number).await;
    Said {
        at: id(Kind::Channel, at).await,
        message: id(Kind::Message, number).await,
        who: (id(Kind::User, one).await, id(Kind::User, other).await),
        token,
        side,
    }
}

impl Said {
    async fn read(&self) -> Value {
        let path = format!("/channels/{}/messages/{}", self.at, self.message);
        read(&self.side, &self.token, &path).await
    }

    async fn read_one(&self, id: &Value) -> Value {
        let path = format!("/channels/{}/messages/{}", self.at, id.as_str().unwrap());
        read(&self.side, &self.token, &path).await
    }

    /// The answer to a forward of `message`, made here.
    async fn pass_on(&self, message: Uuid) -> Value {
        let send = json!({ "id": Uuid::now_v7(), "content": "look", "forwarded_from_id": message });
        let path = format!("/channels/{}/messages", self.at);
        let (status, sent) = ask(&self.side, &self.token, ("POST", &path), send).await;
        assert_eq!(status, StatusCode::OK, "{sent}");
        sent
    }

    fn both(&self) -> Vec<(String, Uuid)> {
        [self.who.0, self.who.1]
            .map(|who| (format!("\\@{NAME}"), who))
            .into()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_says_whom_it_means_wherever_it_is_read() {
    let said = said("import-meant", |side, at, message| {
        side.fake.pin(at, message);
        side.fake.open_thread(at, Some(message), "aside");
    })
    .await;
    let (side, token, at) = (&said.side, &said.token, said.at);
    let one = said.read().await;
    assert_eq!(
        one["content"],
        format!("askwhom \u{1f600} \\@{NAME} or \\@{NAME}, not \\@{NAME}")
    );
    assert_eq!(in_text(&one), said.both());
    assert_eq!(one["mentions_me"], false);

    let listed = read(side, token, &format!("/channels/{at}/messages?limit=100")).await;
    assert_eq!(in_text(&found(&listed, said.message)), said.both());
    for path in [
        format!("/channels/{at}/messages/search?q=askwhom"),
        "/search/messages?q=askwhom".to_owned(),
    ] {
        let hits = read(side, token, &path).await;
        assert_eq!(in_text(&found(&hits, said.message)), said.both(), "{path}");
    }
    let pins = read(side, token, &format!("/channels/{at}/pins")).await;
    let pin = &pins.as_array().unwrap()[0];
    assert_eq!(in_text(pin), said.both(), "{pins}");
    let scopes =
        json!({ "scopes": [{ "channel_id": at, "after_seq": one["seq"].as_i64().unwrap() - 1 }] });
    let (_, synced) = ask(side, token, ("POST", "/sync"), scopes).await;
    let synced = &synced["scopes"][0]["messages"];
    assert_eq!(in_text(&found(synced, said.message)), said.both());

    let threads = read(side, token, &format!("/channels/{at}/threads")).await;
    let thread = found(&threads, said.message);
    assert_eq!(meant(&thread, &thread["parent_content"]), said.both());
    let path = format!("/channels/{}/thread-parent", thread["id"].as_str().unwrap());
    let parent = read(side, token, &path).await;
    assert_eq!(meant(&parent, &parent["parent_content"]), said.both());

    // It calls nobody, now as before.
    let called = "SELECT COUNT(*) FROM message_mentions";
    assert_eq!(side.count(called).await, 0);
}

/// [`said`] with a forward of it and a card, each of which names one of the twins.
async fn said_in_parts(prefix: &str) -> (Said, u64, u64) {
    let numbers = std::cell::Cell::new((0, 0));
    let said = said(prefix, |side, at, message| {
        let one = side.fake.world().people.id(TWINS.0);
        let forward = side.fake.forward((at, 4), (at, message), &format!("so <@{one}>"));
        let card = side.fake.say(at, 4, "");
        let fields = json!([{ "name": "a", "value": "b" }, { "name": NAME, "value": format!("<@{one}>") }]);
        let embed = json!({ "type": "rich", "title": NAME, "description": format!("by <@{one}>"), "fields": fields });
        side.fake.change(card, json!({ "embeds": [{ "type": "rich", "title": "t" }, embed] }));
        numbers.set((forward, card));
    })
    .await;
    let (forward, card) = numbers.get();
    (said, forward, card)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_forward_and_a_card_say_whom_they_mean() {
    let (said, forward, card) = said_in_parts("import-meant-parts").await;
    let (side, token, at) = (&said.side, &said.token, said.at);
    let one = vec![(format!("\\@{NAME}"), said.who.0)];
    let path = async |number| {
        let id = side.id(Kind::Message, number).await;
        format!("/channels/{at}/messages/{id}")
    };

    let shown = read(side, token, &path(forward).await).await;
    let part = &shown["forwarded"];
    assert_eq!(meant(part, &part["content"]), one, "{shown}");

    let shown = read(side, token, &path(card).await).await;
    let embed = &shown["embeds"][1];
    assert_eq!(meant(embed, &embed["description"]), one, "{shown}");
    let field = &embed["fields"][1];
    assert_eq!(meant(field, &field["value"]), one, "{shown}");
    assert!(embed["fields"][0].get("copied_mentions").is_none());

    // Passed on here, by the answer to the sender and by whoever reads it later.
    let sent = said.pass_on(said.message).await;
    let later = said.read_one(&sent["id"]).await;
    for shown in [&sent, &later] {
        let part = &shown["forwarded"];
        assert_eq!(meant(part, &part["content"]), said.both(), "{shown}");
        assert_eq!(in_text(shown), []);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_mention_follows_whoever_the_person_is_now() {
    let said = said("import-meant-claim", |_, _, _| {}).await;
    let (side, store) = (&said.side, &said.side.state.store);
    let discord = side.fake.world().people.id(TWINS.0) as i64;
    let robin = store.create_user("robin", NAME).await.unwrap().id;
    let robins = store.open_session(robin, "cli").await.unwrap().access_token;
    let path = format!("/channels/{}/messages/{}", said.at, said.message);
    let words = format!("\\@{NAME}");
    let now = |who: Uuid| vec![(words.clone(), who), (words.clone(), said.who.1)];

    links(side, robin, discord).await;
    let shown = read(side, &robins, &path).await;
    assert_eq!(in_text(&shown), now(robin.0));
    assert_eq!(shown["mentions_me"], false);
    assert_eq!(side.count("SELECT COUNT(*) FROM message_mentions").await, 0);

    // Taken back, and with nobody behind it after that.
    assert!(store.unlink_account(robin, "discord").await.unwrap());
    assert_eq!(in_text(&said.read().await), now(said.who.0));
    let path = format!("/users?ids={}", said.who.0);
    let profile = read(side, &said.token, &path).await;
    assert_eq!(profile[0]["display_name"], NAME, "{profile}");
    links(side, robin, discord).await;
    assert_eq!(in_text(&said.read().await), now(robin.0));
    store.delete_account(robin).await.unwrap();
    assert_eq!(in_text(&said.read().await), now(said.who.0)[1..]);

    // Somebody who asked for it is named no more, and means nobody.
    erased(side, UserId(said.who.1)).await;
    until(async || in_text(&said.read().await).is_empty()).await;
    let shown = said.read().await;
    assert!(
        shown["content"]
            .as_str()
            .unwrap()
            .contains("\\@Deleted user")
    );
    side.copy(Options::default()).await;
    import::sweep(&side.state).await.unwrap();
    assert_eq!(in_text(&said.read().await), []);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_mention_of_a_member_is_theirs_under_another_username_too() {
    let side = side("import-meant-member").await;
    let world = side.fake.world();
    let (at, one) = (world.channels[7].id, world.people.id(TWINS.0));
    let robin = side
        .state
        .store
        .create_user("robin", "Robin")
        .await
        .unwrap()
        .id;
    links(&side, robin, one as i64).await;
    let number = side.fake.say(at, 4, &format!("ask <@{one}>s"));
    side.copy(Options::default()).await;
    let renamed = sqlx::query("UPDATE users SET username = 'wren' WHERE id = ?").bind(robin);
    renamed.execute(&side.pool).await.unwrap();
    let token = owner(&side).await;
    let (at, id) = (
        side.id(Kind::Channel, at).await,
        side.id(Kind::Message, number).await,
    );
    let shown = read(&side, &token, &format!("/channels/{at}/messages/{id}")).await;
    assert_eq!(shown["content"], "ask @robins");
    assert_eq!(in_text(&shown), [("@robin".to_owned(), robin.0)]);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_somebody_wrote_here_means_nobody() {
    let said = said("import-meant-edited", |_, _, _| {}).await;
    let (side, id) = (&said.side, MessageId(said.message));
    let written = format!("askwhom \\@{NAME}");
    let edited = side
        .state
        .store
        .edit_message(id, &written, side.admin)
        .await;
    edited.unwrap();
    assert_eq!(in_text(&said.read().await), []);

    // Written anew on Discord, it means whom it says there.
    let other = side.fake.world().people.id(TWINS.1);
    let another = side
        .fake
        .say(side.fake.world().channels[7].id, 4, "nobody yet");
    side.copy(Options::default()).await;
    let changed = json!({ "content": format!("now <@{other}>") });
    side.fake.rewrite(another, changed);
    let all = Options {
        check: import::Check::Full,
        ..Options::default()
    };
    side.copy(all).await;
    let id = side.id(Kind::Message, another).await;
    let path = format!("/channels/{}/messages/{id}", said.at);
    let shown = read(side, &said.token, &path).await;
    let whom = [(format!("\\@{NAME}"), said.who.1)];
    assert_eq!(in_text(&shown), whom);

    // An app that was away hears of the new text by an op.
    let scopes = json!({ "scopes": [{ "channel_id": said.at, "after_seq": shown["seq"], "after_op_seq": 0 }] });
    let (_, synced) = ask(side, &said.token, ("POST", "/sync"), scopes).await;
    let ops = synced["scopes"][0]["ops"].as_array().unwrap();
    let mut told = ops
        .iter()
        .rev()
        .filter(|op| op["message_id"] == id.to_string());
    let op = told.find(|op| op["content"].is_string()).unwrap();
    assert_eq!(in_text(op), whom, "{synced}");
}

#[tokio::test(flavor = "multi_thread")]
async fn while_names_are_hidden_no_text_says_whose_it_is() {
    let (said, forward, card) = said_in_parts("import-meant-hidden").await;
    let side = &said.side;
    let mut ids = vec![json!(said.message.to_string())];
    for number in [forward, card] {
        ids.push(json!(side.id(Kind::Message, number).await.to_string()));
    }
    ids.push(said.pass_on(said.message).await["id"].clone());
    let whose = async || {
        let mut all = Vec::new();
        for id in &ids {
            let shown = said.read_one(id).await;
            let (part, embed) = (&shown["forwarded"], &shown["embeds"][1]);
            all.extend(in_text(&shown));
            for (part, text) in [
                (part, &part["content"]),
                (embed, &embed["description"]),
                (&embed["fields"][1], &embed["fields"][1]["value"]),
            ] {
                if text.is_string() {
                    all.extend(meant(part, text));
                }
            }
        }
        all.into_iter().map(|(_, whose)| whose).collect::<Vec<_>>()
    };
    let (one, other) = said.who;
    let shown = [one, other, one, one, one, one, other];
    assert_eq!(whose().await, shown);
    side.imports().show_names(&side.state, false).await.unwrap();
    assert!(whose().await.is_empty());

    // A member who said who they are is shown as one, and nobody else is.
    let store = &side.state.store;
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    let discord = side.fake.world().people.id(TWINS.0) as i64;
    links(side, robin, discord).await;
    assert_eq!(whose().await, [robin.0; 5]);
    // Taken back, the account that stood for them has no name again.
    assert!(store.unlink_account(robin, "discord").await.unwrap());
    assert!(whose().await.is_empty());
    side.imports().show_names(&side.state, true).await.unwrap();
    assert_eq!(whose().await, shown);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_forward_keeps_what_stands_below_the_words() {
    let numbers = std::cell::Cell::new((0, 0));
    let said = said("import-meant-below", |side, at, _| {
        let one = side.fake.world().people.id(TWINS.0);
        let last = side.fake.say(at, 4, &format!("ask <@{one}>"));
        let inside = side.fake.say(at, 4, &format!("ask <@{one}> now"));
        numbers.set((last, inside));
    })
    .await;
    let side = &said.side;
    let whom = [(format!("\\@{NAME}"), said.who.0)];
    let (last, inside) = numbers.get();
    for number in [last, inside] {
        let id = side.id(Kind::Message, number).await;
        let line = "_a.png could not be copied from Discord_";
        let before = said.pass_on(id).await;
        let kept = json!({ "names": { "0": "a.png" }, "line": line }).to_string();
        for (sql, text) in [
            (
                "UPDATE imported_message_extras SET body = json_set(body, '$.lost_files', json(?)) WHERE message_id = ?",
                &kept,
            ),
            (
                "UPDATE messages SET content = content || char(10) || ? WHERE id = ?",
                &line.to_owned(),
            ),
        ] {
            let done = sqlx::query(sql).bind(text).bind(id).execute(&side.pool);
            assert_eq!(done.await.unwrap().rows_affected(), 1);
        }
        let after = said.pass_on(id).await;
        let text = after["forwarded"]["content"].as_str().unwrap();
        assert!(text.ends_with(line), "{text}");
        for sent in [&before, &after] {
            let part = said.read_one(&sent["id"]).await["forwarded"].take();
            assert_eq!(meant(&part, &part["content"]), whom, "{part}");
        }
    }

    // A poll is written out below the words as well.
    let id = side.id(Kind::Message, inside).await;
    for sql in [
        "INSERT INTO polls (message_id, channel_id, question, created_at) SELECT id, channel_id, 'when', 1 FROM messages WHERE id = ?",
        "INSERT INTO poll_options (message_id, position, label) SELECT id, 0, 'today' FROM messages WHERE id = ?",
    ] {
        sqlx::query(sql).bind(id).execute(&side.pool).await.unwrap();
    }
    let part = said.pass_on(id).await["forwarded"].take();
    assert!(part["content"].as_str().unwrap().contains("today"));
    assert_eq!(meant(&part, &part["content"]), whom, "{part}");
}

/// Waits until open apps are told to read the names of copied people again.
async fn told(events: &mut Receiver<Event>) {
    let wait =
        async { while !matches!(events.recv().await.unwrap(), Event::ImportedPeopleChanged) {} };
    let heard = tokio::time::timeout(Duration::from_secs(8), wait).await;
    heard.expect("nobody was told");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_claim_that_moves_no_message_is_told() {
    let side = side("import-meant-silent").await;
    side.copy(Options::default()).await;
    let person = side.fake.world().people.id(TWINS.0);
    // Somebody who is mentioned and wrote nothing.
    for sql in [
        "UPDATE messages SET author_id = NULL WHERE author_id = ?",
        "UPDATE polls SET created_by = NULL WHERE created_by = ?",
        "UPDATE message_forwards SET origin_author_id = NULL WHERE origin_author_id = ?",
    ] {
        let account = side.id(Kind::User, person).await;
        let done = sqlx::query(sql).bind(account).execute(&side.pool);
        done.await.unwrap();
    }
    let robin = side.state.store.create_user("robin", "Robin").await;
    let mut events = side.state.hub.subscribe();
    links(&side, robin.unwrap().id, person as i64).await;
    told(&mut events).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_link_that_is_taken_back_is_told() {
    let side = side("import-meant-unlinked").await;
    side.copy(Options::default()).await;
    let store = &side.state.store;
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    let robins = store.open_session(robin, "cli").await.unwrap().access_token;
    link_only(&side, robin, side.fake.world().people.id(TWINS.0) as i64).await;
    let mut events = side.state.hub.subscribe();
    let unlink = ("DELETE", "/me/links/discord");
    let (status, said) = ask(&side, &robins, unlink, Value::Null).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{said}");
    told(&mut events).await;
}
