// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The name of somebody who was removed, where others had mentioned them.

use std::time::Duration;

use serde_json::json;
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::ids::{ChannelId, MessageId, UserId};

use super::erase::erased;
use super::world::Side;

/// Whom the made-up topics name, and what they are called.
const WHO: u64 = 3;
const NAME: &str = "Person 3";

async fn side(prefix: &str) -> Side {
    let spec = Spec {
        messages: 600,
        people: 20,
        ..Spec::default()
    };
    let side = Side::new(prefix, spec).await;
    side.with_keeper().await;
    side
}

async fn text(side: &Side, sql: &'static str, message: u64) -> String {
    let id = side.id(Kind::Message, message).await;
    let text = sqlx::query_scalar(sql).bind(id);
    text.fetch_one(&side.pool).await.unwrap()
}

const CONTENT: &str = "SELECT content FROM messages WHERE id = ?";

/// How many pieces of a message a search for the name finds.
async fn is_found(side: &Side, message: u64) -> i64 {
    let id = side.id(Kind::Message, message).await;
    let sql = "SELECT (SELECT COUNT(*) FROM messages_fts f JOIN messages m ON m.fts_rowid = f.rowid
                        WHERE m.id = ?1 AND messages_fts MATCH ?2)
                    + (SELECT COUNT(*) FROM message_extra_fts f JOIN message_extra_text t ON t.id = f.rowid
                        WHERE t.message_id = ?1 AND message_extra_fts MATCH ?2)";
    let found = sqlx::query_scalar(sql).bind(id).bind(format!("\"{NAME}\""));
    found.fetch_one(&side.pool).await.unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn mentions_lose_the_name_and_typed_names_keep_it() {
    let side = side("import-erase-names").await;
    let world = side.fake.world();
    let (at, id) = (world.channels[7].id, world.people.id(WHO));
    let say = |text: String| side.fake.say(at, 4, &text);
    let plain = say(format!("ask <@{id}>"));
    let twins = say(format!("{NAME}: <@77> and <@!{id}>, \\@{NAME}"));
    let other = json!([{ "id": "77", "username": "other", "global_name": NAME }]);
    side.fake.change(twins, json!({ "mentions": other }));
    let edited = say(format!("ask <@{id}> now"));
    let card = say(String::new());
    let fields =
        json!([{ "name": "a", "value": "b" }, { "name": NAME, "value": format!("<@{id}>") }]);
    let embed = json!({ "type": "rich", "title": NAME, "description": format!("by <@{id}>"), "fields": fields });
    side.fake.change(card, json!({ "embeds": [embed] }));
    let forward = side
        .fake
        .forward((at, 4), (at, plain), &format!("so <@{id}>"));
    side.copy(Options::default()).await;

    let store = &side.state.store;
    let here = MessageId(side.id(Kind::Message, edited).await);
    let written = format!("ask \\@{NAME}3 now");
    store
        .edit_message(here, &written, side.admin)
        .await
        .unwrap();
    assert_eq!(text(&side, CONTENT, plain).await, format!("ask \\@{NAME}"));
    let topics = "SELECT COUNT(*) FROM channels WHERE topic LIKE '%ask @Person 3'";
    let topics = side.count(topics).await;
    assert!(topics > 2);
    let changed = "UPDATE channels SET topic = 'call @Person 3' WHERE id = ?";
    let channel = ChannelId(side.id(Kind::Channel, at).await);
    let changed = sqlx::query(changed).bind(channel);
    changed.execute(&side.pool).await.unwrap();
    assert_eq!(is_found(&side, plain).await, 1);

    let owned = sqlx::query("UPDATE discord_imports SET owner_id = ?").bind(id as i64);
    owned.execute(&side.pool).await.unwrap();
    let who = UserId(side.id(Kind::User, id).await);
    let ops = "SELECT COUNT(*) FROM message_ops WHERE kind = 'edit'";
    let before = side.count(ops).await;
    erased(&side, who).await;

    assert_eq!(text(&side, CONTENT, plain).await, "ask \\@Deleted user");
    assert_eq!(
        text(&side, CONTENT, twins).await,
        format!("{NAME}: \\@{NAME} and \\@Deleted user, \\@{NAME}")
    );
    assert_eq!(text(&side, CONTENT, edited).await, written);
    let parts = "SELECT e.title || '|' || e.description || '|' || group_concat(f.name || '=' || f.value, '|')
                   FROM message_embeds e JOIN message_embed_fields f USING (message_id, position) WHERE e.message_id = ?";
    assert_eq!(
        text(&side, parts, card).await,
        format!("{NAME}|by \\@Deleted user|a=b|{NAME}=\\@Deleted user")
    );
    let said = "SELECT origin_content FROM message_forwards WHERE message_id = ?";
    assert_eq!(text(&side, said, forward).await, "so \\@Deleted user");
    // The one that was only mentioned is found no more; a title somebody typed is.
    assert_eq!(is_found(&side, plain).await, 0);
    assert_eq!(is_found(&side, forward).await, 0);
    assert_eq!(is_found(&side, card).await, 2);
    let owner = "SELECT COUNT(*) FROM discord_imports WHERE owner_id IS NOT NULL";
    // The last step of the removal, after the account itself is gone.
    let forgotten = async {
        while side.count(owner).await > 0 {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    };
    let forgotten = tokio::time::timeout(Duration::from_secs(10), forgotten).await;
    forgotten.expect("who allowed the copy is still known");
    // Whoever has it in memory hears of every change.
    assert!(side.count(ops).await >= before + 4);

    let left = side.count("SELECT COUNT(*) FROM channels WHERE topic LIKE '%@Person 3%'");
    assert_eq!(left.await, 1, "only what somebody wrote here");
    let gone = side.count("SELECT COUNT(*) FROM channels WHERE topic LIKE '%ask @Deleted user'");
    assert_eq!(gone.await, topics - 1);

    // A later copy does not know better.
    let again = side.fake.say(at, 4, &format!("again <@{id}>"));
    side.copy(Options::default()).await;
    assert_eq!(text(&side, CONTENT, again).await, "again \\@Deleted user");
    assert_eq!(text(&side, CONTENT, plain).await, "ask \\@Deleted user");
    let left = side.count("SELECT COUNT(*) FROM channels WHERE topic LIKE '%@Person 3%'");
    assert_eq!(left.await, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn who_somebody_is_does_not_stay_beside_messages_and_the_server() {
    let side = side("import-erase-beside").await;
    let world = side.fake.world();
    let (at, person) = (world.channels[7].id, world.people.user(WHO));
    let command = side.fake.say(at, 4, "done");
    let used = json!({
        "interaction_metadata": { "id": "5", "type": 2, "user": person },
        "interaction": { "id": "5", "type": 2, "name": "roll", "user": person },
    });
    side.fake.change(command, used);
    let own = side.fake.say(at, WHO, "mine <@77>");
    let report = side.copy(Options::default()).await;
    let body = "SELECT body FROM imported_message_extras WHERE message_id = ?";
    let kept: serde_json::Value = serde_json::from_str(&text(&side, body, command).await).unwrap();
    assert_eq!(
        kept,
        json!({ "interaction_metadata": { "id": "5", "type": 2 },
                "interaction": { "id": "5", "type": 2, "name": "roll" } })
    );
    assert!(report.iter().any(|d| d.kind == "command_use"));
    let own_body = text(&side, body, own).await;
    assert_eq!(own_body, json!({ "text": "mine <@77>" }).to_string());
    let owners =
        "SELECT COUNT(*) FROM discord_objects WHERE raw LIKE '%owner_id%' OR raw LIKE '%username%'";
    assert_eq!(side.count(owners).await, 0);
    let who = UserId(side.id(Kind::User, world.people.id(WHO)).await);
    erased(&side, who).await;
    let own = side.id(Kind::Message, own).await;
    let left = "SELECT COUNT(*) FROM imported_message_extras WHERE message_id = ?";
    let left = sqlx::query_scalar::<_, i64>(left).bind(own);
    assert_eq!(left.fetch_one(&side.pool).await.unwrap(), 0);
}

/// Review: a reported message that also has a card loses the name in the report as in the channel.
#[tokio::test(flavor = "multi_thread")]
async fn a_report_loses_the_name_with_and_without_a_card() {
    let side = side("import-erase-report").await;
    let world = side.fake.world();
    let (at, id) = (world.channels[7].id, world.people.id(WHO));
    let plain = side.fake.say(at, 4, &format!("ask <@{id}>"));
    let carded = side.fake.say(at, 4, &format!("ask <@{id}>"));
    let embed = json!({ "type": "rich", "title": "a title" });
    side.fake.change(carded, json!({ "embeds": [embed] }));
    side.copy(Options::default()).await;
    for message in [plain, carded] {
        let here = MessageId(side.id(Kind::Message, message).await);
        side.state
            .store
            .file_report_with_id(
                uuid::Uuid::now_v7(),
                side.admin,
                slimm_server::store::ReportSubject::Message(here),
                "abuse",
            )
            .await
            .unwrap();
    }
    let who = UserId(side.id(Kind::User, id).await);
    erased(&side, who).await;
    let kept = "SELECT snapshot FROM reports WHERE subject_id = ?";
    let name = format!("@{NAME}");
    let copies = [
        text(&side, kept, plain).await,
        text(&side, kept, carded).await,
    ];
    assert!(!copies[0].contains(&name), "{copies:?}");
    assert!(!copies[1].contains(&name), "{copies:?}");
}
