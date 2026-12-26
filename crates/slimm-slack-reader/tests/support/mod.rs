// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#![allow(dead_code)]

use std::path::PathBuf;
use std::sync::Arc;

use slimm_slack_reader::{Broken, Origins, Reading, SlackSource, Summary, read};

/// A folder of its own for one export and its index.
pub struct Place(PathBuf);

impl Drop for Place {
    fn drop(&mut self) {
        std::fs::remove_dir_all(&self.0).ok();
    }
}

impl Place {
    pub fn new() -> Self {
        let path = std::env::temp_dir().join(format!("slimm-slack-{}", uuid::Uuid::now_v7()));
        std::fs::create_dir(&path).unwrap();
        Self(path)
    }

    async fn read_as(&self, name: &str, zip: &[u8], most: u64) -> Result<Summary, Broken> {
        let (path, index) = (self.0.join("export.zip"), self.0.join("index"));
        std::fs::write(&path, zip).unwrap();
        let reading = Reading {
            zip: path,
            index,
            file_name: name.to_owned(),
            most,
            has_room: Arc::new(|| true),
            done: Arc::default(),
            all: Arc::default(),
        };
        read(reading).await
    }

    pub async fn read(&self, zip: &[u8], most: u64) -> Result<Summary, Broken> {
        self.read_as("export.zip", zip, most).await
    }

    pub async fn open(&self, name: &str, zip: &[u8]) -> (Summary, SlackSource) {
        let summary = self.read_as(name, zip, 1 << 40).await.unwrap();
        let source = SlackSource::open(&self.0.join("index"), &Origins::default()).await;
        (summary, source.unwrap().unwrap())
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
