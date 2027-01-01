// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Short-lived signed download links, so a browser saves a large file natively.
//!
//! A web client cannot stream a bearer-authenticated response to disk, and buffers the whole file
//! in memory instead. A link names one attachment or export for one user and expires in a minute;
//! redeeming it re-runs the same permission checks as the authenticated route and needs the minting
//! session to be live, so a link never outlives a lost permission or a sign-out.

use axum::Router;
use axum::extract::{Path, State};
use axum::http::request::Parts;
use axum::http::{HeaderMap, HeaderValue, header};
use axum::response::Response;
use axum::routing::{get, post};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use uuid::Uuid;

use super::AppState;
use super::attachment_range;
use super::attachments::{self, FetchParams};
use super::data_exports;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, enforce};
use crate::ids::UserId;
use crate::ratelimit::Class;
use crate::store::now_ms;

/// Long enough for the browser to follow the link, short enough that a copied one is of little use.
const LINK_TTL_MS: i64 = 60 * 1000;

/// How long past its expiry a link still serves the rest of a file a browser is resuming.
const RESUME_GRACE_MS: i64 = 6 * 60 * 60 * 1000;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/downloads/links", post(mint))
        .route("/downloads/{token}", get(redeem))
}

#[derive(Serialize, Deserialize, Debug, PartialEq, Eq)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum Target {
    Attachment {
        id: String,
        #[serde(default)]
        original: bool,
    },
    Export {
        id: String,
    },
}

#[derive(Serialize, Deserialize)]
struct Claims {
    user: String,
    /// The session that minted the link, so signing out ends it; absent only on a link from before this field.
    #[serde(default)]
    session: Option<String>,
    target: Target,
    expires_at: i64,
}

fn seal(key: &[u8; 32], claims: &Claims) -> String {
    let payload = URL_SAFE_NO_PAD.encode(serde_json::to_vec(claims).unwrap_or_default());
    let mut mac = <Hmac<Sha256>>::new_from_slice(key).expect("hmac takes any key length");
    mac.update(payload.as_bytes());
    let tag = URL_SAFE_NO_PAD.encode(mac.finalize().into_bytes());
    format!("{payload}.{tag}")
}

/// The claims of a correctly signed link, expired or not.
fn verify(key: &[u8; 32], token: &str) -> Option<Claims> {
    let (payload, tag) = token.split_once('.')?;
    let tag = URL_SAFE_NO_PAD.decode(tag).ok()?;
    let mut mac = <Hmac<Sha256>>::new_from_slice(key).ok()?;
    mac.update(payload.as_bytes());
    mac.verify_slice(&tag).ok()?;
    serde_json::from_slice(&URL_SAFE_NO_PAD.decode(payload).ok()?).ok()
}

/// The claims of a link that has not expired.
#[cfg(test)]
fn open(key: &[u8; 32], token: &str, now: i64) -> Option<Claims> {
    verify(key, token).filter(|claims| claims.expires_at > now)
}

/// Whether a request carries on past the first byte, as a browser resuming a download does.
fn resumes_mid_file(headers: &HeaderMap) -> bool {
    let range = headers.get(header::RANGE).and_then(|v| v.to_str().ok());
    attachment_range::starts_mid_file(range)
}

impl Target {
    /// A strong validator: an attachment is stored by the hash of what was sent, until a smaller
    /// file takes its place, and an export's file never changes once built.
    async fn etag(&self, state: &AppState) -> Result<String, ApiError> {
        Ok(match self {
            Self::Attachment { id, original } => {
                let sha256 = attachments::parse_attachment_id(id)?;
                match !original && state.store.is_stored_small(&sha256).await? {
                    true => format!("\"{id}-small\""),
                    false => format!("\"{id}-{}\"", u8::from(*original)),
                }
            }
            Self::Export { id } => format!("\"export-{id}\""),
        })
    }
}

/// Whether an `If-Range` precondition, when sent, still names this file.
fn if_range_holds(headers: &HeaderMap, etag: &str) -> bool {
    headers
        .get(header::IF_RANGE)
        .is_none_or(|value| value.to_str().is_ok_and(|sent| sent == etag))
}

#[derive(Serialize)]
struct LinkDto {
    /// Server-relative, to open in the browser as is.
    path: String,
    expires_at: i64,
}

