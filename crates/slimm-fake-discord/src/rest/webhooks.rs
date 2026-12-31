// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Webhooks: made with the bot's right, used with nothing but their address.

use axum::Json;
use axum::body::Bytes;
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use serde::Deserialize;
use serde_json::{Value, json};

use super::live::plain;
use super::{Fake, error};
use crate::form::{self, Form};
use crate::seed::iso;

/// What one message may carry on a server without boosts.
pub const MAX_UPLOAD: usize = 10 << 20;

#[derive(Clone)]
pub struct Webhook {
    pub id: u64,
    pub channel: u64,
    pub name: String,
    pub token: String,
}

impl Webhook {
    fn json(&self, fake: &Fake) -> Value {
        let world = fake.world();
        json!({ "id": self.id.to_string(), "type": 1, "guild_id": world.guild.to_string(),
            "channel_id": self.channel.to_string(), "name": self.name, "avatar": null,
            "token": self.token, "application_id": world.people.id(1).to_string(),
            "user": world.people.user(1) })
    }
}

fn invalid() -> Response {
    error(StatusCode::BAD_REQUEST, 50035, "Invalid Form Body")
}

fn unknown_message() -> Response {
    error(StatusCode::NOT_FOUND, 10008, "Unknown Message")
}

/// Discord refuses its own names in a webhook's.
fn is_name(name: &str) -> bool {
    let lower = name.to_lowercase();
    let length = name.trim().chars().count();
    (1..=80).contains(&length) && !lower.contains("discord") && !lower.contains("clyde")
}

impl Fake {
    pub fn webhooks(&self) -> Vec<Webhook> {
        self.live().webhooks.clone()
    }

    /// Makes a webhook as somebody else with the right would.
    pub fn add_webhook(&self, channel: u64, name: &str) -> Webhook {
        let id = self.new_id();
        let hook = Webhook {
            id,
            channel,
            name: name.to_owned(),
            token: format!("hook-token-{id}"),
        };
        self.live().webhooks.push(hook.clone());
        self.tell(
            "WEBHOOKS_UPDATE",
            json!({ "channel_id": channel.to_string() }),
        );
        hook
    }

    pub fn remove_webhook(&self, id: u64) {
        self.live().webhooks.retain(|hook| hook.id != id);
    }

    /// Somebody who manages webhooks lets one write to another channel.
    pub fn move_webhook(&self, id: u64, to: u64) {
        let from = {
            let mut live = self.live();
            let mut all = live.webhooks.iter_mut();
            let hook = all.find(|hook| hook.id == id).expect("a webhook to move");
            std::mem::replace(&mut hook.channel, to)
        };
        for channel in [from, to] {
            let about = json!({ "channel_id": channel.to_string() });
            self.tell("WEBHOOKS_UPDATE", about);
        }
    }

    /// Moves one so that nobody hears of it, as when the event is late.
    pub fn move_webhook_quietly(&self, id: u64, to: u64) {
        let mut live = self.live();
        let mut all = live.webhooks.iter_mut();
        all.find(|hook| hook.id == id)
            .expect("a webhook to move")
            .channel = to;
    }

    /// The bytes behind a file that came with a message.
    pub fn upload(&self, id: u64) -> Option<Vec<u8>> {
        self.live().uploads.get(&id).cloned()
    }

    fn webhook(&self, id: u64, token: &str) -> Option<Webhook> {
        if self.faults().read(|plan| plan.refused_hooks.contains(&id)) {
            return None;
        }
        let live = self.live();
        let mut all = live.webhooks.iter();
        all.find(|hook| hook.id == id && hook.token == token)
            .cloned()
    }

    /// The answer when [`Fake::webhook`] has none.
    fn no_webhook(&self, id: u64) -> Response {
        match self.faults().read(|plan| plan.refused_hooks.contains(&id)) {
            true => error(
                StatusCode::UNAUTHORIZED,
                50027,
                "Invalid Webhook Token Provided",
            ),
            false => error(StatusCode::NOT_FOUND, 10015, "Unknown Webhook"),
        }
    }

