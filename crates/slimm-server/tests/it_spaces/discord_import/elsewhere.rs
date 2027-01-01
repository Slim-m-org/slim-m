// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji of other servers, and stickers, in copied messages: in a new copy and in one from before
//! the version that knew of them.

use std::collections::HashSet;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Options, mend_emoji};
use slimm_server::ids::{MessageId, UserId};
use uuid::Uuid;

use super::api::{ask, owner};
use super::removal::removed;
use super::world::Side;

/// Numbers of emoji and stickers no server here has.
pub(super) const STILL: u64 = 900_000_000_000_000_001;
const MOVING: u64 = 900_000_000_000_000_002;
pub(super) const GONE: u64 = 900_000_000_000_000_003;
const GIF: u64 = 900_000_000_000_000_004;
const LOTTIE: u64 = 900_000_000_000_000_005;

pub(super) struct Copied {
    pub side: Side,
    pub token: String,
    pub channel: u64,
}

impl Copied {
    /// A small server with `said` in it, one message each, and the numbers of those.
    pub async fn new(prefix: &str, said: &[Value]) -> (Self, Vec<u64>) {
        let (it, ids) = Self::before(prefix, said).await;
        it.side.copy(Options::default()).await;
        (it, ids)
    }

    pub async fn before(prefix: &str, said: &[Value]) -> (Self, Vec<u64>) {
        let spec = Spec {
            messages: 200,
            people: 10,
            ..Spec::default()
        };
        let side = Side::new(prefix, spec).await;
        side.with_keeper().await;
        let store = &side.state.store;
        store.create_channel("lobby", "text").await.unwrap();
        let channel = side.fake.world().channels.iter().find(|c| c.kind == 0);
        let channel = channel.unwrap().id;
        let mut ids = Vec::new();
        for value in said {
            let id = side.fake.say(channel, 3, "");
            side.fake.change(id, value.clone());
            ids.push(id);
        }
        let token = owner(&side).await;
        let it = Self {
            side,
            token,
            channel,
        };
        (it, ids)
    }

    pub async fn mend(&self) {
        mend_emoji(&self.side.state).await.unwrap();
    }

    pub async fn here(&self, message: u64) -> Uuid {
        self.side.id(Kind::Message, message).await
    }

    /// The message as an app reads it.
    pub async fn shown(&self, message: u64) -> Value {
        let channel = self.side.id(Kind::Channel, self.channel).await;
        let id = self.here(message).await;
        let path = format!("/channels/{channel}/messages/{id}");
        let (status, shown) = ask(&self.side, &self.token, ("GET", &path), Value::Null).await;
        assert_eq!(status, StatusCode::OK, "{shown}");
        shown
    }

    pub async fn text(&self, message: u64) -> String {
        let shown = self.shown(message).await;
        shown["content"].as_str().unwrap().to_owned()
    }

    pub async fn reactions(&self, message: u64) -> Vec<(String, i64)> {
        let id = MessageId(self.here(message).await);
        let store = &self.side.state.store;
        let all = store.reactions_for_message(id, self.side.admin).await;
        let all = all.unwrap().into_iter();
        all.map(|one| (one.emoji, one.count)).collect()
    }

    /// Its name here, once its picture is.
    pub async fn name(&self, emoji: u64) -> String {
        let name = sqlx::query_scalar("SELECT name FROM copied_emoji WHERE snowflake = ?");
        let name: String = name
            .bind(emoji as i64)
            .fetch_one(&self.side.pool)
            .await
            .unwrap();
        format!(":{name}:")
    }

    pub async fn picture(&self, key: &str) -> StatusCode {
        use tower::ServiceExt;
        let key = key.trim_matches(':');
        let request = axum::http::Request::get(format!("/emoji/{key}/image"))
            .header("authorization", format!("Bearer {}", self.token))
            .body(axum::body::Body::empty());
        let app = slimm_server::http::router(self.side.state.clone());
        app.oneshot(request.unwrap()).await.unwrap().status()
    }

    /// How a version from before left this Space: these texts, no reaction of another server's
    /// emoji, and nothing known of any.
    pub async fn as_before(&self, texts: &[(u64, &str)]) {
        for sql in [
            "DELETE FROM imported_reactions WHERE emoji IN (SELECT ':' || name || ':' FROM copied_emoji)",
            "DELETE FROM copied_emoji",
            "DELETE FROM copied_emoji_work",
            "UPDATE copied_emoji_walk SET after = zeroblob(16), is_done = 0",
        ] {
            sqlx::query(sql).execute(&self.side.pool).await.unwrap();
        }
        for (message, text) in texts {
            sqlx::query("UPDATE messages SET content = ? WHERE id = ?")
                .bind(text)
                .bind(self.here(*message).await)
                .execute(&self.side.pool)
                .await
                .unwrap();
        }
    }

