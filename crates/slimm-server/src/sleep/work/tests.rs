// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The counts belong to the process, so these rely on nextest giving every test its own.

use super::*;

fn counts(may_park: bool) -> Counts {
    super::counts(Terms {
        may_park,
        quiet: QUIET,
    })
}

async fn quiet() {
    tokio::time::advance(QUIET).await;
}

#[tokio::test(start_paused = true)]
async fn the_quiet_time_begins_when_the_last_connection_ends() {
    begin(false);
    assert_eq!(counts(false).because, ["not_quiet_yet"]);
    tokio::time::advance(QUIET - Duration::from_millis(1)).await;
    assert_eq!(counts(false).because, ["not_quiet_yet"]);
    tokio::time::advance(Duration::from_millis(1)).await;
    assert!(counts(false).because.is_empty());

    let here = connection();
    quiet().await;
    assert_eq!(counts(false).because, ["connections"]);
    drop(here);
    assert_eq!(counts(false).because, ["not_quiet_yet"]);
    quiet().await;
    assert!(counts(false).because.is_empty());
}

#[tokio::test(start_paused = true)]
async fn behind_the_door_only_somebody_known_begins_the_quiet_time_anew() {
    begin(false);
    quiet().await;
    let stranger = connection();
    let _link = stranger.link();
    assert_eq!(counts(false).because, ["connections"]);
    drop(stranger);
    assert!(counts(false).because.is_empty());

    let member = connection();
    member.link().used_by_somebody();
    drop(member);
    assert_eq!(counts(false).because, ["not_quiet_yet"]);
}

#[tokio::test(start_paused = true)]
async fn after_a_sleep_there_is_nothing_to_wait_out_until_somebody_comes() {
    begin(true);
    assert!(counts(false).because.is_empty());
    drop(connection());
    assert_eq!(counts(false).because, ["not_quiet_yet"]);
}

#[tokio::test(start_paused = true)]
async fn a_task_counts_from_its_spawn_to_its_end_also_when_it_panics() {
    begin(true);
    let (go, gone) = tokio::sync::oneshot::channel::<()>();
    let works = spawn("pushes", async move {
        let _ = gone.await;
    });
    let falls = spawn("export", async { panic!("on purpose") });
    assert_eq!(
        counts(false).because,
        ["export", "pushes"],
        "before either ran"
    );
    assert!(falls.await.is_err());
    assert_eq!(counts(false).because, ["pushes"]);
    go.send(()).unwrap();
    works.await.unwrap();
    assert!(counts(false).because.is_empty());
}

#[tokio::test(start_paused = true)]
async fn an_aborted_task_no_longer_counts() {
    begin(true);
    let works = spawn("pushes", std::future::pending::<()>());
    works.abort();
    assert!(works.await.is_err());
    assert!(counts(false).because.is_empty());
}

#[tokio::test(start_paused = true)]
async fn what_memory_keeps_counts_until_the_later_end() {
    begin(true);
    keep_for("private_answers", Duration::from_secs(900));
    tokio::time::advance(Duration::from_secs(600)).await;
    keep_for("private_answers", Duration::from_secs(900));
    keep_for("private_answers", Duration::from_secs(120));
    tokio::time::advance(Duration::from_secs(899)).await;
    assert_eq!(counts(false).because, ["private_answers"]);
    tokio::time::advance(Duration::from_secs(1)).await;
    assert!(counts(false).because.is_empty());
}

#[tokio::test(start_paused = true)]
async fn no_pass_begins_while_the_server_decides() {
    begin(true);
    let closing = close().await.expect("no pass runs");
    assert!(close().await.is_none(), "one decision at a time");
    let waits = tokio::spawn(async { drop(pass().await) });
    tokio::time::sleep(Duration::from_secs(3600)).await;
    assert!(!waits.is_finished());
    drop(closing);
    waits.await.unwrap();
    assert!(
        close().await.is_some(),
        "the door opens again for the next time"
    );
}

#[tokio::test(start_paused = true)]
async fn closing_waits_for_the_pass_that_runs_but_not_for_long() {
    begin(true);
    let running = pass().await;
    let closes = tokio::spawn(close());
    tokio::time::sleep(Duration::from_millis(500)).await;
    drop(running);
    let closing = closes.await.unwrap();
    assert!(closing.is_some());
    drop(closing);

    let _long = pass().await;
    assert!(close().await.is_none(), "a long pass is waited for awake");
    drop(pass().await);
}

#[tokio::test(start_paused = true)]
async fn a_socket_the_door_keeps_does_not_hold_the_server_awake_when_it_may_park() {
    begin(true);
    let app = connection();
    app.link().park_on_sleep();
    app.link().park_on_sleep();
    assert_eq!(counts(false).because, ["connections"]);
    assert!(
        counts(true).because.is_empty(),
        "taking a socket up is no visit"
    );

    used();
    assert_eq!(counts(true).because, ["not_quiet_yet"]);
    quiet().await;
    assert!(counts(true).because.is_empty());

    let other = connection();
    assert_eq!(counts(true).because, ["connections"]);
    drop(other);
    quiet().await;
    drop(app);
    assert_eq!(counts(true).parkable, 0);
    assert!(
        counts(true).because.is_empty(),
        "the door says when an app has left"
    );
}

#[tokio::test(start_paused = true)]
async fn no_pass_begins_and_no_sleep_until_the_sockets_are_back() {
    begin(true);
    expect_sockets();
    let pass = tokio::spawn(pass());
    tokio::time::advance(Duration::from_secs(1)).await;
    assert!(!pass.is_finished());
    assert!(close().await.is_none());
    sockets_are_back();
    drop(pass.await.unwrap());
    assert!(close().await.is_some());
}

#[tokio::test(start_paused = true)]
async fn it_is_settled_once_the_sockets_and_the_tasks_are_gone() {
    begin(true);
    let app = connection();
    app.link().park_on_sleep();
    let writes = task("last_online");
    let settled = tokio::spawn(settled());
    drop(app);
    tokio::time::advance(Duration::from_millis(1)).await;
    assert!(!settled.is_finished());
    drop(writes);
    settled.await.unwrap();
}
