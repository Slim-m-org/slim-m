// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The interceptor chain on a message before it is stored: reject, then
//! annotate, then rewrite, each phase ordered by the admin's priority.

use std::collections::HashSet;

use serde_json::{Map, Value, json};

use super::registry::{Entry, Snapshot};
use super::round::{Round, Verdict};
use super::short;
use crate::arrange::object_of;
use crate::http::AppState;
use crate::http::dock::PHASES;
use crate::http::error::ApiError;
use crate::http::messages::validate_content;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::module_runtime::INTERCEPTOR_CONTRACT;
use crate::store::HookDecl;

pub(super) const COMMAND: &str = "@intercept";
const MAX_NOTE_KEYS: usize = 8;
const MAX_NOTE_KEY_CHARS: usize = 32;
const MAX_NOTE_VALUE_CHARS: usize = 256;

/// Where in a message's life the chain runs.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum HookPoint {
    PreSend,
    PreEdit,
}

impl HookPoint {
    fn name(self) -> &'static str {
        match self {
            HookPoint::PreSend => "message.pre_send",
            HookPoint::PreEdit => "message.pre_edit",
        }
    }
}

/// A message about to be stored, as the path that received it knows it.
pub(crate) struct Draft<'a> {
    pub(crate) point: HookPoint,
    pub(crate) channel_id: ChannelId,
    pub(crate) actor: UserId,
    pub(crate) reply_to: Option<MessageId>,
    /// `None` when the write leaves the text as it is, such as an idempotent retry.
    pub(crate) content: Option<&'a str>,
    /// Whether the message may have no text (attachments or a forward carry it).
    pub(crate) carries_more: bool,
    /// A module that posts is not filtered by its own interceptors.
    pub(crate) own_module: Option<&'a str>,
}

/// What the chain decided; `content` is `Some` only when a rewrite changed it.
#[derive(Default)]
pub(crate) struct Intercepted {
    pub(crate) content: Option<String>,
    pub(crate) annotations: Vec<(String, Map<String, Value>)>,
}

impl Intercepted {
    /// The text to store: the rewrite if there was one, else the sender's own.
    pub(crate) fn text<'a>(&'a self, original: &'a str) -> &'a str {
        self.content.as_deref().unwrap_or(original)
    }

    /// Stores what modules annotated the message with; a failure is logged, never the sender's.
    pub(crate) async fn save_annotations(&self, state: &AppState, message: MessageId) {
        for (module_id, notes) in &self.annotations {
            let data = Value::Object(notes.clone()).to_string();
            if let Err(err) = state
                .store
                .save_message_annotations(message, module_id, &data)
                .await
            {
                tracing::warn!(%err, module = %module_id, "could not store a message annotation");
            }
        }
    }
}

/// What one run of the chain reads as `content`.
#[derive(Clone, Copy)]
pub(super) enum Target {
    /// The message's own text; `carries_more` lets a rewrite empty it.
    Content { carries_more: bool },
    /// A caption, label or embed text: never annotated, and a rewrite must fit `max_chars`.
    Field { max_chars: usize },
}

/// One text the chain is asked about besides the content, and the characters a rewrite may have.
pub(super) type Question = (String, usize);

/// One message on its way through the chain, its runs charged to `round`.
pub(super) struct Pass<'a, 'r> {
    pub(super) round: &'a mut Round<'r>,
    pub(super) snapshot: &'a Snapshot,
    pub(super) draft: &'a Draft<'a>,
    pub(super) is_bot: bool,
    /// The modules that already looked at all the texts left, see `rest`.
    pub(super) finished: HashSet<&'a str>,
}

impl<'a, 'r> Pass<'a, 'r> {
    pub(super) async fn open(
        round: &'a mut Round<'r>,
        snapshot: &'a Snapshot,
        draft: &'a Draft<'a>,
    ) -> Pass<'a, 'r> {
        let is_bot = reads_bot(&snapshot.interceptors, draft.point)
            && round.state.store.is_bot(draft.actor).await.unwrap_or(false);
        Pass {
            round,
            snapshot,
            draft,
            is_bot,
            finished: HashSet::new(),
        }
    }

    /// Runs the chain on `original`; `rest` is what it is asked about after this.
    pub(super) async fn run(
        &mut self,
        original: &str,
        target: Target,
        rest: &[Question],
    ) -> Result<Intercepted, ApiError> {
        let (draft, snapshot) = (self.draft, self.snapshot);
        let together = self.look_at_the_rest(original, rest);
        let mut out = Intercepted::default();
        let mut text = original.to_owned();
        let phases = PHASES
            .iter()
            .filter(|phase| matches!(target, Target::Content { .. }) || **phase != "annotate");
        for &phase in phases {
            let stage = snapshot
                .interceptors
                .iter()
                .filter(|e| applies(e, draft) && e.decl.phase == phase);
            for entry in stage {
                let module = entry.module.id.as_str();
                if self.finished.contains(module) {
                    if let Some(joined) = together.asked_of(module)
                        && phase != "annotate"
                    {
                        self.check_together(entry, joined).await?;
                    }
                    continue;
                }
                let asked = (text.as_str(), 1);
                let sent = input((draft, self.is_bot), &entry.decl, asked, &out.annotations);
                let verdict = self.round.run(entry, (COMMAND, &sent)).await?;
                match verdict_step(verdict, phase, target) {
                    Ok(Step::Allow) => {}
                    Ok(Step::Reject(reason)) => return Err(rejection(entry, &reason)),
                    Ok(Step::Notes(notes)) => {
                        out.annotations.push((entry.module.id.clone(), notes));
                    }
                    Ok(Step::Rewrite(new)) => {
                        text = new;
                        out.content = Some(text.clone());
                    }
                    Err(why) => self.unchecked(entry, &why)?,
                }
            }
        }
        Ok(out)
    }

