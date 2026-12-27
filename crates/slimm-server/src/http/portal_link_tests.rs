// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When the portal's keys are read again, and what the settings accept.

use std::sync::{Arc, Mutex};

use axum::Router;
use axum::http::StatusCode;
use axum::routing::get;
use ed25519_dalek::SigningKey;

use super::*;

type Answer = Arc<Mutex<Option<Vec<(&'static str, u8)>>>>;

/// A portal that only publishes keys: the ones set, or an error.
async fn portal(answer: Answer) -> PortalLinks {
    let keys = move || {
        let now = answer.lock().unwrap().clone();
        async move {
            let keys: Vec<_> = now
                .ok_or(StatusCode::BAD_GATEWAY)?
                .into_iter()
                .map(|(kid, seed)| {
                    let key = SigningKey::from_bytes(&[seed; 32]).verifying_key();
                    let x = URL_SAFE_NO_PAD.encode(key.as_bytes());
                    serde_json::json!({ "kty": "OKP", "crv": "Ed25519", "kid": kid, "x": x })
                })
                .collect();
            Ok::<_, StatusCode>(
                serde_json::json!({ "keys": keys, "services": ["discord"] }).to_string(),
            )
        }
    };
    let app = Router::new().fallback(get(keys));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let at = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await });
    PortalLinks::at(&at, "https://chat.example").unwrap()
}

#[tokio::test]
async fn an_unknown_key_is_asked_for_once_a_minute_at_most() {
    let answer: Answer = Arc::new(Mutex::new(Some(vec![("old", 1)])));
    let links = portal(answer.clone()).await;
    let key = async |name, now| links.inner.key(name, now).await.unwrap().is_some();
    assert!(key("old", 0).await);
    *answer.lock().unwrap() = Some(vec![("old", 1), ("new", 2)]);
    assert!(!key("new", ASK_AGAIN_AFTER_MS - 1).await);
    assert!(key("old", ASK_AGAIN_AFTER_MS - 1).await);
    assert!(key("new", ASK_AGAIN_AFTER_MS).await);
}

#[tokio::test]
async fn a_key_the_portal_took_away_is_forgotten_within_a_day() {
    let answer: Answer = Arc::new(Mutex::new(Some(vec![("stolen", 1)])));
    let links = portal(answer.clone()).await;
    let key = async |now| links.inner.key("stolen", now).await;
    assert!(key(0).await.unwrap().is_some());
    *answer.lock().unwrap() = Some(vec![("new", 2)]);
    assert!(key(KEYS_LAST_MS - 1).await.unwrap().is_some());
    assert!(key(KEYS_LAST_MS).await.unwrap().is_none());
}

#[tokio::test]
async fn old_keys_do_not_outlive_a_portal_that_is_down() {
    let answer: Answer = Arc::new(Mutex::new(Some(vec![("old", 1)])));
    let links = portal(answer.clone()).await;
    let key = async |now| links.inner.key("old", now).await;
    assert!(key(0).await.is_ok());
    *answer.lock().unwrap() = None;
    assert!(key(KEYS_LAST_MS).await.is_err());
    assert!(key(KEYS_LAST_MS + 1).await.is_err());
}

#[test]
fn a_portal_needs_the_address_of_this_server() {
    let mut config = Config::default();
    assert!(PortalLinks::new(&config).unwrap().is_none());
    config.link_portal = Some("https://id.example".to_owned());
    assert!(PortalLinks::new(&config).is_err());
    for wrong in [
        "http://chat.example",
        "https://chat.example/app",
        "chat.example",
    ] {
        config.public_address = Some(wrong.to_owned());
        assert!(PortalLinks::new(&config).is_err(), "{wrong}");
    }
    config.public_address = Some("https://chat.example/".to_owned());
    let links = PortalLinks::new(&config).unwrap().unwrap();
    assert_eq!(links.inner.own, "https://chat.example");
}

#[tokio::test]
async fn what_is_offered_follows_the_portal_and_outlives_a_short_outage() {
    let answer: Answer = Arc::new(Mutex::new(Some(vec![("old", 1)])));
    let links = portal(answer.clone()).await;
    assert!(!links.offers("discord"), "not before it was asked");
    links.inner.look(ASK_AGAIN_AFTER_MS).await.unwrap();
    assert!(links.offers("discord") && !links.offers("slack"));
    *answer.lock().unwrap() = None;
    assert!(links.inner.look(2 * ASK_AGAIN_AFTER_MS).await.is_err());
    assert!(links.inner.look(2 * ASK_AGAIN_AFTER_MS + 1).await.is_err());
    assert!(links.inner.offer().services.contains(&"discord".to_owned()));
}

#[tokio::test]
async fn an_own_address_that_sends_visitors_on_is_noticed() {
    let app = Router::new().fallback(get(async |uri: axum::http::Uri| {
        axum::response::Redirect::permanent(&format!("https://www.chat.example{uri}"))
    }));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let sends_on = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await });
    let keys: Answer = Arc::new(Mutex::new(Some(vec![("one", 1)])));
    let stays = portal(keys).await.inner.address.clone();
    for (own, expected) in [
        (&*sends_on, true),
        (&*stays, false),
        ("http://127.0.0.1:9", false),
    ] {
        let links = PortalLinks::at(&stays, own).unwrap();
        assert_eq!(links.inner.is_sent_on().await, expected, "{own}");
    }
}
