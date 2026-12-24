// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Installing a module that hooks into messages or permission checks, with a
//! canned wasm reply, and sending through the real routes.

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, MessageId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{
    DockProvenance, HookDecl, HookKind, InstallModuleRequest, ModuleExtensionPointSpec,
    ModulePermissionSpec, ModulePlatform, ModuleRuntimeLimits,
};

use super::module_world::World;
use super::wasm_fixtures::{canned_ok_wasm, canned_raw_wasm, sha256_hex};

/// A module whose every hook answers with `reply`, as the module's `output` text.
pub fn answering(reply: &Value) -> Vec<u8> {
    let response = json!({ "ok": true, "output": reply.to_string() });
    canned_raw_wasm(response.to_string().as_bytes())
}

/// A module that traps the moment it is run.
pub fn trapping() -> Vec<u8> {
    wat::parse_str(
        r#"(module
            (memory (export "memory") 1)
            (func (export "alloc") (param $len i32) (result i32) (i32.const 0))
            (func (export "run") (param $in_ptr i32) (param $in_len i32) (result i64)
                unreachable))"#,
    )
    .expect("trapping wasm fixture must parse")
}

/// A module that rewrites the message to its own input, with each quote and backslash turned
/// into an apostrophe, so what it was sent is what gets stored.
pub fn rewrites_to_its_input() -> Vec<u8> {
    let prefix = r#"{"ok":true,"output":"{\"content\":\""#;
    let plen = prefix.len();
    let data = prefix.replace('\\', "\\\\").replace('"', "\\\"");
    let text = format!(
        r#"(module
            (memory (export "memory") 1)
            (data (i32.const 1024) "{data}")
            (func (export "alloc") (param $len i32) (result i32) (i32.const 8192))
            (func (export "run") (param $in_ptr i32) (param $in_len i32) (result i64)
                (local $i i32) (local $b i32) (local $out i32)
                (local.set $out (i32.add (i32.const 1024) (i32.const {plen})))
                (block $done
                    (loop $loop
                        (br_if $done (i32.ge_u (local.get $i) (local.get $in_len)))
                        (local.set $b (i32.load8_u (i32.add (local.get $in_ptr) (local.get $i))))
                        (if (i32.or (i32.eq (local.get $b) (i32.const 34))
                                    (i32.eq (local.get $b) (i32.const 92)))
                            (then (local.set $b (i32.const 39))))
                        (i32.store8 (i32.add (local.get $out) (local.get $i)) (local.get $b))
                        (local.set $i (i32.add (local.get $i) (i32.const 1)))
                        (br $loop)))
                (i32.store8 (i32.add (local.get $out) (local.get $in_len)) (i32.const 92))
                (i32.store8 (i32.add (local.get $out) (i32.add (local.get $in_len) (i32.const 1))) (i32.const 34))
                (i32.store8 (i32.add (local.get $out) (i32.add (local.get $in_len) (i32.const 2))) (i32.const 125))
                (i32.store8 (i32.add (local.get $out) (i32.add (local.get $in_len) (i32.const 3))) (i32.const 34))
                (i32.store8 (i32.add (local.get $out) (i32.add (local.get $in_len) (i32.const 4))) (i32.const 125))
                (i64.or (i64.shl (i64.const 1024) (i64.const 32))
                    (i64.extend_i32_u (i32.add (local.get $in_len) (i32.const {tail}))))))"#,
        tail = plen + 5
    );
    wat::parse_str(&text).expect("rewrites-to-input wasm fixture must parse")
}

/// A module that answers `hit` when the input it is sent contains `needle`, and `miss` otherwise,
/// the way a word filter decides.
pub fn when_sent(needle: &str, hit: &Value, miss: &Value) -> Vec<u8> {
    when_sent_after(0, needle, hit, miss)
}

/// Fills of 64 KiB that leave a run just under its 10 million fuel.
pub const NEARLY_ALL_FUEL: u32 = 9_600;

/// [`when_sent`] after `fills` rounds of filling 64 KiB, each about a thousand fuel and little time.
pub fn when_sent_after(fills: u32, needle: &str, hit: &Value, miss: &Value) -> Vec<u8> {
    let work = format!(
        "(loop $l
            (memory.fill (i32.const 65536) (i32.const 0) (i32.const 65536))
            (local.set $t (i32.add (local.get $t) (i32.const 1)))
            (br_if $l (i32.lt_u (local.get $t) (i32.const {fills}))))"
    );
    working_filter(if fills == 0 { "" } else { &work }, needle, hit, miss)
}

/// [`when_sent`] after `fills` rounds of filling 64 KiB for every byte of its input, the way a
/// module that reads its text slowly spends its fuel.
pub fn when_sent_per_byte(fills: u32, needle: &str, hit: &Value, miss: &Value) -> Vec<u8> {
    let work = format!(
        "(loop $l
            (memory.fill (i32.const 65536) (i32.const 0) (i32.const 65536))
            (local.set $t (i32.add (local.get $t) (i32.const 1)))
            (br_if $l (i32.lt_u (local.get $t) (i32.mul (local.get $len) (i32.const {fills})))))"
    );
    working_filter(&work, needle, hit, miss)
}

