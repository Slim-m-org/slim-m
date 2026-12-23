// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A moderator's mute or deafening reaches the SFU at once and holds for the next call.

use axum::http::StatusCode;
use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::{Value, json};

use crate::support::app::{call_as, register_account};
use crate::support::wait::wait_until;
use crate::voice_access_revoked::Call;

impl Call {
    async fn silence(&self, token: &str, target: &str, muted: bool, deafened: bool) -> StatusCode {
        let uri = format!("/members/{target}/voice-silence");
        let body = json!({"muted": muted, "deafened": deafened});
        call_as(&self.router, "PUT", &uri, token, Some(body))
            .await
            .0
    }

    /// What the newest token says the member may do in the room.
    async fn granted(&self) -> Value {
        let uri = format!("/channels/{}/voice/token", self.channel);
        let token = &self.member.token;
        let (status, body) = call_as(&self.router, "POST", &uri, token, None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let jwt = body["token"].as_str().unwrap();
        let claims = URL_SAFE_NO_PAD.decode(jwt.split('.').nth(1).unwrap());
        let claims: Value = serde_json::from_slice(&claims.unwrap()).unwrap();
        claims["video"].clone()
    }

    fn last_pushed(&self) -> Option<Value> {
        let updates = self.recorder.updates.lock().unwrap();
        let who = self.member.id.to_string();
        let mut own = updates.iter().rev();
        own.find(|update| update["identity"] == who.as_str())
            .and_then(|update| update.get("permission").cloned())
    }
}

#[tokio::test]
async fn a_mute_changes_the_call_in_progress_and_the_next_one() {
    let call = Call::start(true).await;
    assert_eq!(call.granted().await["canPublish"], true);
    call.sfu_reports_join(call.member.id).await;
    let (admin, who) = (call.admin.token.clone(), call.member.id.to_string());

    let done = call.silence(&admin, &who, true, false).await;
    assert_eq!(done, StatusCode::NO_CONTENT);
    wait_until("the SFU is told of the mute", || {
        call.last_pushed().is_some_and(|p| p["canPublish"] == false)
    })
    .await;
    assert_eq!(call.last_pushed().unwrap()["canSubscribe"], true);
    let next = call.granted().await;
    assert_eq!(
        (&next["canPublish"], &next["canSubscribe"]),
        (&json!(false), &json!(true))
    );

    call.silence(&admin, &who, false, true).await;
    wait_until("the SFU is told of the deafening", || {
        call.last_pushed()
            .is_some_and(|p| p["canPublish"] == true && p["canSubscribe"] == false)
    })
    .await;
    assert_eq!(call.granted().await["canSubscribe"], false);

    call.silence(&admin, &who, false, false).await;
    wait_until("the SFU is told that it is over", || {
        call.last_pushed()
            .is_some_and(|p| p["canPublish"] == true && p["canSubscribe"] == true)
    })
    .await;
}

#[tokio::test]
async fn a_profile_says_who_is_muted_and_only_while_they_are() {
    let call = Call::start(false).await;
    let (admin, who) = (call.admin.token.clone(), call.member.id.to_string());
    let uri = format!("/users/{who}");
    let profile = async || call_as(&call.router, "GET", &uri, &admin, None).await.1;
    assert_eq!(profile().await.get("voice_muted"), None);
    call.silence(&admin, &who, true, false).await;
    let shown = profile().await;
    assert_eq!(shown["voice_muted"], true);
    assert_eq!(shown.get("voice_deafened"), None);
    call.silence(&admin, &who, false, false).await;
    assert_eq!(profile().await.get("voice_muted"), None);
}

#[tokio::test]
async fn only_a_moderator_above_them_may_mute_somebody() {
    let call = Call::start(false).await;
    let other = register_account(&call.state.store, "other").await;
    let (member, admin) = (&call.member.token, &call.admin.token);
    let owner = call.admin.id.to_string();
    let someone = other.id.to_string();
    let forbidden = StatusCode::FORBIDDEN;
    assert_eq!(call.silence(member, &someone, true, true).await, forbidden);
    assert_eq!(call.silence(member, &owner, true, true).await, forbidden);
    let nobody = uuid::Uuid::now_v7().to_string();
    let done = call.silence(admin, &nobody, true, false).await;
    assert_eq!(done, StatusCode::NOT_FOUND);
}

/// Neither a spoken line nor a sound is a way around it.
#[tokio::test]
async fn a_muted_member_is_not_heard_by_other_means() {
    let call = Call::start(true).await;
    call.sfu_reports_join(call.member.id).await;
    let (admin, who) = (call.admin.token.clone(), call.member.id.to_string());
    call.silence(&admin, &who, true, false).await;
    let line = Some(json!({"text": "hello"}));
    let clip = uuid::Uuid::now_v7();
    for (path, body) in [
        ("voice/tts".to_owned(), line),
        (format!("voice/soundboard/{clip}/play"), None),
    ] {
        let uri = format!("/channels/{}/{path}", call.channel);
        let token = &call.member.token;
        let (status, said) = call_as(&call.router, "POST", &uri, token, body).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{path}: {said}");
        let reason = said["error"].as_str().unwrap();
        assert!(reason.contains("muted"), "{path}: {reason}");
        assert_eq!(said["code"], "voice_muted", "{path}: {said}");
    }
}

/// A mute that cannot be read counts as one.
#[tokio::test]
async fn nobody_speaks_while_the_mute_cannot_be_read() {
    let call = Call::start(true).await;
    assert_eq!(call.granted().await["canPublish"], true);
    sqlx::query("ALTER TABLE voice_silences RENAME TO voice_silences_away")
        .execute(&call.pool)
        .await
        .unwrap();
    let granted = call.granted().await;
    assert_eq!(granted["canPublish"], false);
    assert_eq!(granted["canSubscribe"], true, "they still hear the others");
}