    /// Where a webhook may write: its channel, or a thread of it.
    fn place(&self, hook: &Webhook, thread: Option<u64>) -> Option<u64> {
        let Some(thread) = thread else {
            return Some(hook.channel);
        };
        let chan = self.chan(thread)?;
        (chan.parent == Some(hook.channel)).then_some(thread)
    }

    /// Posts through a webhook, as another program that knows its address would.
    pub fn post_through(&self, hook: &Webhook, body: Value) -> u64 {
        let form = Form {
            json: body,
            files: Vec::new(),
        };
        let value = self.through(hook, hook.channel, form);
        value["id"].as_str().map_or(0, |id| id.parse().unwrap_or(0))
    }

    fn through(&self, hook: &Webhook, channel: u64, form: Form) -> Value {
        let body = &form.json;
        let name = body["username"].as_str().unwrap_or(&hook.name);
        let mut value = plain(
            json!({ "id": hook.id.to_string(), "username": name, "bot": true,
            "discriminator": "0000", "avatar": null, "global_name": null }),
        );
        value["webhook_id"] = json!(hook.id.to_string());
        value["made_up_avatar_url"] = body["avatar_url"].clone();
        value["made_up_allowed_mentions"] = body["allowed_mentions"].clone();
        for name in ["content", "embeds", "components", "flags"] {
            if !body[name].is_null() {
                value[name] = body[name].clone();
            }
        }
        if body["poll"].is_object() {
            value["poll"] = poll(self, &body["poll"]);
        }
        value["attachments"] = self.keep_files(channel, &form);
        mention(&mut value, &body["allowed_mentions"]);
        self.add(channel, value)
    }

    fn keep_files(&self, channel: u64, form: &Form) -> Value {
        let files = form.files.iter().map(|file| {
            let id = self.new_id();
            self.live().uploads.insert(id, file.bytes.clone());
            let about = form.json["attachments"].as_array().into_iter().flatten();
            let about = about.into_iter().find(|a| a["id"] == json!(file.at));
            let path = format!(
                "attachments/{channel}/{id}/{}",
                crate::cdn::escape(&file.name)
            );
            json!({ "id": id.to_string(), "filename": file.name, "size": file.bytes.len(),
                "url": crate::cdn::signed(self.base(), &path), "proxy_url": "",
                "description": about.map(|a| a["description"].clone()) })
        });
        files.collect()
    }
}

/// Fills in who a text reaches, as far as `allowed` lets it.
fn mention(value: &mut Value, allowed: &Value) {
    let content = value["content"].as_str().unwrap_or("").to_owned();
    let parses = |kind: &str| {
        let list = allowed["parse"].as_array();
        allowed.is_null() || list.is_some_and(|list| list.contains(&json!(kind)))
    };
    let names = |kind: &str| allowed[kind].as_array().cloned().unwrap_or_default();
    let reaches = |kind: &str, mark: &str| -> Vec<Value> {
        let named = names(kind);
        let ids = content
            .split('<')
            .filter_map(|part| part.strip_prefix(mark));
        let ids = ids.filter_map(|part| Some(part.split_once('>')?.0.to_owned()));
        ids.map(Value::String)
            .filter(|id| parses(kind) || named.contains(id))
            .collect()
    };
    let is_all = content.contains("@everyone") || content.contains("@here");
    value["mention_everyone"] = json!(is_all && parses("everyone"));
    value["mention_roles"] = json!(reaches("roles", "@&"));
    let people = reaches("users", "@");
    value["mentions"] = people
        .into_iter()
        .filter(|id| !id.as_str().is_some_and(|id| id.starts_with('&')))
        .map(|id| json!({ "id": id, "username": "somebody" }))
        .collect();
}

fn poll(fake: &Fake, asked: &Value) -> Value {
    let hours = asked["duration"].as_u64().unwrap_or(24);
    let answers = asked["answers"].as_array().into_iter().flatten();
    let answers: Vec<Value> = answers
        .zip(1..)
        .map(|(answer, id)| json!({ "answer_id": id, "poll_media": answer["poll_media"] }))
        .collect();
    json!({ "question": asked["question"], "answers": answers, "layout_type": 1,
        "allow_multiselect": asked["allow_multiselect"].as_bool().unwrap_or(false),
        "expiry": iso(fake.tick() + hours * 3_600_000),
        "results": { "is_finalized": false, "answer_counts": [] } })
}

