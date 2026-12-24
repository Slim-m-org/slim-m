// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one check every route runs before it stores words under someone's
//! name: the deny-only message.send hook, then the interceptor chain over the
//! message's text and every other piece of free text it carries.

use std::collections::{HashMap, HashSet};
use std::time::Duration;

use super::chain::{self, Draft, Intercepted, Pass, Question, Target};
use super::permission::{self, Action};
use super::round::Round;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::module_runtime::HOOK_QUEUE_WAIT;

/// Free text a message stores besides its content: a caption, poll text, embed text or a label.
pub(crate) struct Field<'f> {
    text: &'f mut String,
    max_chars: usize,
}

impl<'f> Field<'f> {
    /// `text`, which a rewrite may replace with at most `max_chars` characters.
    pub(crate) fn new(text: &'f mut String, max_chars: usize) -> Self {
        Self { text, max_chars }
    }
}

/// Refuses the write when a module denies `draft.actor` sending in its channel, then runs the
/// chain over `draft.content` and each of `fields`, rewriting the fields in place.
///
/// Hooks can hold a write up for seconds, so when any applies `recheck` is awaited last: the caller's
/// own checks again, for a member removed, timed out or stripped of a permission meanwhile.
pub(crate) async fn guard_write(
    state: &AppState,
    draft: &Draft<'_>,
    fields: &mut [Field<'_>],
    recheck: impl Future<Output = Result<(), ApiError>>,
) -> Result<Intercepted, ApiError> {
    let (out, hooked) = guard(state, draft, fields, (true, HOOK_QUEUE_WAIT)).await?;
    if hooked {
        recheck.await?;
    }
    Ok(out)
}

/// [`guard_write`] for what a module posts. `asks` is whether a person's right to send is in
/// question, which it is not for the module's own background post, and `wait` how long the poster's
/// own earlier actions may hold it up. The caller rechecks.
pub(crate) async fn guard_module_post(
    state: &AppState,
    draft: &Draft<'_>,
    (asks, wait): (bool, Duration),
) -> Result<Intercepted, ApiError> {
    Ok(guard(state, draft, &mut [], (asks, wait)).await?.0)
}

/// Everything the hooks say about one message, under one budget, and whether any applies.
async fn guard(
    state: &AppState,
    draft: &Draft<'_>,
    fields: &mut [Field<'_>],
    (asks, wait): (bool, Duration),
) -> Result<(Intercepted, bool), ApiError> {
    let Some(snapshot) = state.dock.hooks().active(&state.store).await else {
        return Ok((Intercepted::default(), false));
    };
    let texts = usize::from(draft.content.is_some()) + fields.len();
    let permission = permission::hooked(&snapshot, Action::MessageSend).filter(|_| asks);
    let runs = permission
        .map(|e| (e.module.id.as_str(), 1))
        .chain(chain::hooked(&snapshot, draft).map(|module| (module, texts)));
    let mut round = Round::open(state, (draft.actor, wait), runs).await?;
    if asks {
        let action = (Action::MessageSend, Some(draft.channel_id));
        permission::ask(&mut round, &snapshot, draft.actor, action).await?;
    }
    let questions = questions(fields);
    let mut pass = Pass::open(&mut round, &snapshot, draft).await;
    let out = match draft.content {
        Some(content) => {
            let carries_more = draft.carries_more;
            pass.run(content, Target::Content { carries_more }, &questions)
                .await?
        }
        None => Intercepted::default(),
    };
    mask_fields(&mut pass, &questions, fields).await?;
    Ok((out, round.hooked()))
}

/// The texts of `fields`, each once: a label repeated across buttons is one question for the modules.
fn questions(fields: &[Field<'_>]) -> Vec<Question> {
    let mut seen = HashSet::new();
    let texts = fields.iter().filter(|f| !f.text.trim().is_empty());
    texts
        .map(|f| (f.text.clone(), f.max_chars))
        .filter(|question| seen.insert(question.clone()))
        .collect()
}

async fn mask_fields(
    pass: &mut Pass<'_, '_>,
    questions: &[Question],
    fields: &mut [Field<'_>],
) -> Result<(), ApiError> {
    let mut rewrites: HashMap<&Question, String> = HashMap::new();
    for (n, question) in questions.iter().enumerate() {
        let (text, max_chars) = question;
        let target = Target::Field {
            max_chars: *max_chars,
        };
        let answer = pass.run(text, target, &questions[n + 1..]).await?;
        if let Some(rewrite) = answer.content {
            rewrites.insert(question, rewrite);
        }
    }
    for field in fields {
        if let Some(rewrite) = rewrites.get(&(field.text.clone(), field.max_chars)) {
            field.text.clone_from(rewrite);
        }
    }
    Ok(())
}
