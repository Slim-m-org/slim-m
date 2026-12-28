// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A connection the server ends gets a close frame. Behind a TLS proxy an app hears of the end by
//! nothing else, and one that did not showed "online" for up to a minute after a restart.

use std::net::SocketAddr;
use std::time::{Duration, Instant};

use futures_util::StreamExt;
use slimm_server::serve::{Limits, serve_without_sleep};
use slimm_server::store::Store;
use tokio::net::TcpListener;
use tokio::sync::oneshot;
use tokio::task::JoinHandle;
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::Message as WsMessage;

use crate::support;
use support::ws::{Client, connect, ticket_only, user_ticket_and_id};

/// "Service Restart": the app may come back.
const RESTART: u16 = 1012;
const POLICY: u16 = 1008;
const DRAIN: Duration = Duration::from_secs(8);

struct Running {
    addr: SocketAddr,
    stop: oneshot::Sender<()>,
    ended: JoinHandle<()>,
}

impl Running {
    /// How long the server took to stop.
    async fn stop(self) -> Duration {
        let begun = Instant::now();
        self.stop.send(()).unwrap();
        self.ended.await.unwrap();
        begun.elapsed()
    }
}

async fn run(store: Store) -> Running {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let app = support::app::router(store);
    let (stop, stopped) = oneshot::channel();
    let limits = Limits {
        header_timeout: Duration::from_secs(30),
        write_timeout: Duration::from_secs(30),
        max_connections: 64,
        drain_timeout: DRAIN,
    };
    let ended = tokio::spawn(async move {
        let stopped = async {
            let _ = stopped.await;
        };
        let ends = (stopped, std::future::ready(()));
        serve_without_sleep(listener, app, ends, limits)
            .await
            .unwrap();
    });
    Running { addr, stop, ended }
}

/// The code of the close frame; `None` for a connection that ended without one.
async fn close_code(ws: &mut Client) -> Option<u16> {
    let ended = async {
        loop {
            match ws.next().await {
                None | Some(Err(_)) => return None,
                Some(Ok(WsMessage::Close(frame))) => return frame.map(|frame| frame.code.into()),
                Some(Ok(_)) => {}
            }
        }
    };
    tokio::time::timeout(Duration::from_secs(10), ended)
        .await
        .expect("the connection stayed open")
}

#[tokio::test]
async fn a_server_that_stops_says_goodbye_to_everybody() {
    let (store, _guard) = support::new_store("slimm-ws-goodbye").await;
    let server = run(store.clone()).await;
    let mut apps = Vec::new();
    for name in ["alice", "bob", "carol"] {
        let ticket = ticket_only(&store, name).await;
        apps.push(connect(server.addr, &ticket).await);
    }
    // One that has not said who it is must not hold the server until its deadline.
    let (mut silent, _) = connect_async(format!("ws://{}/ws", server.addr))
        .await
        .unwrap();

    let took = server.stop().await;
    assert!(took < DRAIN / 2, "the stop took {took:?}");
    for app in apps.iter_mut().chain([&mut silent]) {
        assert_eq!(close_code(app).await, Some(RESTART));
    }
}

#[tokio::test]
async fn an_app_that_stopped_reading_does_not_hold_the_stop() {
    let (store, _guard) = support::new_store("slimm-ws-goodbye-deaf").await;
    let server = run(store.clone()).await;
    let ticket = ticket_only(&store, "alice").await;
    let _deaf = connect(server.addr, &ticket).await;
    let took = server.stop().await;
    assert!(took < DRAIN / 2, "the stop took {took:?}");
}

#[tokio::test]
async fn a_session_that_was_signed_out_hears_that_it_is_over() {
    let (store, _guard) = support::new_store("slimm-ws-goodbye-revoked").await;
    let state = support::app::state(store.clone());
    let hub = state.hub.clone();
    let addr = support::ws::serve(state).await;
    let (ticket, user_id) = user_ticket_and_id(&store, "alice").await;
    let mut ws = connect(addr, &ticket).await;
    hub.publish(slimm_server::hub::Event::AccountSessionsRevoked {
        user_id,
        kept: None,
    });
    assert_eq!(close_code(&mut ws).await, Some(POLICY));
}
