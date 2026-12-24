// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A server with an owner, a member and one bot, spoken to in Discord's terms.

use axum::body::Body;
use axum::http::request::Builder;
use axum::http::{HeaderMap, Request, StatusCode};
use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;
use slimm_server::permissions::Permissions;
use tower::ServiceExt;
use uuid::Uuid;

use super::description::judge;
use super::files::form;
use super::support::app::{TestApp, call};

pub struct World {
    pub app: TestApp,
    /// The bot's slim-m token.
    pub bot: String,
    pub bot_uuid: String,
    /// Its number, which is also its application's.
    pub bot_id: String,
    pub guild: String,
    /// The general channel, by our id and by Discord's.
    pub general_uuid: String,
    pub general: String,
}

pub struct Reply {
    pub status: StatusCode,
    pub headers: HeaderMap,
    pub body: Value,
}

pub fn number(uuid: &str) -> String {
    let id = Uuid::parse_str(uuid).unwrap();
    Snowflake::from_uuid(id).unwrap().0.to_string()
}

pub fn now_ms() -> i64 {
    let since = std::time::UNIX_EPOCH.elapsed().unwrap();
    i64::try_from(since.as_millis()).unwrap()
}

pub const PLAIN: i64 = Permissions::VIEW_CHANNEL.bits()
    | Permissions::SEND_MESSAGES.bits()
    | Permissions::ATTACH_FILES.bits()
    | Permissions::ADD_REACTIONS.bits()
    | Permissions::MANAGE_MESSAGES.bits();

impl World {
    pub async fn start(name: &str) -> Self {
        Self::with(name, PLAIN).await
    }

    pub async fn with(name: &str, permissions: i64) -> Self {
        let app = TestApp::start(&format!("discord-{name}")).await;
        Self::in_app(app, permissions).await
    }

    pub async fn in_app(app: TestApp, permissions: i64) -> Self {
        let (bot, bot_uuid) = make_bot(&app, "helper", permissions).await;
        let general_uuid = app.general_channel().await;
        let mut world = Self {
            bot_id: number(&bot_uuid),
            general: number(&general_uuid),
            app,
            bot,
            bot_uuid,
            guild: String::new(),
            general_uuid,
        };
        let guilds = world.get("/users/@me/guilds").await;
        world.guild = guilds[0]["id"].as_str().unwrap().to_owned();
        world
    }

    pub async fn raw(&self, request: Request<Body>) -> Reply {
        let answer = self.app.router.clone().oneshot(request).await.unwrap();
        let (status, headers) = (answer.status(), answer.headers().clone());
        let bytes = axum::body::to_bytes(answer.into_body(), usize::MAX);
        let body = serde_json::from_slice(&bytes.await.unwrap()).unwrap_or(Value::Null);
        Reply {
            status,
            headers,
            body,
        }
    }

    /// One call as `token`, held against the description.
    pub async fn call_as(&self, token: &str, method: &str, path: &str, body: Value) -> Reply {
        let request = Request::builder().header("authorization", format!("Bot {token}"));
        self.send(request, (method, path), body).await
    }

    /// One call without signing in, for an address that holds its own token.
    pub async fn bare(&self, method: &str, path: &str, body: Value) -> Reply {
        self.send(Request::builder(), (method, path), body).await
    }

    /// One call as the bot, a form with these files: the part, its name and its text.
    pub async fn form(
        &self,
        (method, path): (&str, &str),
        payload: Value,
        files: &[(&str, &str, &str)],
    ) -> Reply {
        let request = Request::builder()
            .method(method)
            .uri(format!("/api/v10{path}"))
            .header("authorization", format!("Bot {}", self.bot))
            .header("content-type", "multipart/form-data; boundary=b")
            .body(Body::from(form(&payload.to_string(), files)));
        let reply = self.raw(request.unwrap()).await;
        judge(method, path, reply.status, &reply.body);
        reply
    }

