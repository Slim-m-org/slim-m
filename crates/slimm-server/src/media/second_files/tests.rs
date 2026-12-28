// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! All files of a Space that came in, sent through a made-up copier.

use std::io::{Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};

use log_core::{FileAnswer, FileAsk, FileReply, FileSay, SpaceId, Version};

use super::*;
use crate::media::{LedgerChange, Placement};

/// What it was given, and the names it does not take now.
#[derive(Default)]
struct Copier {
    kept: Vec<String>,
    refuses: Vec<String>,
}

fn next_ask(line: &mut UnixStream) -> FileAsk {
    let mut len = [0; 4];
    line.read_exact(&mut len).unwrap();
    let mut head = vec![0; u32::from_be_bytes(len) as usize];
    line.read_exact(&mut head).unwrap();
    serde_json::from_slice(&head).unwrap()
}

fn answer(mut line: UnixStream, copier: &Mutex<Copier>) {
    let FileSay::Keep { file, .. } = next_ask(&mut line).ask else {
        panic!("only files to keep are expected");
    };
    loop {
        let FileSay::Part(part) = next_ask(&mut line).ask else {
            panic!("no part of the file");
        };
        line.read_exact(&mut vec![0; part.len as usize]).unwrap();
        if !part.more {
            break;
        }
    }
    let mut copier = copier.lock().unwrap();
    let name = file.file.as_str().to_owned();
    let answer = match copier.refuses.contains(&name) {
        true => FileReply::Refused { detail: None },
        false => FileReply::Kept,
    };
    copier.kept.push(name);
    let said = FileAnswer {
        v: Version::default(),
        id: 1,
        answer,
    };
    line.write_all(&log_copy::wire::head(&said).unwrap())
        .unwrap();
}

#[tokio::test]
async fn all_files_are_sent_and_after_a_failure_only_what_the_store_lacks() {
    let dir = std::env::temp_dir().join(format!("slimm-send-all-{}", uuid::Uuid::now_v7()));
    std::fs::create_dir_all(dir.join("avatars")).unwrap();
    let copier = Arc::new(Mutex::new(Copier::default()));
    let socket = dir.join("copier.sock");
    let listener = UnixListener::bind(&socket).unwrap();
    let there = copier.clone();
    std::thread::spawn(move || {
        for line in listener.incoming() {
            let (line, there) = (line.unwrap(), there.clone());
            std::thread::spawn(move || answer(line, &there));
        }
    });
    let config = crate::config::Config {
        database_path: dir.join("slimm.db").to_str().unwrap().to_owned(),
        ..Default::default()
    };
    let store = Store::new(crate::db::open(&config).await.unwrap());
    let all = PASS as usize + 20;
    for n in 0..all {
        let placement = Placement {
            stored_name: format!("{n}.sealed"),
            stored_size: 1,
            stored_sha256: sha2::Digest::finalize(<sha2::Sha256 as sha2::Digest>::new_with_prefix(
                n.to_string(),
            ))
            .into(),
        };
        let name = n.to_string();
        // One is written down but was lost before.
        if n != 7 {
            std::fs::write(dir.join("avatars").join(&placement.stored_name), &name).unwrap();
        }
        let placed = LedgerChange::ProfilePlaced { name, placement };
        store.apply_ledger_change(placed).await.unwrap();
    }
    let files = Files {
        socket,
        space: SpaceId::new("one").unwrap(),
    };
    let files = SecondFiles::new(files, store.clone(), &dir);

    copier.lock().unwrap().refuses = vec!["3.sealed".to_owned()];
    assert!(files.send_all().await.is_err());
    let first = std::mem::take(&mut *copier.lock().unwrap()).kept;
    let missing = store.second_files_missing(i64::MAX).await.unwrap();
    assert!(missing.contains(&"3.sealed".to_owned()));
    assert_eq!(missing.len() + first.len(), all + 1);

    files.send_all().await.unwrap();
    let second = std::mem::take(&mut *copier.lock().unwrap()).kept;
    assert_eq!(second.len(), missing.len() - 1);
    let missing = store.second_files_missing(i64::MAX).await.unwrap();
    assert_eq!(missing, ["7.sealed"]);
    std::fs::remove_dir_all(&dir).unwrap();
}
