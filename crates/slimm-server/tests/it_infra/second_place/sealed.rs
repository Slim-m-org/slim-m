// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An encrypted database with a second place: the copy has everything and can read none of it.

use std::collections::BTreeSet;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::db;
use slimm_server::db::cipher::{FileState, state_of};

use super::rig::{Owner, Server, Space, plain, register, send, send_to};

const WRITERS: usize = 4;

pub(super) fn sealed(prefix: &str) -> (Space, DataKey) {
    let mut space = Space::new(prefix);
    let key = DataKey::ephemeral();
    space.settings = vec![
        ("SLIMM_DATABASE_SEALING", "on".to_owned()),
        key_file(space.dir.join("key"), &key),
    ];
    (space, key)
}

fn key_file(path: PathBuf, key: &DataKey) -> (&'static str, String) {
    std::fs::write(&path, key.to_base64()).unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
    ("SLIMM_DATA_KEY_FILE", path.to_str().unwrap().to_owned())
}

/// Kills the server while people write. The numbers of the messages that were answered.
async fn killed_while_writing(server: Server, owner: &Owner, first: usize) -> BTreeSet<usize> {
    let next = AtomicUsize::new(first);
    let answered = std::sync::Mutex::new(BTreeSet::new());
    let address = server.address();
    let writes = futures_util::future::join_all((0..WRITERS).map(|_| async {
        loop {
            let k = next.fetch_add(1, Ordering::Relaxed);
            if send_to(&address, owner, k).await == 200 {
                answered.lock().unwrap().insert(k);
            }
        }
    }));
    let enough = async {
        while answered.lock().unwrap().len() < 40 {
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
        server.kill();
    };
    tokio::select! {
        biased;
        () = enough => {}
        _ = writes => unreachable!(),
    }
    answered.into_inner().unwrap()
}

async fn messages(database: &Path, key: &DataKey) -> Vec<usize> {
    let config = Config {
        database_path: database.to_str().unwrap().to_owned(),
        data_key: Some(key.to_base64()),
        // As a key read from a descriptor leaves it.
        data_key_fd: Some(3),
        database_sealing: true,
        ..Config::default()
    };
    let pool = db::open(&config).await.unwrap();
    let all: Vec<String> = sqlx::query_scalar("SELECT content FROM messages")
        .fetch_all(&pool)
        .await
        .unwrap();
    pool.close().await;
    let number = |text: &String| text.strip_prefix("message ").unwrap().parse().unwrap();
    all.iter().map(number).collect()
}

fn files_under(dir: &Path) -> Vec<PathBuf> {
    let entries = std::fs::read_dir(dir).unwrap();
    let paths = entries.map(|entry| entry.unwrap().path());
    paths
        .flat_map(|path| match path.is_dir() {
            true => files_under(&path),
            false => vec![path],
        })
        .collect()
}

/// Every file that the copy keeps, its journal and its databases, holds nothing that says something.
fn nothing_is_readable(space: &Space, key: &DataKey) {
    let key = key.to_base64();
    let words: [&[u8]; 4] = [b"message ", b"owner", b"SQLite format 3", key.as_bytes()];
    let files = files_under(&space.dir.join("copy"));
    let mut bytes = 0;
    for path in &files {
        let content = match std::fs::read(path) {
            // The copier goes on, and puts files that it is done with away.
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
            content => content.unwrap(),
        };
        bytes += content.len();
        for word in words {
            let found = content.windows(word.len()).any(|part| part == word);
            let word = String::from_utf8_lossy(word);
            assert!(!found, "{word:?} is in {}", path.display());
        }
    }
    assert!(bytes > 1 << 20, "only {bytes} bytes in {files:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_that_reads_nothing_has_all_that_was_answered() {
    let (space, key) = sealed("slimm-second-place-sealed");
    let server = space.start();
    let owner = register(&server).await;
    let answered = killed_while_writing(server, &owner, 0).await;

    nothing_is_readable(&space, &key);
    let at_copy = space.files_at_copy("slimm.db");
    assert_eq!(state_of(&at_copy).unwrap(), FileState::Sealed);
    let without = plain(&at_copy).await;
    let read = sqlx::query("SELECT count(*) FROM messages").fetch_one(&without);
    assert!(read.await.is_err(), "it was read without the key");
    without.close().await;
    let there = messages(&at_copy, &key).await;
    let once: BTreeSet<_> = there.iter().copied().collect();
    assert_eq!(there.len(), once.len(), "one is there twice");
    assert!(answered.is_subset(&once), "{answered:?} and only {once:?}");

    // Its host is gone with all it had, and the next one begins with what the copy has.
    std::fs::remove_dir_all(space.dir.join("data")).unwrap();
    std::fs::create_dir(space.dir.join("data")).unwrap();
    let mut server = space.start();
    assert_eq!(state_of(&space.database()).unwrap(), FileState::Sealed);
    assert_eq!(send(&server, &owner, 1_000_000).await, 200);
    server.stop();
    nothing_is_readable(&space, &key);
    let now: BTreeSet<_> = messages(&space.files_at_copy("slimm.db"), &key)
        .await
        .into_iter()
        .collect();
    assert!(answered.is_subset(&now) && now.contains(&1_000_000));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_start_without_the_key_or_with_another_leaves_the_copy_as_it_is() {
    let (mut space, key) = sealed("slimm-second-place-other-key");
    let server = space.start();
    let owner = register(&server).await;
    assert_eq!(send(&server, &owner, 0).await, 200);
    server.kill();

    let own = space.settings.clone();
    let other = key_file(space.dir.join("other"), &DataKey::ephemeral());
    for settings in [vec![], vec![own[0].clone(), other]] {
        space.settings = settings;
        let ended = space.command().output().unwrap();
        assert!(!ended.status.success(), "it served");
        let said = String::from_utf8_lossy(&ended.stderr).into_owned();
        assert!(!said.contains(&key.to_base64()), "{said}");
    }
    space.settings = own;
    let server = space.start();
    assert_eq!(send(&server, &owner, 1).await, 200);
    server.kill();
    let there = messages(&space.files_at_copy("slimm.db"), &key).await;
    assert_eq!(there, [0, 1]);
}