    /// The same without signing in.
    pub async fn bare_form(
        &self,
        (method, path): (&str, &str),
        payload: Value,
        files: &[(&str, &str, &str)],
    ) -> Reply {
        let request = Request::builder()
            .method(method)
            .uri(format!("/api/v10{path}"))
            .header("content-type", "multipart/form-data; boundary=b")
            .body(Body::from(form(&payload.to_string(), files)));
        let reply = self.raw(request.unwrap()).await;
        judge(method, path, reply.status, &reply.body);
        reply
    }

    /// One call as the bot, with a reason for the moderation log.
    pub async fn call_because(&self, asked: (&str, &str), body: Value, reason: &str) -> Reply {
        let request = Request::builder()
            .header("authorization", format!("Bot {}", self.bot))
            .header("x-audit-log-reason", reason);
        self.send(request, asked, body).await
    }

    async fn send(&self, request: Builder, (method, path): (&str, &str), body: Value) -> Reply {
        let request = request.method(method).uri(format!("/api/v10{path}"));
        let request = match body {
            Value::Null => request.body(Body::empty()),
            body => request
                .header("content-type", "application/json")
                .body(Body::from(body.to_string())),
        };
        let reply = self.raw(request.unwrap()).await;
        judge(method, path, reply.status, &reply.body);
        reply
    }

    pub async fn call(&self, method: &str, path: &str, body: Value) -> Reply {
        self.call_as(&self.bot, method, path, body).await
    }

    /// A call that has to work; its body.
    pub async fn ok(&self, method: &str, path: &str, body: Value) -> Value {
        let reply = self.call(method, path, body).await;
        assert!(
            reply.status.is_success(),
            "{method} {path}: {} {}",
            reply.status,
            reply.body
        );
        reply.body
    }

    pub async fn get(&self, path: &str) -> Value {
        self.ok("GET", path, Value::Null).await
    }

    /// A call that has to fail with this status and Discord error code.
    pub async fn refused(&self, asked: (&str, &str), body: Value, status: u16, code: u64) -> Value {
        let reply = self.call(asked.0, asked.1, body).await;
        assert_eq!(
            (reply.status.as_u16(), reply.body["code"].as_u64()),
            (status, Some(code)),
            "{asked:?} {}",
            reply.body
        );
        reply.body
    }

    /// Says something as the bot in the general channel.
    pub async fn say(&self, message: Value) -> Value {
        let path = format!("/channels/{}/messages", self.general);
        self.ok("POST", &path, message).await
    }

    /// Says something as a person, over the native API.
    pub async fn person_says(&self, token: &str, text: &str) -> Value {
        let path = format!("/channels/{}/messages", self.general_uuid);
        let body = json!({"id": Uuid::now_v7(), "content": text});
        self.native(token, "POST", &path, body).await
    }

    pub async fn native(&self, token: &str, method: &str, path: &str, body: Value) -> Value {
        let body = (!body.is_null()).then_some(body);
        let (status, said) = call(&self.app.router, method, path, Some(token), body).await;
        assert!(status.is_success(), "{method} {path}: {status} {said}");
        said
    }

    pub async fn member_reads(&self, path: &str) -> Value {
        self.native(&self.app.member.token, "GET", path, Value::Null)
            .await
    }

    pub fn member_number(&self) -> String {
        number(&self.app.member.id.to_string())
    }
}

pub async fn make_bot(app: &TestApp, name: &str, permissions: i64) -> (String, String) {
    let body = json!({"username": name, "permissions": permissions});
    let (status, made) = app
        .call("POST", "/bots", &app.admin.token, Some(body))
        .await;
    assert!(status.is_success(), "{status} {made}");
    let text = |key: &str| made[key].as_str().unwrap().to_owned();
    (
        text("token"),
        made["bot"]["user_id"].as_str().unwrap().to_owned(),
    )
}
