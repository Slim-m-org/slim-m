// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message with more texts than a module's budget pays for one by one. While
//! the module can still run, it is asked once about all that are left, joined.
//! What it cannot answer that way is refused: the sender chose the length.

use std::collections::HashSet;

use serde_json::Value;

use super::chain::{COMMAND, Pass, Question, Step, applies, input, reject_step, rejection};
use super::registry::Entry;
use super::round::{Verdict, too_long};
use crate::http::error::ApiError;

/// The texts that are left, joined, and the modules asked about them now.
pub(super) struct Together<'a> {
    texts: String,
    count: usize,
    modules: HashSet<&'a str>,
}

impl Together<'_> {
    pub(super) fn asked_of(&self, module: &str) -> Option<(&str, usize)> {
        let asked = (self.texts.as_str(), self.count);
        self.modules.contains(module).then_some(asked)
    }
}

impl<'a> Pass<'a, '_> {
    /// Marks each module that has to look at `text` and `rest` at once, so that it still can.
    pub(super) fn look_at_the_rest(&mut self, text: &str, rest: &[Question]) -> Together<'a> {
        let (snapshot, draft) = (self.snapshot, self.draft);
        let hooks = || {
            let applying = snapshot.interceptors.iter().filter(|e| applies(e, draft));
            applying
                .filter(|e| e.decl.phase != "annotate")
                .map(|e| e.module.id.as_str())
        };
        let spent = |module: &str| {
            let runs = hooks().filter(|other| *other == module).count();
            self.round.nearly_spent(module, runs)
        };
        let modules: HashSet<_> = match rest.is_empty() {
            true => HashSet::new(),
            false => hooks()
                .filter(|module| !self.finished.contains(module) && spent(module))
                .collect(),
        };
        let mut texts = String::new();
        if !modules.is_empty() {
            texts.push_str(text);
            for (more, _) in rest {
                texts.push('\n');
                texts.push_str(more);
            }
        }
        self.finished.extend(&modules);
        Together {
            texts,
            count: rest.len() + 1,
            modules,
        }
    }

    /// Asks `entry` about the joined texts and their number, everything it has not seen yet.
    pub(super) async fn check_together(
        &mut self,
        entry: &Entry,
        joined: (&str, usize),
    ) -> Result<(), ApiError> {
        let sent = input((self.draft, self.is_bot), &entry.decl, joined, &[]);
        let call = (COMMAND, sent.as_str());
        match self.round.run_on_the_rest(entry, call).await? {
            Verdict::Reply(reply) => settle(entry, &reply, joined.0),
            Verdict::Failed(why) | Verdict::Unavailable(why) => self.unchecked(entry, why),
        }
    }
}

/// A rewrite of joined texts cannot be put back where they came from, so wanting one is a refusal.
fn settle(entry: &Entry, reply: &str, texts: &str) -> Result<(), ApiError> {
    let reply: Value = serde_json::from_str(reply).map_err(|_| too_long())?;
    if entry.decl.phase == "reject" {
        return match reject_step(&reply) {
            Ok(Step::Reject(reason)) => Err(rejection(entry, &reason)),
            Ok(_) => Ok(()),
            Err(_) => Err(too_long()),
        };
    }
    match reply.get("content") {
        None => Ok(()),
        Some(content) if content.as_str() == Some(texts) => Ok(()),
        Some(_) => Err(too_long()),
    }
}