/// What Discord refuses in a message.
fn is_body(form: &Form) -> bool {
    let body = &form.json;
    let content = body["content"].as_str().unwrap_or("");
    let embeds = body["embeds"].as_array().map_or(0, Vec::len);
    let has_any = !content.is_empty() || embeds > 0 || !form.files.is_empty();
    let answers = body["poll"]["answers"].as_array().map_or(0, Vec::len);
    let name = body["username"].as_str();
    (has_any || body["poll"].is_object() || !body["components"].is_null())
        && content.chars().count() <= 2000
        && embeds <= 10
        && form.files.len() <= 10
        && answers <= 10
        && name.is_none_or(is_name)
}

#[derive(Deserialize)]
pub struct How {
    #[serde(default)]
    wait: bool,
    thread_id: Option<u64>,
}

pub async fn create(
    State(fake): State<Fake>,
    Path(channel): Path<u64>,
    Json(body): Json<Value>,
) -> Response {
    let name = body["name"].as_str().unwrap_or("");
    let Some(chan) = fake.chan(channel).filter(|chan| !chan.is_thread()) else {
        return error(StatusCode::NOT_FOUND, 10003, "Unknown Channel");
    };
    if !is_name(name) {
        return invalid();
    }
    if fake.faults().read(|plan| plan.no_webhooks) {
        return error(StatusCode::FORBIDDEN, 50013, "Missing Permissions");
    }
    let held = fake
        .webhooks()
        .iter()
        .filter(|h| h.channel == chan.id)
        .count();
    if held >= 15 {
        return error(
            StatusCode::BAD_REQUEST,
            30007,
            "Maximum number of webhooks reached (15)",
        );
    }
    Json(fake.add_webhook(channel, name).json(&fake)).into_response()
}

pub async fn of_channel(State(fake): State<Fake>, Path(channel): Path<u64>) -> Json<Value> {
    let all = fake.webhooks();
    let own = all.iter().filter(|hook| hook.channel == channel);
    Json(own.map(|hook| hook.json(&fake)).collect())
}

pub async fn of_guild(State(fake): State<Fake>, Path(_guild): Path<u64>) -> Json<Value> {
    Json(fake.webhooks().iter().map(|h| h.json(&fake)).collect())
}

pub async fn look(State(fake): State<Fake>, Path((id, token)): Path<(u64, String)>) -> Response {
    match fake.webhook(id, &token) {
        Some(hook) => Json(hook.json(&fake)).into_response(),
        None => fake.no_webhook(id),
    }
}

pub async fn remove(State(fake): State<Fake>, Path((id, token)): Path<(u64, String)>) -> Response {
    if fake.webhook(id, &token).is_none() {
        return fake.no_webhook(id);
    }
    fake.remove_webhook(id);
    StatusCode::NO_CONTENT.into_response()
}

/// Words that the plan says Discord does not take.
fn refusal_of(fake: &Fake, words: &str) -> Option<Response> {
    let is_refused = |plan: &crate::faults::Plan| {
        !plan.refused_words.is_empty() && words.contains(&plan.refused_words)
    };
    let is_refused = fake.faults().read(is_refused);
    is_refused.then(|| error(StatusCode::BAD_REQUEST, 20_009, "Explicit content"))
}

