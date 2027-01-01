// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A server that stops tells its bots, so none of them waits out a silent connection.

use std::time::Duration;

use slimm_server::serve::{Limits, serve_without_sleep};
use tokio::net::TcpListener;
use tokio::sync::oneshot;

use super::socket::{EVERYTHING, Live};
use super::world::World;

/// Discord's "reconnect now".
const RECONNECT: u64 = 7;

#[tokio::test]
async fn a_server_that_stops_tells_its_bots_to_come_back() {
    let world = World::start("goodbye").await;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let router = world.app.router.clone();
    let (stop, stopped) = oneshot::channel::<()>();
    let drain = Duration::from_secs(8);
    let limits = Limits {
        header_timeout: Duration::from_secs(30),
        write_timeout: Duration::from_secs(30),
        max_connections: 64,
        drain_timeout: drain,
    };
    let ended = tokio::spawn(async move {
        let stopped = async {
            let _ = stopped.await;
        };
        serve_without_sleep(listener, router, (stopped, async {}), limits)
            .await
            .unwrap();
    });
    let mut signed_in = Live::open(addr, "").await;
    signed_in.identify(&world.bot, EVERYTHING).await;
    signed_in.next("GUILD_CREATE").await;
    // One that has not said who it is must not be left hanging either.
    let mut silent = Live::open(addr, "").await;

    let begun = std::time::Instant::now();
    stop.send(()).unwrap();
    for live in [&mut signed_in, &mut silent] {
        live.op(RECONNECT).await;
        assert_eq!(live.frame().await, None);
        assert_eq!(live.closed, Some(4000));
    }
    ended.await.unwrap();
    assert!(begun.elapsed() < drain / 2);
}
