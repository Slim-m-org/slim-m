// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is online and what they are doing, as far as this bot may know.

use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;

use super::View;
use crate::ids::UserId;

/// People per native presence request.
const BATCH: usize = 100;

impl View {
    /// `native` is a native presence object or frame; both have the same fields.
    pub(crate) async fn presence(&self, user: UserId, native: &Value) -> anyhow::Result<Value> {
        let status = match native["status"].as_str() {
            Some("online") => "online",
            Some("away" | "idle") => "idle",
            Some("dnd") => "dnd",
            _ => "offline",
        };
        let first = native.get("activity").filter(|one| one.is_object());
        let rest = native["activities"].as_array();
        let activities = match rest {
            Some(all) => all.iter().collect::<Vec<_>>(),
            None => first.into_iter().collect(),
        };
        let activities: Vec<Value> = activities.into_iter().map(activity).collect();
        let mut client = json!({});
        if status != "offline" {
            let phone = native["devices"]
                .as_array()
                .is_some_and(|all| !all.is_empty() && all.iter().all(|device| device == "mobile"));
            client[if phone { "mobile" } else { "desktop" }] = json!(status);
        }
        Ok(json!({
            "user": {"id": self.ids().user(user).await?},
            "status": status,
            "activities": activities,
            "client_status": client,
        }))
    }

    /// Everybody of `people` who is not offline.
    pub(crate) async fn presences(&self, people: Vec<Snowflake>) -> anyhow::Result<Vec<Value>> {
        let mut users = Vec::with_capacity(people.len());
        for id in people {
            users.extend(self.ids().find_user(id).await?);
        }
        let guild = self.guild_id().await?;
        let mut all = Vec::new();
        for batch in users.chunks(BATCH) {
            let ids: Vec<String> = batch.iter().map(ToString::to_string).collect();
            let path = format!("/presence?ids={}", ids.join(","));
            let found: Vec<Value> = self.native.get(&path).await?;
            for one in found {
                let id = one["user_id"].as_str().and_then(|id| id.parse().ok());
                let Some(id) = id else {
                    continue;
                };
                let mut shown = self.presence(UserId(id), &one).await?;
                if shown["status"] != "offline" {
                    shown["guild_id"] = json!(guild);
                    all.push(shown);
                }
            }
        }
        Ok(all)
    }
}

fn activity(native: &Value) -> Value {
    let listening = native["type"] == "listening";
    let mut shown = json!({
        "name": native["title"],
        "type": if listening { 2 } else { 0 },
        "id": "custom",
        "created_at": native["started_at"].as_i64().unwrap_or(0),
    });
    if let Some(details) = native["subtitle"].as_str() {
        shown["state"] = json!(details);
    }
    shown
}