    /// Goes on without `entry`'s answer, or refuses the message when its admin asked for that.
    pub(super) fn unchecked(&self, entry: &Entry, why: &str) -> Result<(), ApiError> {
        let hook = self.draft.point.name();
        tracing::info!(module = %entry.module.id, hook, %why, "interceptor failed");
        if entry.fail_closed {
            return Err(ApiError::ForbiddenDetail(format!(
                "{} could not check this message, so it was not sent",
                entry.module.name
            )));
        }
        Ok(())
    }
}

/// The module of each interceptor that runs for `draft`, one item per run on one text.
pub(super) fn hooked<'s>(
    snapshot: &'s Snapshot,
    draft: &Draft<'_>,
) -> impl Iterator<Item = &'s str> {
    let entries = snapshot.interceptors.iter();
    entries
        .filter(|e| applies(e, draft))
        .map(|e| e.module.id.as_str())
}

/// Whether `entry` runs for `draft`: it hooks this point, and the message is not its own module's.
pub(super) fn applies(entry: &Entry, draft: &Draft<'_>) -> bool {
    entry.decl.hook == draft.point.name() && draft.own_module != Some(entry.module.id.as_str())
}

/// Whether any interceptor at `point` asks to be told if the sender is a bot.
fn reads_bot(entries: &[Entry], point: HookPoint) -> bool {
    entries
        .iter()
        .any(|e| e.decl.hook == point.name() && e.decl.reads.iter().any(|r| r == "is_bot"))
}

pub(super) fn rejection(entry: &Entry, reason: &str) -> ApiError {
    ApiError::ForbiddenDetail(format!(
        "{} blocked this message: {reason}",
        entry.module.name
    ))
}

/// What one module's reply asks the chain to do.
pub(super) enum Step {
    Allow,
    Reject(String),
    Notes(Map<String, Value>),
    Rewrite(String),
}

fn verdict_step(verdict: Verdict, phase: &str, target: Target) -> Result<Step, String> {
    match verdict {
        Verdict::Unavailable(limit) => Err(limit.into()),
        Verdict::Failed(why) => Err(why.into()),
        Verdict::Reply(reply) => {
            let value: Value = serde_json::from_str(&reply).map_err(|_| "reply is not JSON")?;
            match phase {
                "reject" => reject_step(&value),
                "annotate" => notes_step(&value),
                _ => rewrite_step(&value, target),
            }
        }
    }
}

pub(super) fn reject_step(reply: &Value) -> Result<Step, String> {
    match reply.get("action").and_then(Value::as_str) {
        Some("allow") => Ok(Step::Allow),
        Some("reject") => {
            let reason = reply.get("reason").and_then(Value::as_str).unwrap_or("");
            Ok(Step::Reject(short(reason)))
        }
        _ => Err("reply has no action of allow or reject".into()),
    }
}

fn notes_step(reply: &Value) -> Result<Step, String> {
    let Some(notes) = reply.get("annotations").and_then(Value::as_object) else {
        return Err("reply has no annotations object".into());
    };
    if notes.len() > MAX_NOTE_KEYS {
        return Err("too many annotations".into());
    }
    let fits = notes.iter().all(|(k, v)| {
        k.chars().count() <= MAX_NOTE_KEY_CHARS
            && v.as_str()
                .is_some_and(|s| s.chars().count() <= MAX_NOTE_VALUE_CHARS)
    });
    if !fits {
        return Err("an annotation is not short text".into());
    }
    Ok(Step::Notes(notes.clone()))
}

fn rewrite_step(reply: &Value, target: Target) -> Result<Step, String> {
    let Some(content) = reply.get("content") else {
        return Ok(Step::Allow);
    };
    let Some(content) = content.as_str() else {
        return Err("content is not text".into());
    };
    if crate::http::module_host::hides_text(content) {
        return Err("rewritten text hides characters".into());
    }
    let stored = match target {
        Target::Content { carries_more } => validate_content(content, carries_more)
            .map_err(|_| "rewritten text is not allowed")?
            .into_owned(),
        Target::Field { max_chars } => {
            let trimmed = content.trim();
            if trimmed.is_empty() || trimmed.chars().count() > max_chars {
                return Err("rewritten text does not fit where it goes".into());
            }
            trimmed.to_owned()
        }
    };
    Ok(Step::Rewrite(stored))
}