    fn asked(&self) -> Vec<String> {
        let mut all = self.side.fake.faults().pictures_asked();
        all.retain(|path| path.contains("/9000000000000000"));
        all
    }
}

pub(super) fn says(text: &str) -> Value {
    json!({ "content": text })
}

pub(super) fn words() -> [Value; 3] {
    [
        json!({
            "content": format!("one <:Party_0:{STILL}> two <a:wow:{MOVING}>"),
            "reactions": [
                { "emoji": { "id": null, "name": "\u{1F44D}" }, "count": 2 },
                { "emoji": { "id": STILL.to_string(), "name": "Party_0" }, "count": 7 },
                { "emoji": { "id": GONE.to_string(), "name": null }, "count": 3 },
            ],
        }),
        says(&format!("lost <:old_one:{GONE}>")),
        says("nothing of the kind"),
    ]
}

/// What the three say once they are right.
pub(super) async fn is_right(it: &Copied, ids: &[u64]) {
    let (still, moving) = (it.name(STILL).await, it.name(MOVING).await);
    assert_eq!(it.text(ids[0]).await, format!("one {still} two {moving}"));
    assert_eq!(it.text(ids[1]).await, "lost \\:old\\_one\\:");
    assert_eq!(it.text(ids[2]).await, "nothing of the kind");
    let gone = it.name(GONE).await;
    let expected = [
        ("\u{1F44D}".to_owned(), 2),
        (still.clone(), 7),
        (gone.clone(), 3),
    ];
    assert_eq!(it.reactions(ids[0]).await, expected);
    assert_eq!(it.picture(&still).await, StatusCode::OK);
    assert_eq!(it.picture(&moving).await, StatusCode::OK);
    assert_eq!(it.picture(&gone).await, StatusCode::NOT_FOUND);
}

#[tokio::test(flavor = "multi_thread")]
async fn emoji_of_other_servers_come_with_a_copy() {
    let (it, ids) = Copied::before("elsewhere-new", &words()).await;
    let faults = it.side.fake.faults();
    faults.change(|plan| plan.gone_pictures = HashSet::from([GONE]));
    it.side.copy(Options::default()).await;
    is_right(&it, &ids).await;
    let mut asked = it.asked();
    asked.sort();
    let expected = [
        format!("emojis/{STILL}.png"),
        format!("emojis/{MOVING}.webp"),
        format!("emojis/{GONE}.png"),
    ];
    assert_eq!(asked, expected, "each once");
    let kinds = sqlx::query_scalar(
        "SELECT a.content_type FROM copied_emoji c JOIN attachments a ON a.sha256 = c.sha256
          ORDER BY c.snowflake",
    );
    let kinds: Vec<String> = kinds.fetch_all(&it.side.pool).await.unwrap();
    assert_eq!(kinds, ["image/png", "image/webp"], "one of them moves");
}

