// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A body with files as Discord takes it: `payload_json` and `files[n]`.

use axum::body::Bytes;
use axum::http::{HeaderMap, header};
use serde_json::Value;

pub struct File {
    /// The number in `files[n]`.
    pub at: u64,
    pub name: String,
    pub bytes: Vec<u8>,
}

#[derive(Default)]
pub struct Form {
    pub json: Value,
    pub files: Vec<File>,
}

fn find(all: &[u8], part: &[u8], from: usize) -> Option<usize> {
    let found = all.get(from..)?.windows(part.len()).position(|w| w == part);
    found.map(|at| at + from)
}

/// `name="..."` out of a part's header.
fn value_of(head: &str, name: &str) -> Option<String> {
    let start = head.find(&format!("{name}=\""))? + name.len() + 2;
    let end = head[start..].find('"')? + start;
    Some(head[start..end].to_owned())
}

pub fn read(headers: &HeaderMap, body: &Bytes) -> Option<Form> {
    let kind = headers.get(header::CONTENT_TYPE)?.to_str().ok()?;
    let Some((_, boundary)) = kind.split_once("boundary=") else {
        let json = serde_json::from_slice(body).ok()?;
        return Some(Form {
            json,
            files: Vec::new(),
        });
    };
    let line = format!("--{}", boundary.trim_matches('"')).into_bytes();
    let mut form = Form::default();
    let mut at = find(body, &line, 0)? + line.len();
    while let Some(next) = find(body, &line, at) {
        let part = body.get(at + 2..next.checked_sub(2)?)?;
        at = next + line.len();
        let split = find(part, b"\r\n\r\n", 0)?;
        let head = String::from_utf8_lossy(&part[..split]).into_owned();
        let bytes = &part[split + 4..];
        let name = value_of(&head, " name")?;
        if name == "payload_json" {
            form.json = serde_json::from_slice(bytes).ok()?;
        } else if let Some(n) = name.strip_prefix("files[") {
            form.files.push(File {
                at: n.trim_end_matches(']').parse().ok()?,
                name: value_of(&head, "filename").unwrap_or_else(|| "file".into()),
                bytes: bytes.to_vec(),
            });
        }
    }
    Some(form)
}
