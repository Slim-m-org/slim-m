// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Poll routes: create a message that carries a poll, and cast or change a
//! vote on one.
//!
//! A poll is not its own resource with its own creation endpoint: it is a
//! message, so creating one goes through the same idempotent-by-id, per-channel
//! `seq` allocation every other message send does (see
//! [`crate::store::Store::send_poll_message`]). Voting mirrors the reaction
//! routes closely: the same view-then-act permission gate, and a fan-out event
//! carrying the whole public tally rather than a delta so a client that missed
//! a frame cannot drift. Exactly like `ReactionsChanged`, the event never says
//! who voted for what to anyone but the voter, whose own other devices learn
//! the new choice from it.

use std::sync::Arc;

use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::routing::{post, put};
use axum::{Extension, Router};
use serde::{Deserialize, Serialize};

use self::poll_end::end;
use super::AppState;
use super::channel_slow_mode::enforce_slow_mode;
use super::error::ApiError;
use super::extract::{AuthedLimited, Json, WRITE};
use super::in_process::SentAs;
use super::message_mentions::reply_ping_target;
use super::message_validation::validate_content;
use super::messages::{MessageDto, message_press, parse_uuid};
use super::module_hooks::{Draft, Field, HookPoint, guard_write};
use super::new_account::{self, Act};
use super::post_commit::after_commit;
use super::viewable_message::viewable_message;
use super::webhooks::{USERNAME_MAX_CHARS, post_name};
use crate::hub::{CastBallot, CreatedLookups, Event, MessageEvent};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::permissions::Permissions;
use crate::store::{
    Ballot, MAX_OPTION_CHARS, MAX_QUESTION_CHARS, NewPoll, Poll as StorePoll, PollKind, Runoff,
    SendRules, Store, VoteError, Wake, now_ms,
};

mod poll_end;
mod poll_refusals;

/// Poll bodies are small: a caption, a question, up to ten short options, and an
/// optional close time.
const POLL_BODY_LIMIT: usize = 32 * 1024;

/// The poll routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/messages/polls", post(create))
        .route("/messages/{message_id}/polls/vote", put(vote))
        .route("/messages/{message_id}/polls/end", post(end))
        .layer(DefaultBodyLimit::max(POLL_BODY_LIMIT))
}

// --- Wire types ---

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
/// [`super::message_enrich::with_reactions`] so every consumer of that shared
/// enrichment (list, search, sync, and the pinned-message list) renders a
/// poll inline without each needing its own call site or database round trip.
///
/// `ids` and `dtos` must be the same length and in the same order, which
/// holds because both are built from the same source list of messages in
/// [`super::message_enrich::with_reactions`].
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

/// Longest a poll may stay open, so a typo cannot pin one open for years.
const MAX_POLL_OPEN_MS: i64 = 31 * 24 * 60 * 60 * 1000;

fn validate_close_at(close_at: Option<i64>, now: i64) -> Result<(), ApiError> {
    match close_at {
        Some(at) if at <= now => Err(ApiError::BadRequest("close_at must be in the future")),
        Some(at) if at - now > MAX_POLL_OPEN_MS => Err(ApiError::BadRequest(
            "a poll can stay open for at most 31 days",
        )),
        _ => Ok(()),
    }
}

fn refuse_hidden_poll_text(question: &str, options: &[String]) -> Result<(), ApiError> {
    use super::hidden_chars::hides_text_outside_emoji;
    if hides_text_outside_emoji(question) {
        return Err(ApiError::BadRequest(
            "poll question must not contain control or invisible characters",
        ));
    }
    if options.iter().any(|o| hides_text_outside_emoji(o)) {
        return Err(ApiError::BadRequest(
            "poll option must not contain control or invisible characters",
        ));
    }
    Ok(())
}

/// A poll's question and options, for the interceptor chain to read and rewrite.
fn poll_fields<'f>(question: &'f mut String, options: &'f mut [String]) -> Vec<Field<'f>> {
    let mut fields = vec![Field::new(question, MAX_QUESTION_CHARS)];
    fields.extend(options.iter_mut().map(|o| Field::new(o, MAX_OPTION_CHARS)));
    fields
}

#[derive(Deserialize)]
struct CreatePollMessageRequest {
    /// Client-generated UUID (v7 preferred), exactly like an ordinary send;
    /// makes creation idempotent the same way.
    id: String,
    /// An optional caption riding alongside the poll. May be empty: the poll
    /// itself, not this field, is what a poll message is for.
    #[serde(default)]
    content: String,
    question: String,
    options: Vec<String>,
    /// Unix milliseconds. Omitted or null means the poll never closes.
    close_at: Option<i64>,
    /// Voters rank the options instead of picking one.
    #[serde(default)]
    ranked: bool,
    /// Everybody may pick several options.
    #[serde(default)]
    multiple: bool,
    /// The message this one replies to, by the same rule as on an ordinary send.
    #[serde(default)]
    reply_to_id: Option<String>,
    /// On a reply, whether to ping the author it answers, as on an ordinary send.
    #[serde(default)]
    mention_reply: bool,
    /// The press or command this poll of a bot answers, as on an ordinary send.
    #[serde(default)]
    interaction_id: Option<String>,
}

