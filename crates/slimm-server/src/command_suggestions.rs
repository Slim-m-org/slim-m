// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Autocomplete questions waiting for a bot's answer, in memory only.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use slimm_discord::command::Choice;
use tokio::sync::oneshot;

use crate::ids::InteractionId;
use crate::store::Interaction;

type Waiting = HashMap<InteractionId, (Interaction, oneshot::Sender<Vec<Choice>>)>;

#[derive(Clone, Default)]
pub struct Suggestions(Arc<Mutex<Waiting>>);

/// One open question; dropping it stops the wait.
pub struct Question {
    id: InteractionId,
    all: Suggestions,
    pub answer: oneshot::Receiver<Vec<Choice>>,
}

impl Suggestions {
    fn waiting(&self) -> MutexGuard<'_, Waiting> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn ask(&self, question: Interaction) -> Question {
        let (tell, answer) = oneshot::channel();
        let id = question.id;
        self.waiting().insert(id, (question, tell));
        Question {
            id,
            all: self.clone(),
            answer,
        }
    }

    /// A question that is still open.
    pub fn asked(&self, id: InteractionId) -> Option<Interaction> {
        self.waiting()
            .get(&id)
            .map(|(question, _)| question.clone())
    }

    /// False when nobody waits any more.
    pub fn answer(&self, id: InteractionId, choices: Vec<Choice>) -> bool {
        let waiting = self.waiting().remove(&id);
        waiting.is_some_and(|(_, tell)| tell.send(choices).is_ok())
    }
}

impl Drop for Question {
    fn drop(&mut self) {
        self.all.waiting().remove(&self.id);
    }
}
