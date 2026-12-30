// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A poll as a message carries it over the wire, and the batched step that attaches polls to a
//! page of messages.

use serde::Serialize;

use super::super::messages::MessageDto;
use crate::ids::{MessageId, UserId};
use crate::store::{Poll as StorePoll, Runoff, Store, now_ms};

/// A poll, as rendered inline in a message: the question, its ordered options
/// with their public tallies, and this viewer's own pick.
///
/// `voted_option` is per-viewer, exactly like `ReactionDto::reacted`: it is
/// never broadcast, only ever returned to the caller who asked.
#[derive(Serialize)]
pub(crate) struct PollDto {
    question: String,
    options: Vec<PollOptionDto>,
    total_votes: i64,
    voted_option: Option<i64>,
    close_at: Option<i64>,
    /// Whether the server's own clock already considers this poll past
    /// `close_at`. Sent so a client never has to trust its own clock to
    /// decide whether voting is still allowed; the server refuses the write
    /// regardless of what this says.
    closed: bool,
    ranked: bool,
    /// The viewer's own ranking, best first. Per-viewer like `voted_option`.
    voted_ranking: Option<Vec<i64>>,
    /// Everybody may pick several options.
    multiple: bool,
    /// The viewer's own picks where several are allowed. Per-viewer like `voted_option`.
    voted_options: Option<Vec<i64>>,
    /// The instant-runoff count; null on any other poll.
    runoff: Option<RunoffDto>,
}

/// An instant-runoff count: each round's tally for the options still
/// running, and the winner (null for no votes or a tie).
#[derive(Serialize)]
pub(crate) struct RunoffDto {
    rounds: Vec<Vec<RoundCountDto>>,
    winner: Option<i64>,
}

#[derive(Serialize)]
struct RoundCountDto {
    position: i64,
    votes: i64,
}

impl From<Runoff> for RunoffDto {
    fn from(runoff: Runoff) -> Self {
        Self {
            rounds: runoff
                .rounds
                .into_iter()
                .map(|round| {
                    round
                        .into_iter()
                        .map(|(position, votes)| RoundCountDto { position, votes })
                        .collect()
                })
                .collect(),
            winner: runoff.winner,
        }
    }
}

#[derive(Serialize)]
struct PollOptionDto {
    position: i64,
    label: String,
    votes: i64,
}

impl From<StorePoll> for PollDto {
    fn from(poll: StorePoll) -> Self {
        let total_votes = poll.options.iter().map(|o| o.votes).sum();
        let closed = poll.close_at.is_some_and(|close_at| now_ms() >= close_at);
        Self {
            question: poll.question,
            options: poll
                .options
                .into_iter()
                .map(|o| PollOptionDto {
                    position: o.position,
                    label: o.label,
                    votes: o.votes,
                })
                .collect(),
            total_votes,
            voted_option: poll.voted_option,
            close_at: poll.close_at,
            closed,
            ranked: poll.ranked,
            voted_ranking: poll.voted_ranking,
            multiple: poll.multiple,
            voted_options: poll.voted_options,
            runoff: poll.runoff.map(RunoffDto::from),
        }
    }
}

/// Batch-attaches poll data to already-built message DTOs. Called from
/// [`super::super::message_enrich::with_reactions`] so every consumer of that shared
/// enrichment (list, search, sync, and the pinned-message list) renders a
/// poll inline without each needing its own call site or database round trip.
///
/// `ids` and `dtos` must be the same length and in the same order, which
/// holds because both are built from the same source list of messages in
/// [`super::super::message_enrich::with_reactions`].
///
/// Takes `&Store` rather than `&AppState`: nothing here reads any other field.
pub(crate) async fn attach_polls(
    store: &Store,
    viewer: UserId,
    ids: &[MessageId],
    dtos: &mut [MessageDto],
) -> anyhow::Result<()> {
    let polls = store.polls_for_messages(ids, viewer).await?;
    for (message_id, poll) in polls {
        if let Some(pos) = ids.iter().position(|id| *id == message_id) {
            dtos[pos].poll = Some(poll.into());
        }
    }
    Ok(())
}
