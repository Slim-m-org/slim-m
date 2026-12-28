// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#![allow(dead_code)]

use std::path::PathBuf;
use std::sync::Arc;

use slimm_discord::ids::Snowflake;
use slimm_slack_reader::{Broken, Held, IndexPlace, Origins, Reading, SlackSource, Summary, read};

/// A folder of its own for one export and its index, and what is known from earlier ones.
pub struct Place(PathBuf, pub Vec<Held>);

impl Drop for Place {
    fn drop(&mut self) {
        std::fs::remove_dir_all(&self.0).ok();
    }
}

impl Place {
    pub fn new() -> Self {
        let path = std::env::temp_dir().join(format!("slimm-slack-{}", uuid::Uuid::now_v7()));
        std::fs::create_dir(&path).unwrap();
        Self(path, Vec::new())
    }

    async fn read_as(&self, name: &str, zip: &[u8], most: u64) -> Result<Summary, Broken> {
        let (path, index) = (self.0.join("export.zip"), self.0.join("index"));
        std::fs::write(&path, zip).unwrap();
        let reading = Reading {
            zip: path,
            index: IndexPlace::at(index),
            file_name: name.to_owned(),
            most,
            has_room: Arc::new(|| true),
            done: Arc::default(),
            all: Arc::default(),
        };
        read(reading, futures_util::stream::iter([Ok(self.1.clone())])).await
    }

    pub async fn read(&self, zip: &[u8], most: u64) -> Result<Summary, Broken> {
        self.read_as("export.zip", zip, most).await
    }

    pub async fn open(&self, name: &str, zip: &[u8]) -> (Summary, SlackSource) {
        let summary = self.read_as(name, zip, 1 << 40).await.unwrap();
        let source =
            SlackSource::open(&IndexPlace::at(self.0.join("index")), &Origins::default()).await;
        (summary, source.unwrap().unwrap())
    }

    async fn index(&self) -> sqlx::SqlitePool {
        let path = self.0.join("index");
        let options = sqlx::sqlite::SqliteConnectOptions::new().filename(path);
        sqlx::SqlitePool::connect_with(options).await.unwrap()
    }

    /// What the export that was read last would leave in a Space.
    pub async fn numbers(&self) -> Vec<Held> {
        let rows: Vec<(i64, i64, bool)> = sqlx::query_as(
            "SELECT number, head, 0 FROM messages UNION ALL SELECT number, head, 1 FROM threads",
        )
        .fetch_all(&self.index().await)
        .await
        .unwrap();
        let held = rows.into_iter().map(|(number, channel, is_thread)| Held {
            number: Snowflake(number as u64),
            channel: Snowflake(channel as u64),
            is_thread,
        });
        held.collect()
    }

    /// How many pins have the time the channel's own list says.
    pub async fn pins(&self) -> i64 {
        let sql = "SELECT COUNT(*) FROM pins JOIN messages USING (number) WHERE at = 1700000009000";
        let index = self.index().await;
        sqlx::query_scalar(sql).fetch_one(&index).await.unwrap()
    }

    pub fn files(&self) -> Vec<String> {
        let files = std::fs::read_dir(&self.0).unwrap();
        let mut names: Vec<_> = files
            .map(|f| f.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        names
    }
}
