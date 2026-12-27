// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The two Slack names in a proof: there when Slack tells them, left out when it does not, and
//! never a reason to turn somebody away.

mod rig;

use std::time::{Duration, Instant};

use axum::http::StatusCode;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use rig::{Rig, at_slack, location, rig, sent, value};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_fake_slack::signin as slack;

const BEN: (&str, &str) = ("T0HARBOUR", "U0BEN");

/// The claims of the proof after Slack answers the question for names as `info` says.
async fn proven(rig: &Rig, info: &Value) -> Value {
    let (cookie, visit) = rig.open_at(&at_slack()).await;
    let away = location(&rig.tap(&visit, &cookie).await);
    let code = slack::code_telling(BEN.0, BEN.1, &value(&away, "nonce"), info);
    let (query, state) = (format!("code={code}"), value(&away, "state"));
    let landed = sent(rig.back(&query, &state, &cookie).await).await;
    let proof = value(&landed, "proof");
    let claims = URL_SAFE_NO_PAD.decode(proof.split('.').nth(1).unwrap());
    serde_json::from_slice(&claims.unwrap()).unwrap()
}

fn names(claims: &Value) -> (&Value, &Value) {
    assert_eq!(claims["sub"], "T0HARBOUR:U0BEN");
    (&claims["name"], &claims["workspace"])
}

#[tokio::test]
async fn the_proof_names_the_person_and_the_workspace_and_no_more() {
    let rig = rig().await;
    let more = json!({ "email": "never@read.example", "picture": "https://pictures.example/ben" });
    let claims = proven(&rig, &more).await;
    assert_eq!(names(&claims), (&json!("Ben Berth"), &json!("Harbour")));
    assert_eq!(claims["username"], Value::Null);
    let all = claims.to_string();
    assert!(
        !all.contains("never@") && !all.contains("pictures"),
        "{all}"
    );
}

#[tokio::test]
async fn a_name_slack_leaves_out_is_left_out() {
    let rig = rig().await;
    for gone in [
        Value::Null,
        json!(""),
        json!("   "),
        json!("\u{7}\n"),
        json!(7),
    ] {
        let info = json!({ "name": gone, "https://slack.com/team_name": gone });
        let claims = proven(&rig, &info).await;
        assert_eq!(names(&claims), (&Value::Null, &Value::Null), "{gone}");
    }
    let claims = proven(&rig, &json!({ "name": null })).await;
    assert_eq!(names(&claims), (&Value::Null, &json!("Harbour")));
}

#[tokio::test]
async fn a_failing_question_for_names_does_not_fail_the_sign_in() {
    let rig = rig().await;
    for info in [
        json!({ "status": 500 }),
        json!({ "status": 429 }),
        json!({ "ok": false, "error": "invalid_auth" }),
    ] {
        let claims = proven(&rig, &info).await;
        assert_eq!(names(&claims), (&Value::Null, &Value::Null), "{info}");
    }
    let page = rig.get(&at_slack(), "").await;
    assert_eq!(page.status(), StatusCode::OK, "a 429 there pauses nothing");
}

#[tokio::test]
async fn a_slow_answer_is_not_waited_for() {
    let rig = rig().await;
    let began = Instant::now();
    let claims = proven(&rig, &json!({ "slow": true })).await;
    assert_eq!(names(&claims), (&Value::Null, &Value::Null));
    assert!(
        began.elapsed() < Duration::from_secs(6),
        "{:?}",
        began.elapsed()
    );
}

#[tokio::test]
async fn names_of_somebody_else_are_not_taken() {
    let rig = rig().await;
    for info in [
        json!({ "https://slack.com/user_id": "U0ANN" }),
        json!({ "https://slack.com/team_id": "T0OTHER" }),
        json!({ "https://slack.com/user_id": null }),
        json!({ "https://slack.com/team_id": null }),
    ] {
        let claims = proven(&rig, &info).await;
        assert_eq!(names(&claims), (&Value::Null, &Value::Null), "{info}");
    }
}

#[tokio::test]
async fn a_hostile_name_is_cut_short_and_loses_its_control_characters() {
    let rig = rig().await;
    let info = json!({
        "name": "Be\u{1b}[2J\r\nn\u{0}<script>",
        "https://slack.com/team_name": "H".repeat(5_000),
    });
    let claims = proven(&rig, &info).await;
    assert_eq!(
        names(&claims),
        (&json!("Be[2Jn<script>"), &json!("H".repeat(64)))
    );
}

/// What a server from before the names reads of a proof; it must still read a newer one.
#[derive(Deserialize)]
struct EarlierClaims {
    sub: String,
    name: Option<String>,
}

#[tokio::test]
async fn an_earlier_server_still_reads_the_proof() {
    let rig = rig().await;
    let claims = proven(&rig, &json!({})).await;
    let read: EarlierClaims = serde_json::from_value(claims).unwrap();
    assert_eq!(read.sub, "T0HARBOUR:U0BEN");
    assert_eq!(read.name.as_deref(), Some("Ben Berth"));
}
