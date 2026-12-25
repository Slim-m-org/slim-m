// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A Space that leaves in one file and arrives in another, each under its own key and with a
//! second place, and what arrives is what left. The copy of this rig takes no files, so they stay plain.

use std::collections::BTreeMap;
use std::path::Path;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::{db, media::to_hex};
use sqlx::{AssertSqlSafe, Row};

use super::rig::{Owner, Server, Space, call, register, send};
use super::sealed::sealed;

const WORD: &str = "a word for one move";
/// Of the place and not of the Space.
const STAYS: [&str; 3] = ["_sqlx_migrations", "second_files", "sweep_status"];

fn moving(space: &mut Space, way: &str) {
    settled(space);
    let sum = to_hex(&Sha256::digest(WORD));
    space
        .settings
        .push(("SLIMM_MOVE_PACK", format!("{way}:{sum}")));
    if way == "out" {
        space.settings.push(("SLIMM_READ_ONLY", "1".to_owned()));
    }
}

fn settled(space: &mut Space) {
    let of_moves = ["SLIMM_MOVE_PACK", "SLIMM_READ_ONLY"];
    space.settings.retain(|(name, _)| !of_moves.contains(name));
}

async fn ask(server: &Server, method: &str, path: &str, body: Option<Value>) -> (u16, Value) {
    call(&server.address(), method, path, WORD, body).await
}

