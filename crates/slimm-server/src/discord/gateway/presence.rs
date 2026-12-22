// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot says it is doing, set through the native presence routes.

use axum::http::Method;
use serde_json::{Value, json};

use crate::discord::Discord;
use crate::discord::native::Native;
use crate::presence::Visibility;

const TITLE_MAX: usize = 128;

/// A status or activity the server does not take is left as it was: Discord answers neither.
pub(super) async fn apply(discord: &Discord, native: &Native, wanted: &Value) {
    let native = native.lookup();
    let presence = discord.app.hub.presence();
    let status = match wanted["status"].as_str() {
        Some("online") => Some(Visibility::Online),
        Some("idle") => Some(Visibility::Away),
        Some("dnd") => Some(Visibility::Dnd),
        Some("invisible" | "offline") => Some(Visibility::Hidden),
        _ => None,
    };
    if let Some(status) =
        status.filter(|new| presence.visibility(native.ctx().user_id) != Some(*new))
    {
        let body = json!({"visibility": status.as_str()});
        let _ = native.done(Method::PATCH, "/presence", Some(&body)).await;
    }
    let Some(activities) = wanted["activities"].as_array() else {
        return;
    };
    let _ = match activities.iter().find_map(activity) {
        Some(shown) => {
            native
                .done(Method::PUT, "/presence/activity", Some(&shown))
                .await
        }
        None => {
            native
                .done(Method::DELETE, "/presence/activity", None::<&()>)
                .await
        }
    };
}

/// Only what slim-m has a word for: "Playing Watching the door" would be nonsense.
fn activity(sent: &Value) -> Option<Value> {
    let kind = match sent["type"].as_u64()? {
        0 | 1 | 5 => "playing",
        2 => "listening",
        _ => return None,
    };
    let title: String = sent["name"].as_str()?.chars().take(TITLE_MAX).collect();
    Some(json!({"type": kind, "title": title}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_playing_and_listening_have_a_native_word() {
        let shown = |kind: u8| activity(&json!({"name": "chess", "type": kind}));
        assert_eq!(shown(0), Some(json!({"type": "playing", "title": "chess"})));
        assert_eq!(shown(2).unwrap()["type"], "listening");
        assert_eq!(shown(3), None);
    }
}
