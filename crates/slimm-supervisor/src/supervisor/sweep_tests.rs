// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The volume sweep, the start and create verbs and the readiness refresh against a runtime stand-in.

use std::time::Duration;

use serde_json::json;
use tokio::sync::OwnedMutexGuard;

use super::Supervisor;
use super::fake_runtime::{Docker, serve};
use super::volumes::{BLIND_CHECKS_BEFORE_STOPPING, MIB};

const IMAGE: &str = "ghcr.io/slim-m-org/probe@sha256:0000000000000000000000000000000000000000000000000000000000000000";

fn running(ids: &[&str]) -> Vec<(String, bool)> {
    ids.iter().map(|id| ((*id).to_owned(), true)).collect()
}

fn set(docker: &std::sync::Mutex<Docker>, change: impl FnOnce(&mut Docker)) {
    change(&mut docker.lock().unwrap());
}

/// Holds connector `id`'s measuring lock, as a long walk of its volume does.
async fn measuring(supervisor: &Supervisor, id: &str) -> OwnedMutexGuard<()> {
    let names = supervisor.names(id);
    supervisor.measuring_lock(&names).lock_owned().await
}

#[tokio::test]
async fn connectors_with_a_volume_are_stopped_when_they_cannot_be_measured_for_long() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = running(&["c1"]);
        d.helper_fails = true;
    });
    for _ in 1..BLIND_CHECKS_BEFORE_STOPPING {
        assert!(supervisor.check_volumes().await.is_err());
    }
    assert!(docker.lock().unwrap().stopped.is_empty());
    assert!(supervisor.check_volumes().await.is_err());
    assert_eq!(docker.lock().unwrap().stopped, ["c1"], "fails closed");

    set(&docker, |d| {
        d.helper_fails = false;
        d.sizes.insert("c1".into(), MIB);
        d.stopped.clear();
    });
    assert!(supervisor.check_volumes().await.is_ok());
    set(&docker, |d| d.helper_fails = true);
    assert!(supervisor.check_volumes().await.is_err());
    assert!(
        docker.lock().unwrap().stopped.is_empty(),
        "a measured sweep starts the count again"
    );
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn an_unmeasurable_stopped_connector_does_not_hurry_a_healthy_one_to_its_stop() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = vec![("c1".into(), false), ("c2".into(), true)];
        d.sizes.insert("c2".into(), MIB);
    });
    for _ in 0..BLIND_CHECKS_BEFORE_STOPPING + 1 {
        assert!(supervisor.check_volumes().await.is_err());
    }
    assert!(docker.lock().unwrap().stopped.is_empty());
    set(&docker, |d| {
        d.sizes.remove("c2");
    });
    assert!(supervisor.check_volumes().await.is_err());
    assert!(
        docker.lock().unwrap().stopped.is_empty(),
        "one failed measurement of c2 is one blind check, whatever c1 did"
    );
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn removing_a_connector_also_removes_a_leftover_measuring_helper() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = running(&["c1"]);
        d.leftover_helpers.insert("c1".into());
    });
    supervisor.remove("c1", false).await.unwrap();
    assert!(docker.lock().unwrap().leftover_helpers.is_empty());
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn a_connector_with_no_size_report_is_unmeasured_not_empty() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| d.connectors = running(&["c1"]));
    assert!(supervisor.check_volumes().await.is_err());
    assert_eq!(supervisor.usage("c1").await, None, "no size was invented");
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn a_connector_over_its_allocated_ceiling_is_stopped() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = running(&["c1", "c2"]);
        d.sizes.insert("c1".into(), 512 * MIB);
        d.sizes.insert("c2".into(), MIB);
    });
    supervisor.check_volumes().await.unwrap();
    assert_eq!(docker.lock().unwrap().stopped, ["c1"]);
    assert_eq!(supervisor.usage("c2").await.unwrap().bytes, MIB);
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn one_failing_stop_does_not_spare_the_connectors_after_it() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = running(&["c1", "c2", "c3"]);
        for id in ["c1", "c2", "c3"] {
            d.sizes.insert(id.into(), 512 * MIB);
        }
        d.stop_fails.insert("c1".into());
    });
    assert!(supervisor.check_volumes().await.is_err());
    assert_eq!(docker.lock().unwrap().stopped, ["c2", "c3"]);
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn one_failing_stop_does_not_spare_the_unmeasurable_connectors_after_it() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = running(&["c1", "c2"]);
        d.helper_fails = true;
        d.stop_fails.insert("c1".into());
    });
    for _ in 0..BLIND_CHECKS_BEFORE_STOPPING {
        assert!(supervisor.check_volumes().await.is_err());
    }
    assert_eq!(docker.lock().unwrap().stopped, ["c2"]);
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn start_recreates_a_network_the_runtime_dropped() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = vec![("c1".into(), false)];
        d.sizes.insert("c1".into(), 0);
    });
    let started = supervisor.start("c1").await;
    let requests = docker.lock().unwrap().requests.clone();
    assert!(
        requests.contains(&"POST /networks/create".to_owned()),
        "{started:?} {requests:?}"
    );
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn a_slow_image_pull_does_not_hold_up_stop_or_the_volume_sweep() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = running(&["c1"]);
        d.sizes.insert("c1".into(), MIB);
        d.image_pull_hangs = true;
    });
    let request = serde_json::from_value(json!({"image": IMAGE})).unwrap();
    let creating = tokio::spawn({
        let supervisor = supervisor.clone();
        async move { supervisor.create("c2", request).await }
    });
    tokio::time::sleep(Duration::from_millis(300)).await;
    let free = async {
        supervisor.stop("c1", 1).await.unwrap();
        supervisor.check_volumes().await.unwrap();
    };
    tokio::time::timeout(Duration::from_secs(5), free)
        .await
        .expect("stop and the sweep wait for the pull");
    creating.abort();
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn concurrent_readiness_refreshes_never_share_the_probe_network() {
    let (supervisor, docker, dir) = serve().await;
    let (a, b) = tokio::join!(
        supervisor.refresh_readiness(),
        supervisor.refresh_readiness()
    );
    a.unwrap();
    b.unwrap();
    assert_eq!(docker.lock().unwrap().probes_most, 1);
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn a_start_that_measured_the_volume_starts_the_blind_count_again() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = running(&["c1"]);
        d.helper_fails = true;
    });
    for _ in 0..BLIND_CHECKS_BEFORE_STOPPING {
        assert!(supervisor.check_volumes().await.is_err());
    }
    set(&docker, |d| {
        d.helper_fails = false;
        d.sizes.insert("c1".into(), MIB);
        d.stopped.clear();
    });
    let _ = supervisor.start("c1").await;
    set(&docker, |d| d.helper_fails = true);
    assert!(supervisor.check_volumes().await.is_err());
    assert!(docker.lock().unwrap().stopped.is_empty());
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn keeping_the_volume_does_not_wait_for_a_measurement() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| d.connectors = running(&["c1", "c2"]));
    let _measuring = measuring(&supervisor, "c2").await;
    let free = async {
        supervisor.remove("c2", true).await.unwrap();
        supervisor.stop("c1", 1).await.unwrap();
    };
    tokio::time::timeout(Duration::from_secs(2), free)
        .await
        .expect("a removal that keeps the volume waits for a measurement");
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn deleting_the_data_waits_for_a_running_measurement_without_blocking_other_verbs() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| d.connectors = running(&["c1", "c2"]));
    let measuring = measuring(&supervisor, "c2").await;
    let removing = tokio::spawn({
        let supervisor = supervisor.clone();
        async move { supervisor.remove("c2", false).await }
    });
    tokio::time::sleep(Duration::from_millis(200)).await;
    tokio::time::timeout(Duration::from_secs(2), supervisor.stop("c1", 1))
        .await
        .expect("a removal waiting on a measurement holds the other verbs back")
        .unwrap();
    assert!(!removing.is_finished());
    drop(measuring);
    removing.await.unwrap().unwrap();
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn deleting_the_data_does_not_wait_for_another_connectors_measurement() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| d.connectors = running(&["c1", "c2"]));
    let _measuring = measuring(&supervisor, "c1").await;
    tokio::time::timeout(Duration::from_secs(2), supervisor.remove("c2", false))
        .await
        .expect("a removal waits for another connector's measurement")
        .unwrap();
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn a_volume_deleted_while_the_sweep_waited_is_not_measured_again() {
    let (supervisor, docker, dir) = serve().await;
    set(&docker, |d| {
        d.connectors = running(&["c1"]);
        d.sizes.insert("c1".into(), MIB);
    });
    let removing = measuring(&supervisor, "c1").await;
    let sizing = tokio::spawn({
        let supervisor = supervisor.clone();
        async move {
            let names = supervisor.names("c1");
            supervisor.allocated_bytes(&names, 1).await
        }
    });
    // Time for a check on the wrong side of the lock to find the volume still there.
    tokio::time::sleep(Duration::from_millis(200)).await;
    set(&docker, |d| d.volume_missing = true);
    drop(removing);
    assert_eq!(sizing.await.unwrap().unwrap(), 0);
    let requests = docker.lock().unwrap().requests.clone();
    assert!(
        !requests
            .iter()
            .any(|r| r.starts_with("POST /containers/create")),
        "{requests:?}"
    );
    std::fs::remove_dir_all(dir).unwrap();
}