async fn until(server: &Server, path: &str, state: &str) -> Value {
    let end = Instant::now() + Duration::from_secs(120);
    loop {
        let (_, said) = ask(server, "GET", path, None).await;
        if said["state"] == state {
            return said;
        }
        for bad in ["failed", "refused"] {
            assert_ne!(said["state"], bad, "{said}");
        }
        assert!(Instant::now() < end, "{said} is not {state}");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

async fn fetch(server: &Server, range: Option<&str>) -> (u16, Vec<u8>) {
    let client = reqwest::Client::new();
    let mut asked = client.get(format!("{}/move/out/pack", server.address()));
    asked = asked.bearer_auth(WORD);
    if let Some(range) = range {
        asked = asked.header("range", range);
    }
    let answer = asked.send().await.unwrap();
    let status = answer.status().as_u16();
    (status, answer.bytes().await.unwrap().to_vec())
}

async fn put(server: &Server, at: usize, part: Vec<u8>) -> (u16, Value) {
    let answer = reqwest::Client::new()
        .put(format!("{}/move/in/data?at={at}", server.address()))
        .bearer_auth(WORD)
        .body(part)
        .send()
        .await
        .unwrap();
    (answer.status().as_u16(), answer.json().await.unwrap())
}

async fn store_file(server: &Server, owner: &Owner, bytes: Vec<u8>) -> String {
    let answer = reqwest::Client::new()
        .post(format!("{}/attachments?filename=a.txt", server.address()))
        .bearer_auth(&owner.token)
        .header("content-type", "text/plain")
        .body(bytes)
        .send()
        .await
        .unwrap();
    let said: Value = answer.json().await.unwrap();
    said["id"]
        .as_str()
        .unwrap_or_else(|| panic!("{said}"))
        .to_owned()
}

/// Every row of every table, by table.
async fn rows(space: &Space, key: &DataKey) -> BTreeMap<String, Vec<String>> {
    let config = Config {
        database_path: space.database().to_str().unwrap().to_owned(),
        data_key: Some(key.to_base64()),
        data_key_fd: Some(3),
        database_sealing: true,
        ..Config::default()
    };
    let pool = db::open(&config).await.unwrap();
    let tables: Vec<String> = sqlx::query_scalar(
        "SELECT name FROM sqlite_schema WHERE type = 'table' AND rootpage > 0 ORDER BY name",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    let mut all = BTreeMap::new();
    for table in tables {
        if STAYS.contains(&table.as_str()) || table.starts_with("sqlite_stat") {
            continue;
        }
        let found = sqlx::query(AssertSqlSafe(format!("SELECT * FROM \"{table}\"")))
            .fetch_all(&pool)
            .await
            .unwrap();
        let mut lines: Vec<String> = found
            .iter()
            .map(|row| {
                let values = (0..row.len()).map(|at| {
                    let raw = row.try_get_raw(at).unwrap();
                    format!("{:?}", <Vec<u8> as sqlx::Decode<sqlx::Sqlite>>::decode(raw))
                });
                values.collect::<Vec<_>>().join(" ")
            })
            .collect();
        lines.sort();
        all.insert(table, lines);
    }
    pool.close().await;
    all
}

/// Packs `space`, whose server is stopped, and answers the pack.
async fn packed(space: &mut Space) -> Vec<u8> {
    moving(space, "out");
    let mut server = space.start();
    assert_eq!(
        call(&server.address(), "GET", "/move/out", "no", None)
            .await
            .0,
        401
    );
    let readme = json!([{ "name": "README.txt", "text": "read me\n" }]);
    assert_eq!(ask(&server, "POST", "/move/out", Some(readme)).await.0, 200);
    let ready = until(&server, "/move/out", "ready").await;
    let (status, whole) = fetch(&server, None).await;
    assert_eq!(status, 200);
    assert_eq!(ready["bytes"], whole.len());
    assert_eq!(ready["sha256"], to_hex(&Sha256::digest(&whole)));
    let (status, rest) = fetch(&server, Some("bytes=5000-")).await;
    assert_eq!(status, 206);
    assert!(rest == whole[5000..]);
    server.stop();
    settled(space);
    whole
}

async fn announced(server: &Server, pack: &[u8], version: &str) -> (u16, Value) {
    let said = json!({
        "pack": to_hex(&Sha256::digest(pack)), "bytes": pack.len(), "version": version,
    });
    ask(server, "POST", "/move/in", Some(said)).await
}

/// Sends the pack with a kill in the middle, and the end of it with another. Answers what the server
/// says at the end, or nothing if the next start does not ask for the move any more.
async fn arrived(space: &mut Space, pack: &[u8], key: &DataKey, asks_on: bool) -> Value {
    moving(space, "in");
    let ours = env!("CARGO_PKG_VERSION");
    let server = space.start();
    let (status, said) = announced(&server, pack, "999.0.0").await;
    assert_eq!(status, 422, "{said}");
    assert_eq!(announced(&server, pack, ours).await.0, 200);
    let half = pack.len() / 2 + 77;
    assert_eq!(put(&server, 0, pack[..half].to_vec()).await.0, 200);
    server.kill();

    let server = space.start();
    let (_, said) = announced(&server, pack, ours).await;
    assert_eq!(
        (&said["state"], &said["at"]),
        (&json!("receiving"), &json!(half))
    );
    let (status, said) = put(&server, half + 1, vec![0; 9]).await;
    assert_eq!((status, &said["at"]), (409, &json!(half)));
    let mut at = half;
    // Lines that break at any moment, while a piece is on its way or is being written.
    for k in 0..40 {
        let end = pack.len().min(at + 20_000);
        let sent = put(&server, at, pack[at..end].to_vec());
        let _ = tokio::time::timeout(Duration::from_micros(k * 150), sent).await;
        let (_, said) = announced(&server, pack, ours).await;
        at = usize::try_from(said["at"].as_u64().unwrap()).unwrap();
    }
    while at < pack.len() {
        let (_, said) = put(&server, at, pack[at..].to_vec()).await;
        at = usize::try_from(said["at"].as_u64().unwrap_or_else(|| panic!("{said}"))).unwrap();
    }
    let finish = json!({ "key": key.to_base64() });
    let ask_to_end = async |server: &Server| {
        ask(server, "POST", "/move/in/finish", Some(finish.clone()))
            .await
            .0
    };
    // Stopped at any moment of the check, which has changed what arrived by then.
    let mut server = server;
    for wait in [10, 40, 90, 160, 250, 400] {
        assert_eq!(ask_to_end(&server).await, 200);
        tokio::time::sleep(Duration::from_millis(wait)).await;
        server.kill();
        server = space.start();
        let (_, said) = announced(&server, pack, ours).await;
        assert_ne!(said["state"], "refused", "{said}");
        if said["state"] != "receiving" {
            break;
        }
        assert_eq!(said["at"], json!(pack.len()), "{said}");
    }
    assert_eq!(ask_to_end(&server).await, 200);
    let end = Instant::now() + Duration::from_secs(120);
    loop {
        let (_, said) = ask(&server, "GET", "/move/in", None).await;
        assert_ne!(said["state"], "refused", "{said}");
        if said["state"] != "checking" {
            break;
        }
        assert!(Instant::now() < end, "{said}");
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    server.kill();
    if !asks_on {
        settled(space);
        end_without_asking(space);
        return Value::Null;
    }

    let mut server = space.start();
    let said = until(&server, "/move/in", "done").await;
    let (status, _) = call(&server.address(), "GET", "/channels", "", None).await;
    assert_eq!(status, 503);
    server.stop();
    settled(space);
    said
}

/// A server that finds a move cut off ends it first and then stops, for a start on all of the Space.
fn end_without_asking(space: &Space) {
    let into = std::fs::read_dir(space.dir.join("data/moving").join("in")).unwrap();
    let folder = into.flatten().next().unwrap().path();
    assert!(folder.join("ready.json").exists() || folder.join("done.json").exists());
    if !folder.join("done.json").exists() {
        let ended = space.command().env("SLIMM_PORT", "0").status().unwrap();
        assert!(!ended.success());
        assert!(folder.join("done.json").exists());
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_space_leaves_arrives_elsewhere_and_comes_back() {
    let (mut old, old_key) = sealed("slimm-move-out");
    let mut server = old.start();
    let owner = register(&server).await;
    for k in 0..30 {
        assert_eq!(send(&server, &owner, k).await, 200);
    }
    let file = store_file(&server, &owner, vec![b'x'; 200_000]).await;
    server.stop();
    let before = rows(&old, &old_key).await;
    let pack = packed(&mut old).await;

    let (mut new, new_key) = sealed("slimm-move-in");
    let said = arrived(&mut new, &pack, &old_key, true).await;
    assert_eq!(
        (&said["people"], &said["messages"]),
        (&json!(1), &json!(30))
    );
    same(&before, &rows(&new, &new_key).await);

    let mut server = new.start();
    let path = format!("/attachments/{file}");
    let (status, _) = call(&server.address(), "GET", &path, &owner.token, None).await;
    assert_eq!(status, 200, "the session and the file came along");
    let (_, found) = call(
        &server.address(),
        "GET",
        "/search/messages?q=message",
        &owner.token,
        None,
    )
    .await;
    assert!(found.to_string().contains("message 7"), "{found}");
    assert_eq!(send(&server, &owner, 30).await, 200);
    server.stop();

    let back = packed(&mut new).await;
    arrived(&mut old, &back, &new_key, false).await;
    same(&rows(&new, &new_key).await, &rows(&old, &old_key).await);
    assert!(!Path::new(&old.dir.join("data/moving/out")).exists());
    let mut server = old.start();
    assert_eq!(send(&server, &owner, 31).await, 200);
    server.stop();
}

/// A pack of `parts`, with a list of sums that fits them.
fn crafted(parts: &[(&str, u8, &[u8])]) -> Vec<u8> {
    let mut pack = Vec::new();
    let mut add = |name: &str, kind: u8, bytes: &[u8]| {
        let mut head = tar_head(&format!("slimm-space/{name}"), kind, bytes.len());
        let sum: u32 = head.iter().map(|byte| u32::from(*byte)).sum();
        head[148..156].copy_from_slice(format!("{sum:06o}\0 ").as_bytes());
        pack.extend_from_slice(&head);
        pack.extend_from_slice(bytes);
        pack.resize(pack.len().next_multiple_of(512), 0);
    };
    let mut sums = String::new();
    for (name, kind, bytes) in parts {
        add(name, *kind, bytes);
        sums.push_str(&format!("{}  {name}\n", to_hex(&Sha256::digest(bytes))));
    }
    add("SHA256SUMS", b'0', sums.as_bytes());
    pack.extend_from_slice(&[0; 1024]);
    pack
}

fn tar_head(name: &str, kind: u8, size: usize) -> [u8; 512] {
    let mut head = [0; 512];
    let mut put =
        |at: usize, text: &str| head[at..at + text.len()].copy_from_slice(text.as_bytes());
    put(0, name);
    put(100, "0000600");
    put(108, "0000000");
    put(116, "0000000");
    put(124, &format!("{size:011o}"));
    put(136, "00000000000");
    put(148, "        ");
    // Where a link would lead to.
    if kind != b'0' {
        put(157, "/etc/passwd");
    }
    put(257, "ustar\x0000");
    head[156] = kind;
    head
}

/// Sends a whole pack and answers why it was refused.
async fn refusal(server: &Server, pack: &[u8], key: Option<&DataKey>) -> String {
    assert_eq!(announced(server, pack, "0.1.0").await.0, 200);
    let (status, said) = put(server, 0, pack.to_vec()).await;
    if status == 200 {
        let finish = json!({ "key": key.map(DataKey::to_base64) });
        ask(server, "POST", "/move/in/finish", Some(finish)).await;
    } else {
        assert_eq!(status, 422, "{said}");
    }
    let end = Instant::now() + Duration::from_secs(60);
    loop {
        let (_, said) = ask(server, "GET", "/move/in", None).await;
        assert_ne!(said["state"], "done", "{said}");
        if said["state"] == "refused" {
            return said["error"].as_str().unwrap().to_owned();
        }
        assert!(Instant::now() < end, "{said}");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

/// A plain database of this version in which `sql` was run.
async fn database(space: &Space, sql: &str) -> Vec<u8> {
    let path = space.dir.join("crafted.db");
    let _ = std::fs::remove_file(&path);
    let config = Config {
        database_path: path.to_str().unwrap().to_owned(),
        ..Config::default()
    };
    let pool = db::open(&config).await.unwrap();
    for one in sql.split(";;") {
        sqlx::raw_sql(AssertSqlSafe(one.to_owned()))
            .execute(&pool)
            .await
            .unwrap();
    }
    pool.close().await;
    std::fs::read(path).unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_crafted_pack_changes_nothing_and_leads_nowhere() {
    let (mut space, _) = sealed("slimm-odd");
    let mut server = space.start();
    let owner = register(&server).await;
    assert_eq!(send(&server, &owner, 1).await, 200);
    server.stop();
    moving(&mut space, "in");
    let mut server = space.start();
    let good = database(&space, "SELECT 1").await;
    let newer = database(
        &space,
        "INSERT INTO _sqlx_migrations (version, description, success, checksum, execution_time) VALUES (999999, 'later', 1, x'00', 1)",
    )
    .await;
    let elsewhere = database(
        &space,
        "INSERT INTO profile_files (name, stored_name, stored_size, stored_sha256) VALUES ('../../slimm.db', '../../slimm.db', 1, zeroblob(32))",
    )
    .await;
    let mut torn = good.clone();
    torn[8192..12288].fill(0xa5);
    let facts = json!({ "format": 1, "version": "0.1.0", "database_bytes": 1, "files": 0, "files_bytes": 0 });
    let facts = facts.to_string();
    let facts = ("slimm-pack.json", b'0', facts.as_bytes());
    let up = ("data/media/attachments/../../../../x", b'0', &b"x"[..]);
    let link = ("data/media/attachments/link", b'2', &b""[..]);
    let hard = ("data/slimm.db", b'1', &b""[..]);
    let absolute = ("/etc/cron.d/x", b'0', &b"x"[..]);
    let module = ("data/modules/..db", b'0', &b"x"[..]);
    for (part, what) in [
        (up, "up"),
        (link, "link"),
        (hard, "hard"),
        (module, "module"),
        (absolute, "absolute"),
    ] {
        let why = refusal(&server, &crafted(&[facts, part]), None).await;
        assert!(!why.is_empty(), "{what}");
        println!("{what}: {why}");
    }
    for (database, what) in [
        (&good, "nobody is in"),
        (&newer, "newer version"),
        (&torn, "damaged"),
        (&elsewhere, "leads elsewhere"),
        (&b"no database at all".repeat(400), "data key"),
    ] {
        let pack = crafted(&[facts, ("data/slimm.db", b'0', database)]);
        let why = refusal(&server, &pack, None).await;
        println!("{what}: {why}");
        assert!(why.contains(what), "{what}: {why}");
    }
    let mut changed = crafted(&[facts, ("data/slimm.db", b'0', &good)]);
    let within = changed.len() / 2;
    changed[within] ^= 1;
    assert!(refusal(&server, &changed, None).await.contains("sums"));
    let mut longer = crafted(&[facts]);
    longer.extend([7; 512]);
    refusal(&server, &longer, None).await;
    server.stop();
    settled(&mut space);

    assert!(!space.dir.join("x").exists() && !space.dir.join("data/x").exists());
    let mut server = space.start();
    assert!(!space.dir.join("data/moving").join("in").exists());
    assert_eq!(send(&server, &owner, 2).await, 200, "it is as it was");
    server.stop();
}

#[tokio::test(flavor = "multi_thread")]
async fn only_rows_come_out_of_a_crafted_database() {
    let (mut space, key) = sealed("slimm-rows");
    moving(&mut space, "in");
    let mut server = space.start();
    let odd = database(
        &space,
        "INSERT INTO users (id, username, display_name, created_at) VALUES (x'0195f0c0000070008000000000000001', 'mallory', 'Mallory', 1);;
         CREATE TABLE odd_table (a);;
         CREATE VIEW odd_view AS SELECT load_extension('/tmp/odd');;
         CREATE TRIGGER odd_trigger AFTER INSERT ON messages BEGIN DELETE FROM users; END",
    )
    .await;
    let facts = json!({ "format": 1, "version": "0.1.0", "database_bytes": 1, "files": 0, "files_bytes": 0 }).to_string();
    let pack = crafted(&[
        ("slimm-pack.json", b'0', facts.as_bytes()),
        ("data/slimm.db", b'0', &odd),
    ]);
    assert_eq!(announced(&server, &pack, "0.1.0").await.0, 200);
    assert_eq!(put(&server, 0, pack).await.0, 200);
    ask(&server, "POST", "/move/in/finish", Some(json!({}))).await;
    until(&server, "/move/in", "done").await;
    server.stop();
    let config = Config {
        database_path: space.database().to_str().unwrap().to_owned(),
        data_key: Some(key.to_base64()),
        data_key_fd: Some(3),
        database_sealing: true,
        ..Config::default()
    };
    let pool = db::open(&config).await.unwrap();
    let count = async |sql: &'static str| -> i64 {
        sqlx::query_scalar(sql).fetch_one(&pool).await.unwrap()
    };
    assert_eq!(
        count("SELECT count(*) FROM sqlite_schema WHERE name LIKE 'odd%'").await,
        0
    );
    assert_eq!(
        count("SELECT count(*) FROM users WHERE username = 'mallory'").await,
        1
    );
    pool.close().await;
}

/// Values that are sealed under the data key, or said by the start itself, cannot be the same.
fn same(one: &BTreeMap<String, Vec<String>>, other: &BTreeMap<String, Vec<String>>) {
    let own = [
        "sealed_blobs",
        "server_identity",
        "server_meta",
        "profile_files",
    ];
    for (table, rows) in one {
        if own.contains(&table.as_str()) {
            assert_eq!(rows.len(), other[table].len(), "{table}");
        } else {
            assert!(
                rows == &other[table],
                "{table}: {rows:?}\n{:?}",
                other[table]
            );
        }
    }
}