/// Exactly one of the three: `option` on an ordinary poll, `ranking` on a
/// ranked one, `options` where several may be picked.
#[derive(Deserialize)]
struct VoteRequest {
    /// Which option, by its 0-based position.
    option: Option<i64>,
    /// Positions best first; need not rank every option.
    ranking: Option<Vec<i64>>,
    /// Every pick; none takes the vote back.
    options: Option<Vec<i64>>,
}

impl VoteRequest {
    fn ballot(self) -> Result<Ballot, ApiError> {
        match (self.option, self.ranking, self.options) {
            (Some(option), None, None) => Ok(Ballot::Single(option)),
            (None, Some(ranking), None) => Ok(Ballot::Ranked(ranking)),
            (None, None, Some(options)) => Ok(Ballot::Several(options)),
            _ => Err(ApiError::BadRequest(
                "send one of option, ranking and options",
            )),
        }
    }
}

// --- Handlers ---

async fn create(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    sent_as: Option<Extension<SentAs>>,
    Json(req): Json<CreatePollMessageRequest>,
) -> Result<Json<MessageDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);

    // Creating a poll is creating a message, so it is gated exactly like an
    // ordinary send: view plus send, evaluated in this channel specifically.
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    super::write_refusal::require(&state, ctx.user_id, channel_id, needed).await?;

    let content = &*validate_content(&req.content, true)?;
    let sent_as = sent_as
        .map(|Extension(sent_as)| sent_as)
        .unwrap_or_default();
    let mut under = post_name(sent_as.name.as_deref())?;
    let picture =
        super::webhook_pictures::taken(sent_as.picture.as_deref(), true, &state.link_previews);
    refuse_hidden_poll_text(&req.question, &req.options)?;
    let mut said = vec![content, req.question.as_str()];
    said.extend(req.options.iter().map(String::as_str));
    new_account::ask(&state, ctx.user_id, Act::Say(&said)).await?;
    let id = MessageId(parse_uuid(&req.id)?);
    let reply_to_id = req.reply_to_id.as_deref().map(parse_uuid).transpose()?;
    let reply_to_id = reply_to_id.map(MessageId);
    let place = (ctx.user_id, channel_id);
    let press = message_press::answered(&state, place, req.interaction_id.as_deref()).await?;
    // Never on a retry: a poll that already landed must not be refused for arriving too soon.
    let stored_already = state.store.message_including_deleted(id).await?.is_some();
    if !stored_already {
        validate_close_at(req.close_at, now_ms())?;
    }
    let slow_mode_window_ms = match stored_already {
        true => None,
        false => enforce_slow_mode(&state, channel_id, ctx.user_id).await?,
    };
    let (mut question, mut options) = (req.question, req.options);
    let draft = Draft {
        point: HookPoint::PreSend,
        channel_id,
        actor: ctx.user_id,
        reply_to: reply_to_id,
        content: (!stored_already).then_some(content),
        carries_more: true,
        own_module: None,
    };
    let mut fields = match stored_already {
        true => Vec::new(),
        false => poll_fields(&mut question, &mut options),
    };
    let shown = under.as_mut();
    fields.extend(shown.map(|name| Field::new(name, USERNAME_MAX_CHARS)));
    let intercepted = guard_write(
        &state,
        &draft,
        &mut fields,
        super::write_refusal::require(&state, ctx.user_id, channel_id, needed),
    )
    .await?;
    let content = intercepted.text(content);
    let mention_only = sent_as.is_silent.then(Vec::new);
    let wake = Wake {
        mention_reply: req.mention_reply,
        mention_only: mention_only.clone(),
        ..Wake::by(ctx.user_id)
    };
    let presence = state.hub.presence();
    let wake = state
        .push
        .owed(wake, (channel_id, content), (&state.store, &presence))
        .await;
    let sent = state
        .store
        .send_poll_message(
            channel_id,
            ctx.user_id,
            id,
            content,
            NewPoll {
                question: &question,
                options: &options,
                close_at: req.close_at,
                ranked: req.ranked,
                multiple: req.multiple,
                reply_to_id,
            },
            SendRules {
                slow_mode_window_ms,
                read_by_author: true,
                hides_previews: sent_as.hides_previews,
                wake,
            },
        )
        .await?;

    // Before anything else is awaited, or it would undo a "mark as unread" made meanwhile.
    crate::read_announce::announce_author_read(&state.hub, ctx.user_id, &sent);

    let poll = after_commit(
        "its poll",
        state.store.poll_for_message(id, ctx.user_id).await,
    );
    let mut dto = MessageDto::from(sent.message.clone());
    // Fresh or a retry, the poll itself already exists by the time this reads
    // it, so both branches attach the same way.
    if let Some(poll) = poll.clone() {
        dto.poll = Some(poll.into());
    }

    if let Some(press) = &press {
        message_press::name_cause(&state, &sent.message, press).await;
    }
    if sent.fresh {
        intercepted.save_annotations(&state, id).await;
        if let Some(name) = &under {
            let stored = state.store.set_webhook_message_username(id, name).await;
            after_commit("its name", stored);
        }
        if let Some(url) = &picture {
            let stored = state.store.set_webhook_message_picture(id, url).await;
            after_commit("its picture", stored);
        }
        super::thread_care::bring_in(&state, ctx.user_id, channel_id, &sent_as.mentioned).await;
        let reply_ping = match reply_to_id.filter(|_| req.mention_reply) {
            Some(parent) => after_commit(
                "its reply ping",
                reply_ping_target(&state, channel_id, ctx.user_id, parent).await,
            ),
            None => None,
        };
        // A poll's caption can carry a mention exactly like an ordinary message's content.
        after_commit(
            "its mentions",
            super::message_mentions::resolve_and_store_under(
                &state,
                channel_id,
                (ctx.user_id, Some(ctx.user_id)),
                sent.message.id,
                &sent.message.content,
                (reply_ping, &[]),
                mention_only.as_deref(),
            )
            .await,
        );

        // Nobody can have voted before this, the poll's own creation.
        let poll_for_event = poll.map(|mut poll| {
            poll.voted_option = None;
            poll.voted_ranking = None;
            poll.voted_options = None;
            poll
        });
        state.hub.publish(Event::Message(MessageEvent::Created {
            message: Arc::new(sent.message.clone()),
            // A poll message carries no attachment, and forwards nothing.
            attachments: Arc::new(Vec::new()),
            forwarded: None,
            app_surface: None,
            code_run: None,
            poll: poll_for_event.map(Arc::new),
            embeds: Arc::new(Vec::new()),
            call: None,
            components: std::sync::Arc::new(Vec::new()),
            lookups: Arc::new(
                CreatedLookups::of_new(sent_as.hides_previews).silenced(sent_as.is_silent),
            ),
        }));
        state.push.notify_message(
            state.store.clone(),
            crate::push::SentMessage {
                channel_id,
                author_id: ctx.user_id,
                message_id: sent.message.id,
                seq: sent.message.seq,
                content: sent.message.content.clone(),
                presence: state.hub.presence(),
                reply_ping,
                mass_authority: Some(ctx.user_id),
                mention_only,
            },
        );
        crate::thread_events::notify_reply(&state.store, &state.hub, channel_id).await;
    }

    dto.webhook_username = under;
    dto.webhook_avatar_token = picture.and_then(|url| state.link_previews.embed_image_token(&url));
    dto.link_previews_removed = sent_as.hides_previews;
    if let Some(press) = &press {
        message_press::settle(&state, press).await;
    }
    Ok(Json(dto))
}

