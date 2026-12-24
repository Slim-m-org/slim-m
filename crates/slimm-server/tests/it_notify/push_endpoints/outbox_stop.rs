// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A stop gives open writes and pushes under way one limit together.

use std::net::SocketAddr;
use std::time::{Duration, Instant};

use slimm_server::push::outbox;
use slimm_server::serve::{Limits, serve_with_limits};
use tokio::io::AsyncWriteExt;
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::oneshot;
use tokio::task::JoinHandle;

use crate::push_endpoints::harness::{WAIT_TIMEOUT, wait_until};
use crate::push_endpoints::outbox::{World, now_ms, world};

const LIMIT: Duration = Duration::from_secs(2);

struct Running {
    addr: SocketAddr,
    stop: oneshot::Sender<()>,
    ended: JoinHandle<()>,
}

impl Running {
    /// How long it took.
    async fn stop(self) -> Duration {
        let begun = Instant::now();
        self.stop.send(()).unwrap();
        self.ended.await.unwrap();
        begun.elapsed()
    }
}

async fn serve(world: &World, limit: Duration) -> Running {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let app = slimm_server::http::router(world.state.clone());
    let push = world.state.push.clone();
    let (stop, stopped) = oneshot::channel();
    let limits = Limits {
        header_timeout: Duration::from_secs(30),
        write_timeout: Duration::from_secs(30),
        max_connections: 8,
        drain_timeout: limit,
    };
    let ended = tokio::spawn(async move {
        let stopped = async {
            let _ = stopped.await;
        };
        let served = serve_with_limits(listener, app, (stopped, push.finish_up()), limits);
        served.await.unwrap();
    });
    Running { addr, stop, ended }
}

/// The head of a message and the start of its body, whose rest never comes.
async fn begin_a_write(world: &World, addr: SocketAddr) -> TcpStream {
    let mut caller = TcpStream::connect(addr).await.unwrap();
    let head = format!(
        "POST /channels/{}/messages HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {}\r\n\
         Content-Type: application/json\r\nContent-Length: 100\r\n\r\n{{",
        world.channel, world.alice.0
    );
    caller.write_all(head.as_bytes()).await.unwrap();
    tokio::time::sleep(Duration::from_millis(200)).await;
    caller
}

#[tokio::test]
async fn a_stop_with_both_busy_ends_in_time_and_loses_no_push() {
    let world = world().await;
    let server = serve(&world, LIMIT).await;
    world.relay.answer_after(Duration::from_secs(60));
    world.send("Tea?").await;
    assert!(wait_until(|| world.relay.attempt_count() == 1, WAIT_TIMEOUT).await);
    let _held = begin_a_write(&world, server.addr).await;
    let took = server.stop().await;
    assert!(LIMIT <= took && took < LIMIT * 3 / 2, "{took:?}");
    assert_eq!(world.waiting().await, 1);

    world.relay.answer_after(Duration::ZERO);
    let next = world.next_server();
    outbox::pass(&next, now_ms() + 1).await.unwrap();
    world.settles().await;
    assert_eq!(world.tokens(), ["bobs-token"]);
}

/// Its row is all the next start needs, so there is nothing to wait eight seconds for.
#[tokio::test]
async fn a_relay_that_does_not_answer_holds_a_stop_for_a_second_only() {
    let world = world().await;
    let server = serve(&world, Duration::from_secs(8)).await;
    world.relay.answer_after(Duration::from_secs(60));
    world.send("Tea?").await;
    assert!(wait_until(|| world.relay.attempt_count() == 1, WAIT_TIMEOUT).await);
    let took = server.stop().await;
    let second = Duration::from_secs(1);
    assert!(second <= took && took < 2 * second, "{took:?}");
    assert_eq!(world.waiting().await, 1);

    world.relay.answer_after(Duration::ZERO);
    let next = world.next_server();
    outbox::pass(&next, now_ms() + 1).await.unwrap();
    world.settles().await;
    assert_eq!(world.tokens(), ["bobs-token"]);
}

/// The next start then has nothing to repeat.
#[tokio::test]
async fn a_stop_lets_a_push_under_way_end() {
    let world = world().await;
    let server = serve(&world, LIMIT).await;
    world.relay.answer_after(Duration::from_millis(300));
    world.send("Tea?").await;
    assert!(wait_until(|| world.relay.attempt_count() == 1, WAIT_TIMEOUT).await);
    let took = server.stop().await;
    assert!(took < LIMIT, "{took:?}");
    assert_eq!((world.relay.call_count(), world.waiting().await), (1, 0));
}

#[tokio::test]
async fn a_stopping_server_begins_nothing_that_waits() {
    let world = world().await;
    let of_alice = slimm_server::store::Wake::by(world.alice.1);
    world.left("Tea?", of_alice).await;
    assert!(serve(&world, LIMIT).await.stop().await < LIMIT);
    world.wake_up().await;
    assert_eq!((world.relay.attempt_count(), world.waiting().await), (0, 1));
}
