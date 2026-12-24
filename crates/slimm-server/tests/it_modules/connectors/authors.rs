// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A connector's token is made only for somebody who is still a member; the host makes one for a
//! container in the connector's own name, whoever installed it.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;

use super::harness::{ID, world};
use super::host_run_world::host_world;
use crate::support::app::{Account, call, register_account, while_removed};

const VIEW: i64 = Permissions::VIEW_CHANNEL.bits();

async fn administrator(store: &Store) -> Account {
    let account = register_account(store, "ops").await;
    let role = store.create_role("ops", Permissions::ADMINISTRATOR, false);
    let role = role.await.unwrap();
    store.assign_role(account.id, role).await.unwrap();
    account
}

#[tokio::test]
async fn a_connector_is_not_installed_for_somebody_who_is_removed() {
    let w = world("slimm-conn-author-install", &["view_channel"]).await;
    let ops = administrator(&w.store).await;
    let module = format!("/space/dock/modules/{ID}");
    let (_, shown) = w.as_owner("GET", &module, None).await;
    let body = json!({
        "version": shown["version"],
        "reviewed_digest": shown["review_digest"],
        "approved_connector_permissions": VIEW,
    });
    let uri = format!("{module}/install");
    let asked = w.as_token(&ops.token, "POST", &uri, Some(body));
    let (status, said) = while_removed(&w.pool, ops.id, asked).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{said}");
    assert_eq!(said["code"], "token_invalid", "{said}");
    assert!(w.store.installed_module(ID).await.unwrap().is_none());
}

#[tokio::test]
async fn a_token_replaced_by_somebody_who_is_removed_goes_on_working() {
    let w = world("slimm-conn-author-rekey", &["view_channel"]).await;
    let ops = administrator(&w.store).await;
    let token = w.installed(VIEW).await;
    let uri = format!("/space/dock/modules/{ID}/connector-token");
    let asked = w.as_token(&ops.token, "POST", &uri, None);
    let (status, said) = while_removed(&w.pool, ops.id, asked).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{said}");
    assert!(w.store.authenticate_bot(&token).await.unwrap().is_some());
}

#[tokio::test]
async fn a_container_gets_its_token_after_its_installer_is_gone() {
    let w = host_world("slimm-conn-author-host", true, true).await;
    let ops = administrator(&w.store).await;
    w.running().await;
    let removed = w.store.remove_from_space(w.owner.id, ops.id, None).await;
    assert!(removed.is_ok());
    let is_live = async |token: String| {
        let found = w.store.authenticate_bot(&token).await;
        found.unwrap().is_some()
    };
    assert!(is_live(w.last_token()).await, "the host holds it alone");
    let principal = w.store.host_run(ID).await.unwrap().unwrap().principal;
    let replaced = w.store.reissue_connector_token(ID, principal.unwrap());
    let (token, _) = replaced.await.unwrap().unwrap();
    assert!(is_live(token).await);
    let uri = format!("/space/dock/modules/{ID}/disable");
    let (status, said) = call(&w.router, "POST", &uri, Some(&ops.token), None).await;
    assert_eq!(status, StatusCode::OK, "{said}");
}

#[tokio::test]
async fn a_token_shown_to_a_member_goes_with_them_when_the_switch_to_the_host_failed() {
    let w = world("slimm-conn-author-switch", &["view_channel"]).await;
    let ops = administrator(&w.store).await;
    w.installed(VIEW).await;
    let shown = w.store.reissue_connector_token(ID, ops.id).await.unwrap();
    let (shown, _) = shown.unwrap();
    // The run is on record, but the host never made a token of its own.
    sqlx::query(
        "INSERT INTO connector_host_runs
           (module_id, run_id, image, egress, egress_private, volume, memory_mib, cpus, pids, created_at)
         SELECT id, 'run', 'image', '[]', 0, 0, 64, 1, 32, 0 FROM installed_modules",
    )
    .execute(&w.pool)
    .await
    .unwrap();

    let removed = w.store.remove_from_space(ops.id, w.owner.id, None).await;
    assert!(removed.is_ok());

    assert!(w.store.authenticate_bot(&shown).await.unwrap().is_none());
}

#[tokio::test]
async fn what_a_connector_made_before_the_host_ran_it_goes_with_the_member_who_held_its_token() {
    let w = world("slimm-conn-author-kind", &["view_channel"]).await;
    let ops = administrator(&w.store).await;
    w.installed(VIEW).await;
    let shown = w.store.reissue_connector_token(ID, ops.id).await.unwrap();
    assert!(shown.is_some());
    let module = w.store.installed_module(ID).await.unwrap().unwrap();
    let principal = module.bot_user_id.unwrap();
    let invite = async || {
        let made = w.store.create_invite(principal, None, None, None).await;
        made.unwrap().code
    };
    let before = invite().await;
    for change in [
        "UPDATE invites SET created_at = created_at - 60000",
        "UPDATE bot_tokens SET created_at = created_at - 60000, revoked_at = revoked_at - 60000",
        "INSERT INTO connector_host_runs
           (module_id, run_id, image, egress, egress_private, volume, memory_mib, cpus, pids, created_at)
         SELECT id, 'run', 'image', '[]', 0, 0, 64, 1, 32, 0 FROM installed_modules",
    ] {
        sqlx::query(change).execute(&w.pool).await.unwrap();
    }
    let hosts = w.store.reissue_connector_token(ID, principal).await;
    let (hosts, _) = hosts.unwrap().unwrap();
    // A millisecond shared with the switch counts as the member's, so the switch is set back.
    let earlier =
        "UPDATE bot_tokens SET created_at = created_at - 1000, revoked_at = revoked_at - 1000";
    sqlx::query(earlier).execute(&w.pool).await.unwrap();
    let since = invite().await;

    let removed = w.store.remove_from_space(ops.id, w.owner.id, None).await;
    assert!(removed.is_ok());

    let live = sqlx::query_scalar("SELECT code FROM invites WHERE revoked_at IS NULL");
    let live: Vec<String> = live.fetch_all(&w.pool).await.unwrap();
    assert!(!live.contains(&before));
    assert!(live.contains(&since), "the host made it alone");
    assert!(w.store.authenticate_bot(&hosts).await.unwrap().is_some());
}