/// Resolves the message's channel and checks the caller may both see it and
/// send there, mirroring `reactions::authorize` exactly: viewing is checked
/// first so an unreadable message and a missing one answer identically,
/// rather than voting being usable to probe for one.
///
/// SEND_MESSAGES is evaluated in this channel specifically: holding it in some
/// other channel must not let a caller vote here.
async fn authorize(
    state: &AppState,
    user_id: UserId,
    message_id: MessageId,
) -> Result<ChannelId, ApiError> {
    let (message, permissions) = viewable_message(state, user_id, message_id).await?;
    // Voting costs the same permission sending does; see the note above.
    if !permissions.contains(Permissions::SEND_MESSAGES) {
        return Err(ApiError::Forbidden);
    }
    Ok(message.channel_id)
}

async fn vote(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(message_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<VoteRequest>,
) -> Result<StatusCode, ApiError> {
    let message_id = MessageId(parse_uuid(&message_id)?);
    let channel_id = authorize(&state, ctx.user_id, message_id).await?;

    let ballot = req.ballot()?;
    let outcome = match state
        .store
        .vote_poll(message_id, ctx.user_id, ballot.clone())
        .await
    {
        Ok(outcome) => outcome,
        Err(VoteError::UnknownPoll) => return Err(ApiError::NotFound("no such poll")),
        Err(VoteError::PollClosed) => return Err(ApiError::Conflict("this poll is closed")),
        Err(VoteError::InvalidOption) => {
            return Err(ApiError::BadRequest("not a valid option for this poll"));
        }
        Err(VoteError::WrongBallot(kind)) => {
            return Err(ApiError::BadRequest(match kind {
                PollKind::Ranked => "this poll takes a ranking",
                PollKind::Single => "this poll takes a single option",
                PollKind::Several => "this poll takes several options",
            }));
        }
        Err(VoteError::WouldLosePicks) => {
            return Err(ApiError::Conflict(
                "you picked several answers; update the app to change them",
            ));
        }
        Err(VoteError::Internal(e)) => return Err(e.into()),
    };

    state.hub.publish(Event::Message(MessageEvent::PollVoted {
        channel_id,
        message_id,
        options: outcome.tally,
        runoff: outcome.runoff,
        version: outcome.version,
        cast: Some(Arc::new(CastBallot {
            user_id: ctx.user_id,
            ballot,
        })),
        ended_at: None,
    }));
    Ok(StatusCode::NO_CONTENT)
}