/// [`when_sent`] after `turns` of a bare loop, the way a module that computes spends its fuel.
pub fn when_sent_turning(turns: u32, needle: &str, hit: &Value, miss: &Value) -> Vec<u8> {
    let work = format!(
        "(loop $l
            (local.set $t (i32.add (local.get $t) (i32.const 1)))
            (br_if $l (i32.lt_u (local.get $t) (i32.const {turns}))))"
    );
    working_filter(&work, needle, hit, miss)
}

fn working_filter(work: &str, needle: &str, hit: &Value, miss: &Value) -> Vec<u8> {
    let wire = |reply: &Value| json!({ "ok": true, "output": reply.to_string() }).to_string();
    let (hit, miss) = (wire(hit), wire(miss));
    let escape = |text: &str| text.replace('\\', "\\\\").replace('"', "\\\"");
    let text = format!(
        r#"(module
            (memory (export "memory") 2)
            (func $work (param $len i32) (local $t i32) {work})
            (data (i32.const 1024) "{hit_data}")
            (data (i32.const 3072) "{miss_data}")
            (data (i32.const 5120) "{needle_data}")
            (func (export "alloc") (param $len i32) (result i32) (i32.const 8192))
            (func $found (param $p i32) (param $n i32) (result i32)
                (local $i i32) (local $j i32)
                (block $absent
                    (loop $outer
                        (br_if $absent (i32.gt_u (i32.add (local.get $i) (i32.const {needle_len})) (local.get $n)))
                        (local.set $j (i32.const 0))
                        (block $mismatch
                            (loop $inner
                                (if (i32.ge_u (local.get $j) (i32.const {needle_len})) (then (return (i32.const 1))))
                                (br_if $mismatch (i32.ne
                                    (i32.load8_u (i32.add (local.get $p) (i32.add (local.get $i) (local.get $j))))
                                    (i32.load8_u (i32.add (i32.const 5120) (local.get $j)))))
                                (local.set $j (i32.add (local.get $j) (i32.const 1)))
                                (br $inner)))
                        (local.set $i (i32.add (local.get $i) (i32.const 1)))
                        (br $outer)))
                (i32.const 0))
            (func (export "run") (param $in_ptr i32) (param $in_len i32) (result i64)
                (call $work (local.get $in_len))
                (if (result i64) (call $found (local.get $in_ptr) (local.get $in_len))
                    (then (i64.or (i64.shl (i64.const 1024) (i64.const 32)) (i64.const {hit_len})))
                    (else (i64.or (i64.shl (i64.const 3072) (i64.const 32)) (i64.const {miss_len}))))))"#,
        hit_data = escape(&hit),
        miss_data = escape(&miss),
        needle_data = escape(needle),
        needle_len = needle.len(),
        hit_len = hit.len(),
        miss_len = miss.len(),
    );
    wat::parse_str(&text).expect("when-sent wasm fixture must parse")
}

pub fn interceptor(hook: &str, phase: &str, reads: &[&str]) -> HookDecl {
    HookDecl {
        kind: HookKind::Interceptor,
        hook: hook.into(),
        phase: phase.into(),
        reads: reads.iter().map(ToString::to_string).collect(),
    }
}

pub fn permission_hook(action: &str) -> HookDecl {
    HookDecl {
        kind: HookKind::Permission,
        hook: action.into(),
        phase: String::new(),
        reads: Vec::new(),
    }
}

/// A runtime with so few blocking threads that [`hold_threads`] can leave module runs none.
pub fn starvable_runtime(threads: usize) -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .max_blocking_threads(threads)
        .build()
        .unwrap()
}

/// Threads kept busy until this is dropped.
pub struct HeldThreads {
    _until: Vec<std::sync::mpsc::Sender<()>>,
}

/// Takes `count` blocking threads of the current runtime, and returns once it has them.
pub async fn hold_threads(count: usize) -> HeldThreads {
    let mut until = Vec::new();
    for _ in 0..count {
        let (release, released) = std::sync::mpsc::channel::<()>();
        let (taken, has_it) = tokio::sync::oneshot::channel();
        tokio::task::spawn_blocking(move || {
            let _ = taken.send(());
            let _ = released.recv();
        });
        has_it.await.unwrap();
        until.push(release);
    }
    HeldThreads { _until: until }
}

pub struct HookModule<'a> {
    pub id: &'a str,
    pub wasm: Vec<u8>,
    pub hooks: Vec<HookDecl>,
}