/// What the module is sent: only the fields its manifest declared, and how many texts `text` joins
/// when it is more than one.
pub(super) fn input(
    (draft, is_bot): (&Draft<'_>, bool),
    decl: &HookDecl,
    (text, texts): (&str, usize),
    notes: &[(String, Map<String, Value>)],
) -> String {
    let mut message = Map::new();
    for field in &decl.reads {
        let value = match field.as_str() {
            "content" => json!(text),
            "channel_id" => json!(draft.channel_id.to_string()),
            "is_bot" => json!(is_bot),
            "reply_to_id" => json!(draft.reply_to.map(|id| id.to_string())),
            "annotations" => Value::Object(object_of(
                notes
                    .iter()
                    .map(|(module, n)| (module.clone(), Value::Object(n.clone()))),
            )),
            _ => continue,
        };
        message.insert(field.clone(), value);
    }
    let mut sent = json!({
        "$slim": format!("interceptor/{INTERCEPTOR_CONTRACT}"),
        "hook": draft.point.name(),
        "phase": decl.phase,
        "message": message,
    });
    if texts > 1 {
        sent["joined"] = json!(texts);
    }
    sent.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::HookKind;

    const CONTENT: Target = Target::Content {
        carries_more: false,
    };

    fn draft() -> Draft<'static> {
        Draft {
            point: HookPoint::PreSend,
            channel_id: ChannelId::generate(),
            actor: UserId::generate(),
            reply_to: None,
            content: Some("the original"),
            carries_more: false,
            own_module: None,
        }
    }

    fn decl(reads: &[&str]) -> HookDecl {
        HookDecl {
            kind: HookKind::Interceptor,
            hook: "message.pre_send".into(),
            phase: "reject".into(),
            reads: reads.iter().map(ToString::to_string).collect(),
        }
    }

    fn sent(reads: &[&str]) -> Value {
        let text = input((&draft(), true), &decl(reads), ("now", 1), &[]);
        serde_json::from_str(&text).unwrap()
    }

    #[test]
    fn a_module_is_sent_only_the_fields_it_declared() {
        let all = sent(&["content", "is_bot"]);
        assert_eq!(all["message"]["content"], json!("now"));
        assert_eq!(all["message"]["is_bot"], json!(true));
        assert!(all["message"].get("channel_id").is_none());
        let none = sent(&[]);
        assert_eq!(none["message"], json!({}));
        assert_eq!(none["$slim"], json!("interceptor/1"));
    }

    #[test]
    fn a_module_is_told_how_many_texts_it_reads_as_one() {
        let of = |text, texts| -> Value {
            let sent = input((&draft(), true), &decl(&["content"]), (text, texts), &[]);
            serde_json::from_str(&sent).unwrap()
        };
        assert_eq!(of("one\ntwo\nthree", 3)["joined"], json!(3));
        assert!(of("a\nb", 1).get("joined").is_none());
    }

    #[test]
    fn replies_are_read_by_the_phase_that_asked() {
        let ok = |text: &str| Verdict::Reply(text.into());
        assert!(matches!(
            verdict_step(ok(r#"{"action":"allow"}"#), "reject", CONTENT),
            Ok(Step::Allow)
        ));
        assert!(matches!(
            verdict_step(ok(r#"{"action":"reject","reason":"no"}"#), "reject", CONTENT),
            Ok(Step::Reject(reason)) if reason == "no"
        ));
        assert!(verdict_step(ok(r#"{"action":"maybe"}"#), "reject", CONTENT).is_err());
        assert!(verdict_step(ok("not json"), "reject", CONTENT).is_err());
        assert!(verdict_step(ok(r#"{"annotations":{"k":1}}"#), "annotate", CONTENT).is_err());
        assert!(verdict_step(ok(r#"{"content":""}"#), "rewrite", CONTENT).is_err());
        assert!(
            verdict_step(
                ok(r#"{"content":""}"#),
                "rewrite",
                Target::Content { carries_more: true }
            )
            .is_ok()
        );
        assert!(verdict_step(Verdict::Unavailable("busy"), "reject", CONTENT).is_err());
    }

    #[test]
    fn a_rewritten_field_must_still_fit_where_it_goes() {
        let label = Target::Field { max_chars: 5 };
        let reply = |text: &str| Verdict::Reply(json!({ "content": text }).to_string());
        assert!(matches!(
            verdict_step(reply(" ***** "), "rewrite", label),
            Ok(Step::Rewrite(text)) if text == "*****"
        ));
        assert!(verdict_step(reply("******"), "rewrite", label).is_err());
        assert!(verdict_step(reply("  "), "rewrite", label).is_err());
    }

    #[test]
    fn a_rewrite_is_stored_the_way_a_direct_send_would_be() {
        let reply = Verdict::Reply(r#"{"content":"one\r\ntwo\rthree"}"#.into());
        assert!(matches!(
            verdict_step(reply, "rewrite", CONTENT),
            Ok(Step::Rewrite(text)) if text == "one\ntwo\nthree"
        ));
    }
}
