// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A poll as Discord shows it.

use serde_json::{Value, json};
use slimm_discord::time::iso;

use crate::discord::extras::PollExtra;
use crate::discord::native::dto::Poll;

/// Discord's polls always end; one here that never does is shown as ending far ahead.
const FAR_AHEAD_MS: i64 = 4_102_444_800_000;

pub(super) fn poll(poll: &Poll, sent: &[PollExtra]) -> Value {
    let answers: Vec<_> = poll
        .options
        .iter()
        .map(|o| {
            let sent = sent.iter().find(|one| one.shown == o.label);
            let media = match sent {
                Some(sent) => json!(sent.media),
                None => json!({"text": o.label}),
            };
            json!({"answer_id": o.position + 1, "poll_media": media})
        })
        .collect();
    let counts: Vec<_> = poll
        .options
        .iter()
        .map(|o| {
            let mine = match &poll.voted_options {
                Some(picks) => picks.contains(&o.position),
                None => poll.voted_option == Some(o.position),
            };
            json!({"id": o.position + 1, "count": o.votes, "me_voted": mine})
        })
        .collect();
    json!({
        "question": {"text": poll.question},
        "answers": answers,
        "expiry": iso(poll.close_at.unwrap_or(FAR_AHEAD_MS)),
        "allow_multiselect": poll.multiple,
        "layout_type": 1,
        "results": {"is_finalized": poll.closed, "answer_counts": counts},
    })
}