#[tokio::test(flavor = "multi_thread")]
async fn one_that_is_said_to_move_and_does_not_is_a_still_picture() {
    let (it, ids) = Copied::before("elsewhere-still", &words()[..1]).await;
    let faults = it.side.fake.faults();
    faults.change(|plan| plan.still_pictures = HashSet::from([MOVING]));
    it.side.copy(Options::default()).await;
    let moving = it.name(MOVING).await;
    assert!(it.text(ids[0]).await.ends_with(&moving));
    assert_eq!(it.picture(&moving).await, StatusCode::OK);
    let mut asked = it.asked();
    asked.retain(|path| path.contains(&MOVING.to_string()));
    let expected = ["webp", "gif", "png"].map(|end| format!("emojis/{MOVING}.{end}"));
    assert_eq!(asked, expected);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_space_that_was_copied_before_is_mended_without_the_bot() {
    let (it, ids) = Copied::before("elsewhere-old", &words()).await;
    let faults = it.side.fake.faults();
    faults.change(|plan| plan.gone_pictures = HashSet::from([GONE]));
    it.side.copy(Options::default()).await;
    // The Space has a `party_0` of its own, which stood there for the other one.
    it.as_before(&[
        (ids[0], "one :Party_0: two :wow:"),
        (ids[1], "lost :old_one:"),
    ])
    .await;
    assert_eq!(it.reactions(ids[0]).await.len(), 1, "the control");
    faults.change(|plan| plan.token_revoked = true);
    it.mend().await;
    is_right(&it, &ids).await;
    // An app that was away hears of it by the channel's list of changes.
    let ops = sqlx::query_scalar("SELECT COUNT(*) FROM message_ops WHERE message_id = ?");
    let ops: i64 = ops
        .bind(it.here(ids[0]).await)
        .fetch_one(&it.side.pool)
        .await
        .unwrap();
    assert!(ops > 0);

    // The second look finds nothing to do and asks for nothing.
    let asked = it.asked().len();
    let text = it.text(ids[0]).await;
    it.mend().await;
    assert_eq!((it.asked().len(), it.text(ids[0]).await), (asked, text));
}

#[tokio::test(flavor = "multi_thread")]
async fn reactions_a_moderator_took_away_do_not_come_back() {
    let (it, ids) = Copied::new("elsewhere-cleared", &words()).await;
    assert_eq!(it.reactions(ids[0]).await.len(), 3);
    let still = it.name(STILL).await;
    let one = it.here(ids[0]).await;
    sqlx::query("DELETE FROM imported_reactions WHERE message_id = ? AND emoji = ?")
        .bind(one)
        .bind(&still)
        .execute(&it.side.pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO copied_emoji_work (message_id) VALUES (?)")
        .bind(one)
        .execute(&it.side.pool)
        .await
        .unwrap();
    it.mend().await;
    assert_eq!(it.reactions(ids[0]).await.len(), 2);

    // All were cleared before the update: none is brought.
    it.as_before(&[]).await;
    sqlx::query("DELETE FROM imported_reactions")
        .execute(&it.side.pool)
        .await
        .unwrap();
    it.mend().await;
    assert_eq!(it.reactions(ids[0]).await, []);
}

#[tokio::test(flavor = "multi_thread")]
async fn they_belong_to_the_copied_messages_alone() {
    let (it, ids) = Copied::new("elsewhere-only", &words()[..1]).await;
    let (side, still) = (&it.side, it.name(STILL).await);
    let own = side.state.store.list_custom_emoji().await.unwrap();
    assert!(own.iter().all(|one| one.bot.is_none()), "{own:?}");
    let (_, all) = ask(side, &it.token, ("GET", "/emoji"), Value::Null).await;
    let all = all.as_array().unwrap();
    let copied: Vec<&Value> = all.iter().filter(|one| !one["bot"].is_null()).collect();
    assert_eq!((copied.len(), all.len()), (3, own.len() + 3));
    let one = copied.iter().find(|one| one["bot"]["name"] == "Party_0");
    let one = one.unwrap();
    assert_eq!(format!(":{}:", one["name"].as_str().unwrap()), still);

    // In a new message it is a word, and in an edit it stays only where it was.
    let channel = side.id(Kind::Channel, it.channel).await;
    let path = format!("/channels/{channel}/messages");
    let id = Uuid::now_v7().to_string();
    let new = json!({ "id": id, "content": format!("look {still}") });
    let (status, sent) = ask(side, &it.token, ("POST", &path), new).await;
    assert!(status.is_success(), "{sent}");
    assert_eq!(sent["content"], "look :Party_0:");

    // Somebody may join a reaction that came with the message, and add it to no other.
    let react = async |message: &str| {
        let path = format!("/messages/{message}/reactions/{still}");
        ask(side, &it.token, ("PUT", &path), Value::Null).await.0
    };
    assert!(react(&it.here(ids[0]).await.to_string()).await.is_success());
    assert!(it.reactions(ids[0]).await.contains(&(still.clone(), 8)));
    assert_eq!(react(&id).await, StatusCode::BAD_REQUEST);

    // Whoever manages emoji can take the picture away for good.
    let path = format!("/emoji/{}", one["id"].as_str().unwrap());
    let (status, _) = ask(side, &it.token, ("DELETE", &path), Value::Null).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(it.picture(&still).await, StatusCode::NOT_FOUND);
    it.mend().await;
    assert_eq!(it.picture(&still).await, StatusCode::NOT_FOUND);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_is_no_picture_or_too_large_is_never_kept() {
    let mut wide = b"GIF89a\xff\xff\xff\xff\x80\0\0".to_vec();
    wide.extend([0; 40]);
    let png = b"\x89PNG\r\n\x1a\n".to_vec();
    let mut heavy = png.clone();
    heavy.resize(2 * 1024 * 1024, 0);
    let odd = [
        b"<svg xmlns='http://www.w3.org/2000/svg'/>".to_vec(),
        Vec::new(),
        wide,
        png,
        heavy,
    ];
    let first = 900_000_000_000_000_010;
    let said: Vec<Value> = (first..)
        .take(odd.len())
        .map(|id| says(&format!("<:bad:{id}>")))
        .collect();
    let (it, ids) = Copied::before("elsewhere-odd", &said).await;
    let odd = (first..).zip(odd).collect();
    let faults = it.side.fake.faults();
    faults.change(|plan| plan.odd_pictures = odd);
    it.side.copy(Options::default()).await;
    for id in ids {
        assert_eq!(it.text(id).await, "\\:bad\\:");
    }
    let kept = "SELECT COUNT(*) FROM copied_emoji WHERE sha256 IS NOT NULL";
    assert_eq!(it.side.count(kept).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_store_that_refuses_is_left_alone_and_a_restart_goes_on() {
    let many: Vec<Value> = (0..250)
        .map(|n| says(&format!("<:e{n}:{}>", 910_000_000_000_000_000_u64 + n)))
        .collect();
    let (mut it, ids) = Copied::before("elsewhere-many", &many).await;
    let refuse = |it: &Copied, seconds| {
        let faults = it.side.fake.faults();
        faults.change(|plan| plan.no_pictures_for = seconds);
    };
    it.side.copy(Options::default()).await;
    it.as_before(&[]).await;
    refuse(&it, 3600);
    let before = it.side.fake.faults().pictures_asked().len();
    it.mend().await;
    let asked = it.side.fake.faults().pictures_asked().len() - before;
    assert!(asked < 10, "{asked} times");

    refuse(&it, 0);
    let kept = "SELECT COUNT(*) FROM copied_emoji WHERE sha256 IS NOT NULL";
    // The process ends in the middle, a few times.
    for _ in 0..5 {
        let wait = std::time::Duration::from_millis(60);
        tokio::time::timeout(wait, mend_emoji(&it.side.state))
            .await
            .ok();
        it.side.restarted().await;
    }
    it.mend().await;
    assert_eq!(it.side.count(kept).await, 250);
    let left = "SELECT COUNT(*) FROM copied_emoji_work";
    assert_eq!(it.side.count(left).await, 0);
    for n in [0, 120, 249] {
        let name = it.name(910_000_000_000_000_000 + n).await;
        assert_eq!(it.text(ids[n as usize]).await, name);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn one_that_cannot_be_fetched_today_comes_later() {
    let (it, ids) = Copied::before("elsewhere-later", &words()[..1]).await;
    it.side.copy(Options::default()).await;
    it.as_before(&[(ids[0], "one :Party_0: two :wow:")]).await;
    it.side
        .fake
        .faults()
        .change(|plan| plan.error_pictures = true);
    it.mend().await;
    assert_eq!(it.text(ids[0]).await, "one \\:Party\\_0\\: two \\:wow\\:");
    it.side
        .fake
        .faults()
        .change(|plan| plan.error_pictures = false);
    sqlx::query("UPDATE copied_emoji SET next_try_at = 0")
        .execute(&it.side.pool)
        .await
        .unwrap();
    it.mend().await;
    let (still, moving) = (it.name(STILL).await, it.name(MOVING).await);
    assert_eq!(it.text(ids[0]).await, format!("one {still} two {moving}"));
}

fn sticker(id: u64, name: &str, format: u8) -> Value {
    json!([{ "id": id.to_string(), "name": name, "format_type": format }])
}

#[tokio::test(flavor = "multi_thread")]
async fn stickers_come_as_pictures_or_by_name() {
    let said = [
        json!({ "sticker_items": sticker(GIF, "dance", 4) }),
        json!({ "sticker_items": sticker(LOTTIE, "Wave_1", 3) }),
    ];
    let (it, mut ids) = Copied::before("elsewhere-stickers", &said).await;
    let of = (it.channel, ids[0]);
    let forward = it.side.fake.forward((it.channel, 3), of, "");
    let snapshot = json!([{ "message": {
        "type": 0, "content": "", "timestamp": "2024-01-01T00:00:00+00:00",
        "sticker_items": [sticker(GIF, "dance", 4)[0], sticker(LOTTIE, "Wave_1", 3)[0]],
    } }]);
    it.side
        .fake
        .change(forward, json!({ "message_snapshots": snapshot }));
    ids.push(forward);
    it.side.copy(Options::default()).await;
    let files = async |id: u64| it.shown(id).await["attachments"].as_array().unwrap().len();
    assert_eq!(
        (files(ids[0]).await, it.text(ids[0]).await),
        (1, String::new())
    );
    assert_eq!(
        (files(ids[1]).await, it.text(ids[1]).await),
        (0, "Sticker: Wave\\_1".to_owned())
    );
    assert_eq!(files(forward).await, 1);
    let shown = it.shown(forward).await;
    assert_eq!(shown["forwarded"]["content"], "Sticker: Wave\\_1");
}

#[tokio::test(flavor = "multi_thread")]
async fn stickers_that_a_version_before_lost_come_back() {
    let said = [
        json!({ "sticker_items": sticker(GIF, "dance", 4) }),
        json!({ "sticker_items": sticker(LOTTIE, "Wave_1", 3) }),
    ];
    let (it, ids) = Copied::before("elsewhere-lost-stickers", &said).await;
    let faults = it.side.fake.faults();
    faults.change(|plan| plan.gone_pictures = HashSet::from([GIF]));
    it.side.copy(Options::default()).await;
    assert!(!it.text(ids[0]).await.is_empty(), "it says what is lost");
    let lost = async || {
        let report = it.side.status().await.report.unwrap();
        let kinds = report.differences.into_iter().map(|d| d.kind);
        let lost = kinds.filter(|kind| matches!(kind.as_str(), "files_failed" | "file_missing"));
        lost.collect::<Vec<_>>()
    };
    assert_eq!(lost().await, ["files_failed", "file_missing"]);
    it.as_before(&[(ids[1], "")]).await;
    faults.change(|plan| plan.gone_pictures.clear());
    // What the wrong address had left: tried by the copy and never again.
    sqlx::query("UPDATE discord_import_files SET tries = 1 WHERE address LIKE 'stickers/%.gif'")
        .execute(&it.side.pool)
        .await
        .unwrap();
    let nobody_counted = "DELETE FROM discord_objects WHERE kind = 'files_here'";
    let done = sqlx::query(nobody_counted).execute(&it.side.pool).await;
    assert_eq!(done.unwrap().rows_affected(), 1);
    it.mend().await;
    let counted =
        "SELECT json_extract(raw, '$.files') FROM discord_objects WHERE kind = 'files_here'";
    let here = "SELECT COUNT(*) FROM message_attachments";
    let (counted, here) = (it.side.count(counted).await, it.side.count(here).await);
    assert!(here > 1);
    assert_eq!(
        counted, here,
        "the next copy says how many files came so far"
    );
    assert_eq!(lost().await, Vec::<String>::new(), "nothing is lost now");
    assert_eq!(it.text(ids[1]).await, "Sticker: Wave\\_1");
    let shown = it.shown(ids[0]).await;
    assert_eq!(shown["attachments"].as_array().unwrap().len(), 1, "{shown}");
    assert_eq!(shown["content"], "");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_removed_person_or_server_takes_its_emoji_along() {
    let (it, ids) = Copied::new("elsewhere-removed", &words()).await;
    let left = "SELECT COUNT(*) FROM copied_emoji";
    assert_eq!(it.side.count(left).await, 3);
    let author = sqlx::query_scalar("SELECT author_id FROM messages WHERE id = ?");
    let author: Uuid = author
        .bind(it.here(ids[0]).await)
        .fetch_one(&it.side.pool)
        .await
        .unwrap();
    super::erase::erased(&it.side, UserId(author)).await;
    // The sweep ends a moment after the account is gone.
    for _ in 0..200 {
        if it.side.count(left).await == 0 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert_eq!(it.side.count(left).await, 0);

    let (it, _) = Copied::new("elsewhere-removed-server", &words()).await;
    let (imports, state) = (it.side.imports(), &it.side.state);
    let name = it.side.status().await.guild.unwrap().1;
    imports.remove(state, it.side.admin, &name).await.unwrap();
    removed(&it.side).await;
    assert_eq!(it.side.count(left).await, 0);
    let uses = "SELECT COUNT(*) FROM copied_emoji_uses";
    assert_eq!(it.side.count(uses).await, 0);
}
