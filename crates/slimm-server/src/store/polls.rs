// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Polls: a message attachment with 2-10 fixed ordered options and one ballot per
//! user, changeable but never doubled: one option, a ranking, or several options.
//!
//! Creating a poll is creating a message, so [`Store::send_poll_message`]
//! mirrors [`Store::send_message`] closely: same idempotent-
//! by-id scoping, same per-channel `seq` allocation in the same transaction as
//! the insert, just with the poll and its options inserted alongside. A poll
//! never outlives or moves between messages, so it is keyed by `message_id`
//! rather than a surrogate id of its own - the same choice pinned messages
//! made for the same reason.
//!
//! Votes are read-then-write (does the poll exist, is it still open, is the
//! option real), so [`Store::vote_poll`] runs inside [`Store::begin_write`]:
//! a plain deferred transaction cannot promote itself to a writer once
//! another connection holds the write lock, and returns SQLITE_BUSY at once
//! rather than queuing (see the module docs on `begin_write`).

mod end;
mod reads;

pub use self::end::{EndedPoll, PollEnd};
use self::reads::outcome_in;
use super::messages::message_link_previews::hide_new_previews;
use super::messages::row::{IdProbe, NewRow, insert_message_row, may_answer, probe_id};
use super::poll_runoff::Runoff;
use super::read_state::mark_read_by_author;
use super::{SendRules, Sent, Store, now_ms};
use crate::arrange::Arrange as _;
use crate::hidden_chars::draws_nothing;
use crate::ids::{ChannelId, MessageId, UserId};

/// Fewest options a poll may have. Below this it is not a choice.
pub const MIN_OPTIONS: usize = 2;
/// Most options a poll may have, as on Discord.
pub const MAX_OPTIONS: usize = 10;
/// Longest a poll question may be, in characters.
pub const MAX_QUESTION_CHARS: usize = 300;
/// Longest one option's label may be, in characters.
pub const MAX_OPTION_CHARS: usize = 100;

/// The poll a message carries, as submitted: not yet validated.
pub struct NewPoll<'a> {
    pub question: &'a str,
    pub options: &'a [String],
    /// Unix milliseconds. `None` means the poll never closes.
    pub close_at: Option<i64>,
    /// Voters rank the options and the result is an instant runoff.
    pub ranked: bool,
    /// Everybody may pick several options. Never together with `ranked`.
    pub multiple: bool,
    /// The message it answers, by the rule of [`Store::send_message`].
    pub reply_to_id: Option<MessageId>,
}

/// One option within a poll, with its current public tally.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PollOption {
    pub position: i64,
    pub label: String,
    pub votes: i64,
}

/// A poll attached to a message, as read by one particular viewer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Poll {
    pub question: String,
    /// Unix milliseconds. `None` means the poll never closes.
    pub close_at: Option<i64>,
    pub created_by: Option<UserId>,
    pub created_at: i64,
    pub options: Vec<PollOption>,
    /// The position the viewer themselves picked, or `None` if they have not
    /// voted. Per-viewer, exactly like `ReactionSummary::reacted`, and never
    /// broadcast to anyone but the voter: see [`Store::vote_poll`].
    /// On a ranked poll this is the viewer's first choice, on one with several votes
    /// their first pick in option order.
    pub voted_option: Option<i64>,
    pub ranked: bool,
    /// The viewer's own full ranking on a ranked poll, best first. Per-viewer
    /// for the same reason as `voted_option`.
    pub voted_ranking: Option<Vec<i64>>,
    pub multiple: bool,
    /// The viewer's own picks where several are allowed, in option order. Per-viewer
    /// for the same reason as `voted_option`.
    pub voted_options: Option<Vec<i64>>,
    /// The instant-runoff count, on a ranked poll only.
    pub runoff: Option<Runoff>,
}

/// The per-option tally after a vote, in option order. This is what the hub
/// event carries: the whole public tally rather than a delta, and never who
/// cast which vote, exactly like `ReactionsChanged`.
pub type PollTally = Vec<(i64, i64)>;