impl World {
    /// Installs and enables a module with `hooks`, approved for the capability each kind needs.
    pub async fn install_hook_module(&self, module: HookModule<'_>) {
        let HookModule { id, wasm, hooks } = module;
        let sha256 = sha256_hex(&wasm);
        let mut approved: Vec<String> = Vec::new();
        if hooks.iter().any(|h| h.kind == HookKind::Interceptor) {
            approved.push("interceptors".into());
        }
        if hooks.iter().any(|h| h.kind == HookKind::Permission) {
            approved.push("permission.hook".into());
        }
        let platform = ModulePlatform {
            addon_api: 3,
            hooks,
            ..ModulePlatform::default()
        };
        self.store
            .install_module_from_dock(
                InstallModuleRequest {
                    id,
                    name: id,
                    version: "0.1.0",
                    artifact_sha256: &sha256,
                    approved_capabilities: &approved,
                    runtime_limits: &ModuleRuntimeLimits::default(),
                    permissions: &[],
                    extension_points: &[],
                },
                &wasm,
                &DockProvenance {
                    manifest_json: None,
                    host_capabilities: &approved,
                    source_repo: None,
                    network_hosts: &[],
                    local_network_approved: false,
                    schedules: &[],
                    platform: &platform,
                    web_page: None,
                },
            )
            .await
            .unwrap();
        self.store.set_module_enabled(id, true).await.unwrap();
    }

    /// Sends `count` messages in turn from `nia` and two more members, so a hook that fails here
    /// fails for several senders.
    pub async fn several_say(&self, channel: ChannelId, count: usize) -> Vec<(u16, Value)> {
        let mut tokens = vec![self.token.clone()];
        for name in ["omar", "pia"] {
            let member = self.store.create_user(name, name).await.unwrap();
            let session = self.store.open_session(member.id, "cli").await.unwrap();
            tokens.push(session.access_token);
        }
        let uri = format!("/channels/{channel}/messages");
        let mut answers = Vec::new();
        for n in 0..count {
            let body = json!({
                "id": MessageId::generate().to_string(),
                "content": format!("message {n}"),
            });
            let token = &tokens[n % tokens.len()];
            answers.push(self.call_json_as(token, ("POST", &uri), body).await);
        }
        answers
    }

    /// Posts `content` to `channel` as `nia`; the status and the JSON body.
    pub async fn say(&self, channel: ChannelId, content: &str) -> (u16, Value) {
        let body = json!({ "id": MessageId::generate().to_string(), "content": content });
        self.call_json("POST", &format!("/channels/{channel}/messages"), body)
            .await
    }

    /// Edits message `id` as `nia`.
    pub async fn edit(&self, channel: ChannelId, id: &str, content: &str) -> (u16, Value) {
        self.call_json(
            "PATCH",
            &format!("/channels/{channel}/messages/{id}"),
            json!({ "content": content }),
        )
        .await
    }

    pub async fn call_json(&self, method: &str, uri: &str, body: Value) -> (u16, Value) {
        self.call_json_as(&self.token, (method, uri), body).await
    }

    /// [`World::call_json`] with someone else's bearer `token`, a bot's say. What its hook runs
    /// leave behind is written down by the time this returns.
    pub async fn call_json_as(&self, token: &str, to: (&str, &str), body: Value) -> (u16, Value) {
        let answer = self.answer_to(token, to, body).await;
        self.state.dock.hooks().settle(&self.state).await;
        answer
    }

    /// [`World::call_json_as`] as the caller sees it: back as soon as the server answered.
    pub async fn answer_to(
        &self,
        token: &str,
        (method, uri): (&str, &str),
        body: Value,
    ) -> (u16, Value) {
        let request = Request::builder()
            .method(method)
            .uri(uri)
            .header("authorization", format!("Bearer {token}"))
            .header("content-type", "application/json")
            .body(Body::from(body.to_string()))
            .unwrap();
        let response = tower::ServiceExt::oneshot(self.router.clone(), request)
            .await
            .unwrap();
        let status = response.status().as_u16();
        let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .unwrap();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    /// How many times `command` has run for `module`, summed over the hooks that keep their own stats.
    pub async fn runs_of(&self, module: &str, command: &str) -> i64 {
        let stats = self.store.module_run_stats().await.unwrap();
        let own = format!("{command}:");
        stats.get(module).map_or(0, |all| {
            all.iter()
                .filter(|s| s.command == command || s.command.starts_with(&own))
                .map(|s| s.run_count)
                .sum()
        })
    }
}

/// Installs `widget`, an app nia may launch.
pub async fn install_surface_app(w: &World) {
    let wasm = canned_ok_wasm("done");
    let sha256 = sha256_hex(&wasm);
    let point = |kind, command| ModuleExtensionPointSpec {
        kind,
        name: "surf",
        description: None,
        permission: Some("play"),
        command,
        language: None,
    };
    w.store
        .install_module_with_artifact(
            InstallModuleRequest {
                id: "widget",
                name: "Widget",
                version: "0.1.0",
                artifact_sha256: &sha256,
                approved_capabilities: &[],
                runtime_limits: &ModuleRuntimeLimits::default(),
                permissions: &[ModulePermissionSpec {
                    key: "play",
                    name: "Play",
                    description: "launch it",
                }],
                extension_points: &[point("command", None), point("app", Some("surf"))],
            },
            &wasm,
        )
        .await
        .unwrap();
    w.store.set_module_enabled("widget", true).await.unwrap();
    let role = w
        .store
        .create_role("players", Permissions::NONE, false)
        .await
        .unwrap();
    w.store.assign_role(w.user.id, role).await.unwrap();
    w.store
        .grant_module_permission(role, "widget", "play")
        .await
        .unwrap();
}
