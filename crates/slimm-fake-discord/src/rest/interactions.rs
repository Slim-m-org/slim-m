// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Commands and buttons people press in the made-up server, and who owns it.

use std::sync::atomic::Ordering::Relaxed;
use std::time::Duration;

use axum::Json;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use serde_json::{Value, json};

use super::{Fake, error};
use crate::seed::{mix, snowflake};

impl Fake {
    pub fn owner(&self) -> u64 {
        self.0.owner.load(Relaxed)
    }

    /// Hands the server to somebody else, as Discord announces it.
    pub fn give_to(&self, user: u64) {
        self.0.owner.store(user, Relaxed);
        let mut guild = super::guild::guild_json(self.world());
        guild["owner_id"] = json!(user.to_string());
        let _ = self.0.events.send(("GUILD_UPDATE", guild));
    }

    pub fn remove_bot(&self) {
        self.0.removed.store(true, Relaxed);
        let id = self.world().guild.to_string();
        let _ = self.0.events.send(("GUILD_DELETE", json!({ "id": id })));
    }

    pub fn is_removed(&self) -> bool {
        self.0.removed.load(Relaxed)
    }

    pub fn commands(&self) -> Vec<Value> {
        self.0.commands.lock().expect("no panic holds this").clone()
    }

    /// Person `user` uses `/move <action>`; returns what the bot answered within three seconds.
    pub async fn command(&self, user: u64, action: &str, code: Option<&str>) -> Option<Value> {
        let options = code.map_or(
            json!([]),
            |code| json!([{ "name": "code", "type": 3, "value": code }]),
        );
        let data = json!({ "id": "31", "name": "move", "type": 1,
            "options": [{ "name": action, "type": 1, "options": options }] });
        self.interact(2, user, data).await
    }

    pub async fn press(&self, user: u64, custom_id: &str) -> Option<Value> {
        self.interact(
            3,
            user,
            json!({ "custom_id": custom_id, "component_type": 2 }),
        )
        .await
    }

    async fn interact(&self, kind: u64, user: u64, data: Value) -> Option<Value> {
        let id = snowflake(
            crate::cdn::now_secs() * 1000,
            mix(&[user, self.0.answers.lock().ok()?.len() as u64]),
        );
        let person = (0..self.world().people.count)
            .find(|n| self.world().people.id(*n) == user)
            .map_or_else(
                || json!({ "id": user.to_string(), "username": "stranger" }),
                |n| self.world().people.user(n),
            );
        // Everyone who asks holds Administrator, so only ownership can tell them apart.
        let event = json!({
            "id": id.to_string(), "application_id": self.world().people.id(1).to_string(), "type": kind,
            "token": format!("token-{id}"), "version": 1, "guild_id": self.world().guild.to_string(),
            "channel_id": self.world().channels[6].id.to_string(), "data": data,
            "member": { "user": person, "roles": [], "permissions": "8" },
        });
        self.0.events.send(("INTERACTION_CREATE", event)).ok()?;
        for _ in 0..300 {
            if let Some(answer) = self.0.answers.lock().ok()?.get(&id) {
                return Some(answer.clone());
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        None
    }
}

pub async fn register(State(fake): State<Fake>, Json(command): Json<Value>) -> Response {
    let mut commands = fake.0.commands.lock().expect("no panic holds this");
    commands.retain(|c| c["name"] != command["name"]);
    commands.push(command.clone());
    (StatusCode::CREATED, Json(command)).into_response()
}

pub async fn answer(
    State(fake): State<Fake>,
    Path((id, _token)): Path<(u64, String)>,
    Json(body): Json<Value>,
) -> Response {
    let mut answers = fake.0.answers.lock().expect("no panic holds this");
    if answers.contains_key(&id) {
        return error(
            StatusCode::BAD_REQUEST,
            40060,
            "Interaction has already been acknowledged.",
        );
    }
    answers.insert(id, body);
    StatusCode::NO_CONTENT.into_response()
}