/// What a vote changed, for the hub event: the first-choice tally, plus the
/// runoff on a ranked poll.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoteOutcome {
    pub tally: PollTally,
    pub runoff: Option<Runoff>,
    /// Orders this count against others for the same poll; see [`super::next_tally_version`].
    pub version: i64,
}

/// A vote as cast: one option on an ordinary poll, a ranking (best first,
/// not necessarily every option) on a ranked one, or every pick where several
/// are allowed (none takes the vote back).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Ballot {
    Single(i64),
    Ranked(Vec<i64>),
    Several(Vec<i64>),
}

/// Which ballot a poll takes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PollKind {
    Single,
    Ranked,
    Several,
}

impl PollKind {
    pub(super) fn of(ranked: bool, multiple: bool) -> Self {
        match (ranked, multiple) {
            (true, _) => Self::Ranked,
            (_, true) => Self::Several,
            _ => Self::Single,
        }
    }
}

/// Why creating a poll message failed.
#[derive(Debug)]
pub enum CreatePollError {
    /// A message with this id already exists for a different channel or
    /// author. Mirrors `SendError::IdConflict`: a reused id must never
    /// return a foreign message.
    IdConflict,
    InvalidQuestion,
    InvalidOptionCount,
    InvalidOption,
    /// See `SendError::InvalidReplyTarget`.
    InvalidReplyTarget,
    /// Ranked and several votes at once.
    RankedAndSeveral,
    /// The author last sent in this channel inside its slow-mode window.
    SlowMode {
        retry_after_seconds: i64,
    },
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for CreatePollError {
    fn from(err: sqlx::Error) -> Self {
        CreatePollError::Internal(err.into())
    }
}

impl From<anyhow::Error> for CreatePollError {
    fn from(err: anyhow::Error) -> Self {
        CreatePollError::Internal(err)
    }
}

/// Why casting a vote failed.
#[derive(Debug)]
pub enum VoteError {
    /// No poll exists on this message (or the message does not exist).
    UnknownPoll,
    /// The poll's `close_at` has passed. Refused server-side, not merely
    /// hidden by the client: a client clock cannot be trusted to enforce it.
    PollClosed,
    /// `option` is not one of this poll's positions, or a ranking is empty,
    /// repeats an option or names one this poll does not have.
    InvalidOption,
    /// A ballot of another kind than this poll takes.
    WrongBallot(PollKind),
    /// One option from an app that knows no other vote, where the voter has picked several.
    WouldLosePicks,
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for VoteError {
    fn from(err: sqlx::Error) -> Self {
        VoteError::Internal(err.into())
    }
}

impl From<anyhow::Error> for VoteError {
    fn from(err: anyhow::Error) -> Self {
        VoteError::Internal(err)
    }
}

impl Store {
    /// Sends a message carrying a poll. Idempotent by `id` within its
    /// `(channel, author)` scope, exactly like [`Store::send_message`].
    /// A fresh send inside [`SendRules::slow_mode_window_ms`] of the author's last message here is
    /// refused under the write lock, as [`Store::send_message_with_slow_mode`] does.
    pub async fn send_poll_message(
        &self,
        channel_id: ChannelId,
        author_id: UserId,
        id: MessageId,
        content: &str,
        poll: NewPoll<'_>,
        rules: impl Into<SendRules>,
    ) -> Result<Sent, CreatePollError> {
        let SendRules {
            slow_mode_window_ms,
            read_by_author,
            hides_previews,
            to_discord: _,
            wake,
        } = rules.into();
        let NewPoll {
            question,
            options,
            close_at,
            ranked,
            multiple,
            reply_to_id,
        } = poll;
        if ranked && multiple {
            return Err(CreatePollError::RankedAndSeveral);
        }
        if options.len() < MIN_OPTIONS || options.len() > MAX_OPTIONS {
            return Err(CreatePollError::InvalidOptionCount);
        }
        let question = question.trim();
        if draws_nothing(question) || question.chars().count() > MAX_QUESTION_CHARS {
            return Err(CreatePollError::InvalidQuestion);
        }
        for option in options {
            if draws_nothing(option.trim()) || option.chars().count() > MAX_OPTION_CHARS {
                return Err(CreatePollError::InvalidOption);
            }
        }

        // Read after the lock so a send that committed while we queued is not in the future.
        let mut tx = self.begin_write().await?;
        let now = now_ms();

        match probe_id(&mut tx, channel_id, author_id, id).await? {
            IdProbe::Free => {}
            IdProbe::Replay(message) => {
                tx.commit().await?;
                return Ok(Sent {
                    message,
                    fresh: false,
                    author_read: None,
                });
            }
            IdProbe::Conflict => {
                tx.commit().await?;
                return Err(CreatePollError::IdConflict);
            }
        }

        if let Some(window_ms) = slow_mode_window_ms
            && let Some(retry_after_seconds) = crate::store::channel_slow_mode::retry_after_in_tx(
                &mut tx, channel_id, author_id, window_ms, now,
            )
            .await?
        {
            tx.commit().await?;
            return Err(CreatePollError::SlowMode {
                retry_after_seconds,
            });
        }

        if !may_answer(&mut tx, channel_id, reply_to_id).await? {
            tx.commit().await?;
            return Err(CreatePollError::InvalidReplyTarget);
        }

        let message = insert_message_row(
            &mut tx,
            &NewRow {
                channel_id,
                author_id,
                id,
                content,
                reply_to_id,
                now,
                wake: wake.as_ref(),
            },
        )
        .await?;

        sqlx::query!(
            r#"INSERT INTO polls (message_id, channel_id, question, close_at, created_by, created_at, ranked, multiple)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?)"#,
            id,
            channel_id,
            question,
            close_at,
            author_id,
            now,
            ranked,
            multiple
        )
        .execute(&mut *tx)
        .await?;

        for (position, label) in options.iter().map(|o| o.trim()).enumerate() {
            let position = position as i64;
            sqlx::query!(
                "INSERT INTO poll_options (message_id, position, label) VALUES (?, ?, ?)",
                id,
                position,
                label
            )
            .execute(&mut *tx)
            .await?;
        }

        if hides_previews {
            hide_new_previews(&mut tx, id, now).await?;
        }

        let author_read = match read_by_author {
            true => mark_read_by_author(&mut tx, author_id, &message).await,
            false => None,
        };
        tx.commit().await?;
        self.alarms.poll_end.ring();
        Ok(Sent {
            message,
            fresh: true,
            author_read,
        })
    }