pub async fn execute(
    State(fake): State<Fake>,
    Path((id, token)): Path<(u64, String)>,
    Query(how): Query<How>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let Some(hook) = fake.webhook(id, &token) else {
        return fake.no_webhook(id);
    };
    if body.len() > MAX_UPLOAD + (1 << 20) {
        return error(
            StatusCode::PAYLOAD_TOO_LARGE,
            40005,
            "Request entity too large",
        );
    }
    let Some(form) = form::read(&headers, &body).filter(is_body) else {
        return invalid();
    };
    if let Some(refused) = refusal_of(&fake, form.json["content"].as_str().unwrap_or("")) {
        return refused;
    }
    if let Some(refused) = fake.0.gate.take_post(how.thread_id.unwrap_or(hook.channel)) {
        return refused;
    }
    let is_forum = matches!(fake.chan(hook.channel).map(|c| c.kind), Some(15 | 16));
    let channel = match (is_forum, how.thread_id, form.json["thread_name"].as_str()) {
        (true, None, Some(name)) => fake.open_thread(hook.channel, None, name),
        (true, None, None) => {
            return error(
                StatusCode::BAD_REQUEST,
                220_001,
                "Webhooks posted to forum channels must have a thread_name or thread_id",
            );
        }
        (false, None, Some(_)) => {
            return error(
                StatusCode::BAD_REQUEST,
                220_003,
                "Webhooks can only create threads in forum channels",
            );
        }
        (_, thread, _) => match fake.place(&hook, thread) {
            Some(channel) => channel,
            None => return error(StatusCode::NOT_FOUND, 10003, "Unknown Channel"),
        },
    };
    let value = fake.through(&hook, channel, form);
    match how.wait {
        true => Json(value).into_response(),
        false => StatusCode::NO_CONTENT.into_response(),
    }
}

/// The message, if this webhook wrote it.
fn own(
    fake: &Fake,
    (id, token): (u64, &str),
    message: u64,
    how: &How,
) -> Result<(u64, Value), Box<Response>> {
    let hook = fake.webhook(id, token);
    let hook = hook.ok_or_else(|| Box::new(fake.no_webhook(id)))?;
    let channel = fake.place(&hook, how.thread_id);
    let channel = channel.ok_or_else(|| Box::new(unknown_message()))?;
    let value = fake.message(channel, message);
    let value = value.filter(|value| super::is_id(&value["webhook_id"], id));
    Ok((channel, value.ok_or_else(|| Box::new(unknown_message()))?))
}

pub async fn read(
    State(fake): State<Fake>,
    Path((id, token, message)): Path<(u64, String, u64)>,
    Query(how): Query<How>,
) -> Response {
    match own(&fake, (id, &token), message, &how) {
        Ok((_, value)) => Json(value).into_response(),
        Err(refusal) => *refusal,
    }
}

pub async fn edit(
    State(fake): State<Fake>,
    Path((id, token, message)): Path<(u64, String, u64)>,
    Query(how): Query<How>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let (channel, _) = match own(&fake, (id, &token), message, &how) {
        Ok(found) => found,
        Err(refusal) => return *refusal,
    };
    let Some(form) = form::read(&headers, &body) else {
        return invalid();
    };
    let content = form.json["content"].as_str().unwrap_or("");
    if content.chars().count() > 2000 {
        return invalid();
    }
    if let Some(refused) = refusal_of(&fake, content) {
        return refused;
    }
    let now = iso(fake.tick());
    let new = fake.keep_files(channel, &form);
    let value = fake.touch((channel, message), |value| {
        for name in ["content", "embeds"] {
            if let Some(part) = form.json.get(name) {
                value[name] = if part.is_null() && name == "content" {
                    json!("")
                } else {
                    part.clone()
                };
            }
        }
        if let Some(kept) = form.json["attachments"].as_array() {
            let mut files = value["attachments"].as_array().cloned().unwrap_or_default();
            files.retain(|file| kept.iter().any(|k| k["id"] == file["id"]));
            files.extend(new.as_array().into_iter().flatten().cloned());
            value["attachments"] = json!(files);
        }
        mention(value, &form.json["allowed_mentions"]);
        value["edited_timestamp"] = json!(now);
    });
    let value = value.expect("it was just there");
    fake.tell("MESSAGE_UPDATE", value.clone());
    Json(value).into_response()
}

pub async fn delete(
    State(fake): State<Fake>,
    Path((id, token, message)): Path<(u64, String, u64)>,
    Query(how): Query<How>,
) -> Response {
    match own(&fake, (id, &token), message, &how) {
        Ok((channel, _)) => {
            fake.delete(channel, message);
            StatusCode::NO_CONTENT.into_response()
        }
        Err(refusal) => *refusal,
    }
}
