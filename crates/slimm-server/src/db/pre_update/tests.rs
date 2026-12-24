// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use std::collections::BTreeSet;
use std::os::unix::fs::PermissionsExt;

use sqlx::sqlite::SqliteConnectOptions;

use super::*;

const PLENTY: fn(&Path) -> Option<u64> = |_| Some(u64::MAX);
const NONE: fn(&Path) -> Option<u64> = |_| Some(1024);

/// A database of its own in a folder that goes with it.
struct Rig {
    dir: PathBuf,
    config: Config,
    pool: SqlitePool,
}

impl Drop for Rig {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

fn steps(upto: usize) -> Migrator {
    let mut all = sqlx::migrate!("./migrations");
    all.migrations = all.iter().take(upto).cloned().collect();
    all
}

fn total() -> usize {
    sqlx::migrate!("./migrations").iter().count()
}

async fn rig(applied: usize) -> Rig {
    let dir = std::env::temp_dir().join(format!("slimm-precopy-{}", uuid::Uuid::now_v7()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("slimm.db");
    let options = SqliteConnectOptions::new()
        .filename(&path)
        .create_if_missing(true)
        .journal_mode(sqlx::sqlite::SqliteJournalMode::Wal);
    let pool = SqlitePool::connect_with(options).await.unwrap();
    steps(applied).run(&pool).await.unwrap();
    let config = Config {
        database_path: path.to_str().unwrap().to_owned(),
        ..Config::default()
    };
    Rig { dir, config, pool }
}

impl Rig {
    fn folder(&self) -> PathBuf {
        self.dir.join(FOLDER)
    }

    fn names(&self) -> BTreeSet<String> {
        let entries = std::fs::read_dir(self.folder()).into_iter().flatten();
        let name = |entry: std::io::Result<std::fs::DirEntry>| entry.unwrap().file_name();
        entries
            .map(|entry| name(entry).into_string().unwrap())
            .collect()
    }

    /// An update to the first `upto` steps, with the copy before it.
    async fn update(&self, upto: usize, free: fn(&Path) -> Option<u64>) -> anyhow::Result<()> {
        let to = steps(upto);
        run(&self.pool, &self.config, &to, free).await?;
        Ok(to.run(&self.pool).await?)
    }

    fn put(&self, name: &str) {
        folder::create(&self.folder()).unwrap();
        std::fs::write(self.folder().join(name), b"a copy").unwrap();
    }
}

#[tokio::test]
async fn the_copy_and_its_folder_are_for_the_server_alone() {
    let rig = rig(total() - 1).await;
    rig.update(total(), PLENTY).await.unwrap();

    let names = rig.names();
    assert_eq!(names.len(), 1, "{names:?}");
    let copy = rig.folder().join(names.first().unwrap());
    let mode = |path: &Path| std::fs::metadata(path).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode(&copy), 0o600);
    assert_eq!(mode(&rig.folder()), 0o700);
}

#[tokio::test]
async fn without_room_the_update_goes_on_and_the_admins_are_told_until_a_copy_works() {
    let rig = rig(total() - 2).await;
    rig.update(total() - 1, NONE).await.unwrap();
    assert_eq!(rig.names(), BTreeSet::from([SKIPPED.to_owned()]));
    let told = skipped_problem(&rig.dir).unwrap();
    assert!(told.contains("not enough room"), "{told}");

    rig.update(total(), PLENTY).await.unwrap();
    assert_eq!(skipped_problem(&rig.dir), None);
}

#[tokio::test]
async fn a_required_copy_that_cannot_be_made_stops_the_update() {
    let mut rig = rig(total() - 1).await;
    rig.config.pre_update_copy = PreUpdateCopy::Required;

    let stopped = rig.update(total(), NONE).await.unwrap_err();

    assert!(
        format!("{stopped:#}").contains("did not run"),
        "{stopped:#}"
    );
    assert!(pending(&rig.pool, &steps(total())).await.unwrap().is_some());
    assert_eq!(rig.names(), BTreeSet::new());
}

#[tokio::test]
async fn switched_off_there_is_no_copy() {
    let mut rig = rig(total() - 1).await;
    rig.config.pre_update_copy = PreUpdateCopy::Off;
    rig.update(total(), PLENTY).await.unwrap();
    assert_eq!(rig.names(), BTreeSet::new());
}

#[tokio::test]
async fn only_the_newest_two_stay() {
    let rig = rig(total() - 3).await;
    for upto in [total() - 2, total() - 1, total()] {
        rig.update(upto, PLENTY).await.unwrap();
    }
    let kept = folder::copies(&rig.folder());
    let kept_for: Vec<usize> = kept.iter().map(|copy| copy.steps).collect();
    assert_eq!(rig.names().len(), 2);
    assert_eq!(
        BTreeSet::from_iter(kept_for),
        BTreeSet::from([total() - 1, total()])
    );
}

#[tokio::test]
async fn an_update_begun_again_keeps_the_copy_from_before_it() {
    let rig = rig(total() - 2).await;
    run(&rig.pool, &rig.config, &steps(total()), PLENTY)
        .await
        .unwrap();
    let first = rig.names();
    steps(total() - 1).run(&rig.pool).await.unwrap();

    rig.update(total(), PLENTY).await.unwrap();

    assert_eq!(rig.names(), first);
}

#[tokio::test]
async fn going_back_and_updating_again_takes_a_fresh_copy_in_place_of_the_old_one() {
    let rig = rig(total() - 1).await;
    let step = pending(&rig.pool, &steps(total()))
        .await
        .unwrap()
        .unwrap()
        .from;
    let stale = format!("slimm-step{step:04}-for{}-20990101T000000Z.db", total());
    rig.put(&stale);

    run(&rig.pool, &rig.config, &steps(total()), PLENTY)
        .await
        .unwrap();

    let names = rig.names();
    assert!(names.len() == 1 && !names.contains(&stale), "{names:?}");
}

#[tokio::test]
async fn old_copies_and_abandoned_halves_are_deleted_by_time() {
    let rig = rig(total()).await;
    let fresh = folder::name(1, 1);
    rig.put("slimm-step0001-for1-20000101T000000Z.db");
    rig.put("slimm-step0002-for2-20000101T000000Z.db.partial");
    rig.put(&fresh);
    rig.put("notes.txt");

    folder::expire(&rig.folder(), 14);

    assert_eq!(rig.names(), BTreeSet::from([fresh, "notes.txt".to_owned()]));
}

#[tokio::test]
async fn a_database_this_version_would_refuse_is_not_copied() {
    let rig = rig(total()).await;
    let fewer = steps(total() - 1);
    assert!(pending(&rig.pool, &fewer).await.unwrap().is_none());
}