/// A link for something the caller may download right now; anything else reads as missing.
async fn mint(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    Json(target): Json<Target>,
) -> Result<Json<LinkDto>, ApiError> {
    match &target {
        Target::Attachment { id, .. } => {
            let sha256 = attachments::parse_attachment_id(id)?;
            if !attachments::may_fetch(&state, ctx.user_id, &sha256).await? {
                return Err(ApiError::NotFound("attachment not found"));
            }
        }
        Target::Export { id } => {
            data_exports::downloadable(&state, ctx.user_id, id).await?;
        }
    }
    let expires_at = now_ms() + LINK_TTL_MS;
    let claims = Claims {
        user: ctx.user_id.to_string(),
        session: Some(ctx.session_id.to_string()),
        target,
        expires_at,
    };
    let key = state.store.download_link_key().await?;
    Ok(Json(LinkDto {
        path: format!("/downloads/{}", seal(&key, &claims)),
        expires_at,
    }))
}

/// Serves what the link names as a forced download, with range support so the browser can resume.
async fn redeem(
    parts: Parts,
    Path(token): Path<String>,
    headers: HeaderMap,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    enforce(&state, &parts, None, Class::Asset)?;
    let key = state.store.download_link_key().await?;
    let expired = || ApiError::NotFound("download link expired");
    let claims = verify(&key, &token).ok_or_else(expired)?;
    let etag = claims.target.etag(&state).await?;
    let held = if_range_holds(&headers, &etag);
    // A link is for one minute, except to carry on a download that has already started.
    let now = now_ms();
    let resuming = held && resumes_mid_file(&headers);
    if claims.expires_at <= now && !(resuming && claims.expires_at + RESUME_GRACE_MS > now) {
        return Err(expired());
    }
    // A changed file is sent whole instead of from the middle of the old one.
    let mut headers = headers;
    if !held {
        headers.remove(header::RANGE);
    }
    let user_id = UserId(
        Uuid::parse_str(&claims.user).map_err(|_| ApiError::NotFound("download link expired"))?,
    );
    let session_is_live = state
        .store
        .live_session_ids(user_id)
        .await?
        .iter()
        .any(|id| Some(id.to_string()) == claims.session);
    if !session_is_live {
        return Err(ApiError::NotFound("download link expired"));
    }
    let slot =
        super::download_slots::take(&state.limiter, &super::extract::user_limit_key(user_id))?;
    let mut response = match claims.target {
        Target::Attachment { id, original } => {
            let params = FetchParams::whole(original);
            attachments::serve_for(&state, user_id, &id, params, &headers).await?
        }
        Target::Export { id } => data_exports::serve_for(&state, user_id, &id, &headers).await?,
    };
    force_attachment(&mut response);
    if let Ok(tag) = HeaderValue::from_str(&etag) {
        response.headers_mut().insert(header::ETAG, tag);
    }
    Ok(super::download_slots::hold_until_sent(slot, response))
}

/// A browser renders an inline type instead of saving it, which is not what a download link is for.
fn force_attachment(response: &mut Response) {
    let headers = response.headers_mut();
    let Some(value) = headers.get(header::CONTENT_DISPOSITION) else {
        return;
    };
    let Some(rest) = value.to_str().ok().and_then(|v| v.strip_prefix("inline")) else {
        return;
    };
    if let Ok(forced) = HeaderValue::from_str(&format!("attachment{rest}")) {
        headers.insert(header::CONTENT_DISPOSITION, forced);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEY: [u8; 32] = [3; 32];

    fn claims(expires_at: i64) -> Claims {
        Claims {
            user: Uuid::nil().to_string(),
            session: None,
            target: Target::Export { id: "e".into() },
            expires_at,
        }
    }

    #[test]
    fn a_sealed_link_opens_until_it_expires() {
        let token = seal(&KEY, &claims(1_000));
        assert!(open(&KEY, &token, 999).is_some());
        assert!(open(&KEY, &token, 1_000).is_none());
    }

    #[test]
    fn a_link_signed_by_another_key_or_edited_is_refused() {
        let token = seal(&KEY, &claims(1_000));
        assert!(open(&[4; 32], &token, 0).is_none());
        let (_, tag) = token.split_once('.').unwrap();
        let forged = seal(&KEY, &claims(9_999_999));
        let (payload, _) = forged.split_once('.').unwrap();
        assert!(open(&KEY, &format!("{payload}.{tag}"), 0).is_none());
        assert!(open(&KEY, "nonsense", 0).is_none());
    }
}