    /// Casts or changes the caller's vote. A second vote replaces the first:
    /// the primary key on `poll_votes` is `(message_id, user_id)`, so this is
    /// an upsert rather than a second row ever existing to double-count. A
    /// ranked ballot stores its first choice there too, and its whole order
    /// in `poll_rankings`, replaced as one; several picks are kept the same way,
    /// in option order.
    ///
    /// An app from before several picks sends one option to every poll. It counts
    /// while the voter has one pick at most, and is refused rather than dropping
    /// picks that app could not show.
    ///
    /// Returns the fresh tally (and runoff) so the caller can publish it as
    /// one hub event carrying the whole count rather than a delta.
    pub async fn vote_poll(
        &self,
        message_id: MessageId,
        user_id: UserId,
        ballot: Ballot,
    ) -> Result<VoteOutcome, VoteError> {
        // Read after the lock, so a vote that waited while the poll was ended does not count.
        let mut tx = self.begin_write().await?;
        let now = now_ms();

        let poll = sqlx::query!(
            r#"SELECT close_at, ranked AS "ranked: bool", multiple AS "multiple: bool"
               FROM polls WHERE message_id = ?"#,
            message_id
        )
        .fetch_optional(&mut *tx)
        .await?;
        let Some(poll) = poll else {
            return Err(VoteError::UnknownPoll);
        };
        // Inside the transaction and against the server's clock: a caller's
        // "it wasn't closed yet" is not something this can trust.
        if let Some(close_at) = poll.close_at
            && now >= close_at
        {
            return Err(VoteError::PollClosed);
        }

        let kind = PollKind::of(poll.ranked, poll.multiple);
        let picked = match (ballot, kind) {
            (Ballot::Single(option), PollKind::Single) => vec![option],
            (Ballot::Single(option), PollKind::Several) => {
                if picks_of(&mut tx, message_id, user_id).await? > 1 {
                    return Err(VoteError::WouldLosePicks);
                }
                vec![option]
            }
            (Ballot::Ranked(ranking), PollKind::Ranked) => ranking,
            (Ballot::Several(mut picks), PollKind::Several) => {
                picks.arrange();
                picks
            }
            (_, kind) => return Err(VoteError::WrongBallot(kind)),
        };
        let positions = option_positions(&mut *tx, message_id).await?;
        let mut seen = Vec::with_capacity(picked.len());
        for position in &picked {
            if !positions.contains(position) || seen.contains(position) {
                return Err(VoteError::InvalidOption);
            }
            seen.push(*position);
        }
        let Some(&first) = picked.first() else {
            if kind != PollKind::Several {
                return Err(VoteError::InvalidOption);
            }
            sqlx::query!(
                "DELETE FROM poll_votes WHERE message_id = ? AND user_id = ?",
                message_id,
                user_id
            )
            .execute(&mut *tx)
            .await?;
            let outcome = outcome_in(&mut tx, message_id, kind).await?;
            tx.commit().await?;
            return Ok(outcome);
        };

        sqlx::query!(
            r#"INSERT INTO poll_votes (message_id, user_id, position, voted_at)
               VALUES (?, ?, ?, ?)
               ON CONFLICT(message_id, user_id)
               DO UPDATE SET position = excluded.position, voted_at = excluded.voted_at"#,
            message_id,
            user_id,
            first,
            now
        )
        .execute(&mut *tx)
        .await?;

        if kind != PollKind::Single {
            sqlx::query!(
                "DELETE FROM poll_rankings WHERE message_id = ? AND user_id = ?",
                message_id,
                user_id
            )
            .execute(&mut *tx)
            .await?;
            for (rank, position) in picked.iter().enumerate() {
                let rank = rank as i64;
                sqlx::query!(
                    "INSERT INTO poll_rankings (message_id, user_id, rank, position) VALUES (?, ?, ?, ?)",
                    message_id,
                    user_id,
                    rank,
                    position
                )
                .execute(&mut *tx)
                .await?;
            }
        }

        let outcome = outcome_in(&mut tx, message_id, kind).await?;
        tx.commit().await?;
        Ok(outcome)
    }
}

/// The per-option tally for one poll, in option order. Shared by `vote_poll`
/// (to build the hub event) so a vote and its published tally always agree.
pub(super) async fn fetch_tally(
    executor: impl sqlx::SqliteExecutor<'_>,
    message_id: MessageId,
) -> anyhow::Result<PollTally> {
    let rows = sqlx::query!(
        r#"SELECT o.position AS "position!: i64",
                  CASE WHEN p.multiple
                    THEN (SELECT COUNT(*) FROM poll_rankings r
                           WHERE r.message_id = o.message_id AND r.position = o.position)
                    ELSE (SELECT COUNT(*) FROM poll_votes v
                           WHERE v.message_id = o.message_id AND v.position = o.position)
                  END + COALESCE((SELECT i.count FROM imported_poll_votes i
                          WHERE i.message_id = o.message_id AND i.position = o.position), 0) AS "votes!: i64"
           FROM poll_options o JOIN polls p ON p.message_id = o.message_id
           WHERE o.message_id = ?
           ORDER BY o.position"#,
        message_id
    )
    .fetch_all(executor)
    .await?;
    Ok(rows.into_iter().map(|r| (r.position, r.votes)).collect())
}

async fn picks_of(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    message_id: MessageId,
    user_id: UserId,
) -> anyhow::Result<i64> {
    Ok(sqlx::query_scalar!(
        r#"SELECT COUNT(*) AS "picks!: i64" FROM poll_rankings WHERE message_id = ? AND user_id = ?"#,
        message_id,
        user_id
    )
    .fetch_one(&mut **tx)
    .await?)
}

async fn option_positions(
    executor: impl sqlx::SqliteExecutor<'_>,
    message_id: MessageId,
) -> anyhow::Result<Vec<i64>> {
    Ok(sqlx::query_scalar!(
        r#"SELECT position AS "position!: i64" FROM poll_options WHERE message_id = ? ORDER BY position"#,
        message_id
    )
    .fetch_all(executor)
    .await?)
}
