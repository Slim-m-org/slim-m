// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one check every route runs before it stores words under someone's
//! name: the deny-only message.send hook, then the interceptor chain over the
//! message's text and every other piece of free text it carries.

use std::collections::HashMap;

use super::chain::{self, Draft, Intercepted, Pass, Target};
use super::permission::{self, Action};
use super::round::Round;
use crate::http::AppState;
use crate::http::error::ApiError;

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
/// Hooks can hold a write up for seconds, so once any ran `recheck` is awaited last: the caller's
/// own checks again, for a member removed, timed out or stripped of a permission meanwhile.
pub(crate) async fn guard_write(
    state: &AppState,
    draft: &Draft<'_>,
    fields: &mut [Field<'_>],
    recheck: impl Future<Output = Result<(), ApiError>>,
) -> Result<Intercepted, ApiError> {
    let (out, ran) = guard(state, draft, fields, true).await?;
    if ran {
        recheck.await?;
    }
    Ok(out)
}

/// [`guard_write`] for what a module posts. `asks` is whether a person's right to send is in
/// question, which it is not for the module's own background post. The caller rechecks.
pub(crate) async fn guard_module_post(
    state: &AppState,
    draft: &Draft<'_>,
    asks: bool,
) -> Result<Intercepted, ApiError> {
    Ok(guard(state, draft, &mut [], asks).await?.0)
}

/// Everything the hooks say about one message, under one budget, and whether any ran.
async fn guard(
    state: &AppState,
    draft: &Draft<'_>,
    fields: &mut [Field<'_>],
    asks: bool,
) -> Result<(Intercepted, bool), ApiError> {
    let Some(snapshot) = state.dock.hooks().active(&state.store).await else {
        return Ok((Intercepted::default(), false));
    };
    let texts = usize::from(draft.content.is_some()) + fields.len();
    let permission = permission::hooked(&snapshot, Action::MessageSend).filter(|_| asks);
    let runs = permission
        .map(|e| (e.module.id.as_str(), 1))
        .chain(chain::hooked(&snapshot, draft).map(|module| (module, texts)));
    let mut round = Round::open(state, draft.actor, runs);
    if asks {
        let action = (Action::MessageSend, Some(draft.channel_id));
        permission::ask(&mut round, &snapshot, draft.actor, action).await?;
    }
    let mut pass = Pass::open(&mut round, &snapshot, draft).await;
    let out = match draft.content {
        Some(content) => {
            let carries_more = draft.carries_more;
            pass.run(content, Target::Content { carries_more }).await?
        }
        None => Intercepted::default(),
    };
    mask_fields(&mut pass, fields).await?;
    Ok((out, round.ran()))
}

async fn mask_fields(pass: &mut Pass<'_, '_>, fields: &mut [Field<'_>]) -> Result<(), ApiError> {
    // A label repeated across buttons or embeds is one question for the modules.
    let mut answered: HashMap<(String, usize), Option<String>> = HashMap::new();
    for field in fields.iter_mut().filter(|f| !f.text.trim().is_empty()) {
        let key = (field.text.clone(), field.max_chars);
        let rewrite = match answered.get(&key) {
            Some(known) => known.clone(),
            None => {
                let target = Target::Field {
                    max_chars: field.max_chars,
                };
                let fresh = pass.run(field.text, target).await?.content;
                answered.insert(key, fresh.clone());
                fresh
            }
        };
        if let Some(text) = rewrite {
            *field.text = text;
        }
    }
    Ok(())
}
