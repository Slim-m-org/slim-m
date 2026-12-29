// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The push to the owner of the Space when a copy is over or waits for them.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Json;
use axum::routing::post;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use crypto_box::SecretKey;
use crypto_box::aead::OsRng;
use serde_json::{Value, json};
use slimm_fake_discord::Spec;
use slimm_server::config::Config;
use slimm_server::discord::import::Options;
use slimm_server::push::PushSender;

use super::api::{ask, owner};
use super::world::Side;

mod expired;

/// The titles the owner's phone showed.
struct Phone {
    secret: SecretKey,
    got: Arc<Mutex<Vec<Value>>>,
}

impl Phone {
    async fn of_owner(side: &mut Side) -> Self {
        let got = Arc::new(Mutex::new(Vec::new()));
        let heard = got.clone();
        let relay = axum::Router::new().fallback(post(move |Json(body): Json<Value>| async move {
            let sent = body["messages"].as_array().cloned().unwrap_or_default();
            let results: Vec<_> = sent
                .iter()
                .map(|_| json!({ "status": "delivered" }))
                .collect();
            heard.lock().unwrap().extend(sent);
            Json(json!({ "results": results }))
        }));
        let socket = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", socket.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(socket, relay).await });
        side.state.push = PushSender::with_debounce_window_ms(
            &Config {
                push_relay_url: Some(url),
                push_relay_key: Some("test-relay-key".to_owned()),
                ..Config::default()
            },
            10,
        )
        .unwrap();
        side.state.store.settle_space_owner().await.unwrap();
        let secret = SecretKey::generate(&mut OsRng);
        let device = json!({
            "platform": "ios",
            "push_token": "phone",
            "push_public_key": BASE64.encode(secret.public_key().as_bytes()),
        });
        let token = owner(side).await;
        let (status, answer) = ask(side, &token, ("PUT", "/push"), device).await;
        assert!(status.is_success(), "{status} {answer}");
        Self { secret, got }
    }

    fn titles(&self) -> Vec<String> {
        let title = |message: &Value| {
            let sealed = BASE64.decode(message["payload"].as_str().unwrap());
            let words = self.secret.unseal(&sealed.unwrap()).unwrap();
            let words: Value = serde_json::from_slice(&words).unwrap();
            words["title"].as_str().unwrap().to_owned()
        };
        self.got.lock().unwrap().iter().map(title).collect()
    }

    /// The one title there is, once a second one had the time to come.
    async fn only_title(&self) -> String {
        for _ in 0..200 {
            if !self.titles().is_empty() {
                tokio::time::sleep(Duration::from_secs(1)).await;
                let mut titles = self.titles();
                assert_eq!(titles.len(), 1, "{titles:?}");
                return titles.remove(0);
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("nothing was pushed");
    }
}

fn small() -> Spec {
    Spec {
        messages: 300,
        ..Spec::default()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn the_owner_is_told_when_the_copy_is_done() {
    let mut side = Side::new("import-told-done", small()).await;
    side.with_keeper().await;
    let phone = Phone::of_owner(&mut side).await;
    side.copy(Options::default()).await;
    assert_eq!(phone.only_title().await, "Your server is here");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_owner_is_told_when_discord_refuses_the_token_halfway() {
    let mut side = Side::new("import-told-token", Spec::default()).await;
    side.with_keeper().await;
    let phone = Phone::of_owner(&mut side).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    let other = Some("another.token.for-tests".to_owned());
    side.fake.faults().change(|plan| plan.new_token = other);
    let title = phone.only_title().await;
    assert_eq!(title, "The copy from Discord has paused");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_owner_is_told_once_when_the_agreement_ends() {
    let mut side = Side::new("import-told-ended", Spec::default()).await;
    side.with_keeper().await;
    let phone = Phone::of_owner(&mut side).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    let owner = side.fake.owner();
    side.fake.command(owner, "stop", None).await.unwrap();
    assert_eq!(phone.only_title().await, "The copy from Discord has ended");
}
