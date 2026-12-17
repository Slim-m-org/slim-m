// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a web app's page remembers for a member (decision 0149): kept per person and module, small,
//! and gone with the account or the module.

use serde_json::{Value, json};

use crate::support::web_app_package::admin;
use crate::support::web_app_world::{Arena, Member, arena, install_app, next, quiet, send};
use crate::support::ws::Client;

async fn ask(ws: &mut Client, frame: Value) -> Value {
    send(ws, frame).await;
    next(ws).await
}

async fn load(ws: &mut Client) -> Value {
    ask(ws, json!({"t": "load"})).await
}

async fn save(ws: &mut Client, d: Value) -> Value {
    ask(ws, json!({"t": "save", "d": d})).await
}

async fn rejoin(a: &Arena, member: &Member) -> Client {
    a.join(member).await.0
}

#[tokio::test]
async fn a_saved_value_comes_back_on_the_next_visit_and_null_forgets_it() {
    let a = arena("slimm-wa-save", 12).await;
    let ann = a.member("ann").await;
    let mut ws = rejoin(&a, &ann).await;
    assert_eq!(load(&mut ws).await, json!({"t": "saved", "d": null}));
    let settings = json!({"sens": 2.4, "quality": 3});
    let stored = json!({"t": "stored", "ok": true});
    assert_eq!(save(&mut ws, json!({"sens": 9})).await, stored);
    assert_eq!(save(&mut ws, settings.clone()).await, stored);
    ws.close(None).await.unwrap();

    let mut ws = rejoin(&a, &ann).await;
    assert_eq!(load(&mut ws).await, json!({"t": "saved", "d": settings}));
    assert_eq!(save(&mut ws, Value::Null).await, stored);
    assert_eq!(load(&mut ws).await["d"], Value::Null);
}

#[tokio::test]
async fn a_save_is_one_persons_and_one_modules() {
    let a = arena("slimm-wa-save-own", 12).await;
    install_app(&a.w, "other", 12, None).await;
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let mut mine = rejoin(&a, &ann).await;
    let mut theirs = rejoin(&a, &bo).await;
    next(&mut mine).await;
    save(&mut mine, json!("ann's")).await;
    quiet(&mut theirs).await;
    assert_eq!(load(&mut theirs).await["d"], Value::Null);
    let (mut elsewhere, _) = a.join_module(&ann, "other").await;
    assert_eq!(load(&mut elsewhere).await["d"], Value::Null);
    assert_eq!(load(&mut mine).await["d"], "ann's");
}

#[tokio::test]
async fn a_value_over_the_cap_is_refused_and_the_old_one_stays() {
    let a = arena("slimm-wa-save-cap", 12).await;
    let ann = a.member("ann").await;
    let mut ws = rejoin(&a, &ann).await;
    let full = "x".repeat(2046);
    assert_eq!(save(&mut ws, json!(full)).await["ok"], true);
    assert_eq!(save(&mut ws, json!("y".repeat(2047))).await["ok"], false);
    assert_eq!(load(&mut ws).await["d"], json!(full));
}

#[tokio::test]
async fn saving_too_often_is_refused_without_closing_the_game() {
    let a = arena("slimm-wa-save-rate", 12).await;
    let ann = a.member("ann").await;
    let mut ws = rejoin(&a, &ann).await;
    let mut refused = 0;
    for n in 0..30 {
        if save(&mut ws, json!(n)).await["ok"] == false {
            refused += 1;
        }
    }
    assert!(refused >= 10, "only {refused} of 30 were refused");
    assert_eq!(
        ask(&mut ws, json!({"t": "ping", "n": 1})).await["t"],
        "pong"
    );
}

#[tokio::test]
async fn a_module_update_keeps_saves_and_removing_it_drops_them() {
    let a = arena("slimm-wa-save-module", 12).await;
    let ann = a.member("ann").await;
    let store = &a.w.store;
    assert!(
        store
            .set_web_app_save("arena", ann.user, Some("1"))
            .await
            .unwrap()
    );
    install_app(&a.w, "arena", 8, None).await;
    let kept = store.web_app_save("arena", ann.user).await.unwrap();
    assert_eq!(kept.as_deref(), Some("1"));
    store.uninstall_module("arena").await.unwrap();
    assert_eq!(store.web_app_save("arena", ann.user).await.unwrap(), None);
    assert!(
        !store
            .set_web_app_save("arena", ann.user, Some("1"))
            .await
            .unwrap()
    );
}

#[tokio::test]
async fn deleting_an_account_drops_its_saves_and_an_open_page_cannot_write_them_back() {
    let a = arena("slimm-wa-save-account", 12).await;
    admin(&a.w).await;
    let ann = a.member("ann").await;
    let store = &a.w.store;
    assert!(
        store
            .set_web_app_save("arena", ann.user, Some("1"))
            .await
            .unwrap()
    );
    store.delete_account(ann.user).await.unwrap();
    assert_eq!(store.web_app_save("arena", ann.user).await.unwrap(), None);
    assert!(
        !store
            .set_web_app_save("arena", ann.user, Some("2"))
            .await
            .unwrap()
    );
}
