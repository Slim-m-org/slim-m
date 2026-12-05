// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An upload refused before its body is read still lets the sender finish, over a real socket, the
//! way a proxy in front keeps writing it: the refusal arrives and the connection stays usable.

use std::time::Duration;

use slimm_server::permissions::Permissions;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use uuid::Uuid;

use crate::attachments::fixtures::*;

const BODY_BYTES: usize = 1024 * 1024;

/// Reads one response head and its `Content-Length` body; `None` once the server hung up.
async fn read_response(socket: &mut TcpStream) -> Option<String> {
    let mut seen = Vec::new();
    let mut byte = [0u8; 1];
    while !seen.ends_with(b"\r\n\r\n") {
        match socket.read(&mut byte).await {
            Ok(1) => seen.push(byte[0]),
            _ => return None,
        }
    }
    let head = String::from_utf8_lossy(&seen).into_owned();
    let length: usize = head
        .lines()
        .find_map(|line| {
            line.to_ascii_lowercase()
                .strip_prefix("content-length:")
                .map(str::trim)
                .map(str::to_owned)
        })
        .and_then(|value| value.parse().ok())
        .unwrap_or(0);
    let mut body = vec![0u8; length];
    socket.read_exact(&mut body).await.ok()?;
    Some(head)
}

#[tokio::test]
async fn a_part_refused_before_its_body_is_read_is_answered_and_the_connection_kept() {
    let (store, _guard) = new_store().await;
    store
        .create_role(
            "everyone",
            Permissions::VIEW_CHANNEL.union(Permissions::ATTACH_FILES),
            true,
        )
        .await
        .unwrap();
    let app = app_with_media(store.clone(), media_for_test());
    let (token, _) = register(&store, "alice").await;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });

    let mut socket = TcpStream::connect(addr).await.unwrap();
    let head = format!(
        "PUT /attachments/uploads/{}?offset=0 HTTP/1.1\r\nhost: slimm\r\nauthorization: Bearer {token}\r\ncontent-length: {BODY_BYTES}\r\n\r\n",
        Uuid::now_v7()
    );
    socket.write_all(head.as_bytes()).await.unwrap();
    socket.write_all(&vec![7u8; 64 * 1024]).await.unwrap();

    let answer = tokio::time::timeout(Duration::from_secs(10), read_response(&mut socket))
        .await
        .unwrap()
        .expect("the refusal arrives");
    assert!(answer.starts_with("HTTP/1.1 404"), "{answer}");

    socket
        .write_all(&vec![7u8; BODY_BYTES - 64 * 1024])
        .await
        .expect("the server still reads the rest of the body");
    let next =
        format!("GET /version HTTP/1.1\r\nhost: slimm\r\nauthorization: Bearer {token}\r\n\r\n");
    socket.write_all(next.as_bytes()).await.unwrap();
    let again = tokio::time::timeout(Duration::from_secs(10), read_response(&mut socket))
        .await
        .unwrap();
    assert!(
        again.is_some_and(|head| head.starts_with("HTTP/1.1 200")),
        "the connection survives the refusal"
    );
}
