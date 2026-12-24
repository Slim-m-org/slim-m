// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Turning a hub event into the module events it stands for, and minting
//! their ids; an id is minted once per delivered event.

use std::sync::atomic::{AtomicU64, Ordering};

use super::wire::{EventData, PollOptionCount};
use crate::hub::{Event, MessageEvent};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::presence::Visibility;
use crate::store::Store;

/// Which module event a hub event is, and the channel it happened in.
pub(super) struct Kind {
    pub(super) name: &'static str,
    pub(super) channel: Option<ChannelId>,
}

pub(super) fn classify(event: &Event) -> Option<Kind> {
    let (name, channel) = match event {
        Event::Message(MessageEvent::Created { message, .. }) => {
            ("message.created", Some(message.channel_id))
        }
        Event::Message(MessageEvent::Deleted { channel_id, .. }) => {
            ("message.deleted", Some(*channel_id))
        }
        Event::Message(MessageEvent::ReactionsChanged { channel_id, .. }) => {
            ("reaction.changed", Some(*channel_id))
        }
        Event::Message(MessageEvent::Edited { message, .. }) => {
            ("message.edited", Some(message.channel_id))
        }
        Event::Message(MessageEvent::PollVoted { channel_id, .. }) => {
            ("poll.voted", Some(*channel_id))
        }
        Event::VoiceParticipantJoined { channel_id, .. } => {
            ("voice.participant.joined", Some(*channel_id))
        }
        Event::VoiceParticipantLeft { channel_id, .. } => {
            ("voice.participant.left", Some(*channel_id))
        }
        Event::VoiceScreenShareChanged { channel_id, .. } => {
            ("voice.screen_share.changed", Some(*channel_id))
        }
        Event::MemberRoleChanged { .. } => ("member.roles.changed", None),
        Event::MemberJoined(_) => ("member.joined", None),
        Event::MemberRemoved { .. } => ("member.left", None),
        Event::VoiceSessionClosed { channel_id, .. } => ("voice.session.closed", Some(*channel_id)),
        _ => return None,
    };
    Some(Kind { name, channel })
}

/// One module event, ready to render.
pub(super) struct Built {
    pub(super) id: String,
    /// The message and its author when this is a `message.created`.
    pub(super) created: Option<(MessageId, Option<UserId>)>,
    pub(super) at_ms: i64,
    /// Whose act this is, for a receiver that blocked them to be spared it.
    pub(super) actor: Option<UserId>,
    /// Whose action caused it, as far as the event says; the breaker counts a failure for them.
    pub(super) member: Option<UserId>,
    pub(super) data: EventData,
}

pub(super) async fn build(store: &Store, event: &Event, now_ms: i64) -> anyhow::Result<Vec<Built>> {
    Ok(match event {
        Event::Message(MessageEvent::Created { message, .. }) => {
            let is_bot = match message.author_id {
                Some(author) => store.user_profile(author).await?.is_some_and(|u| u.is_bot),
                None => false,
            };
            vec![Built {
                id: format!("message:{}", message.id),
                created: Some((message.id, message.author_id)),
                at_ms: message.created_at,
                actor: None,
                member: message.author_id,
                data: EventData::MessageCreated {
                    message_id: message.id.to_string(),
                    channel_id: message.channel_id.to_string(),
                    author_id: message.author_id.map(|id| id.to_string()),
                    content: message.content.clone(),
                    created_at_ms: message.created_at,
                    is_bot,
                },
            }]
        }
        Event::Message(MessageEvent::Deleted {
            channel_id,
            message_id,
            ..
        }) => {
            let author = author_of(store, *channel_id, *message_id).await;
            vec![Built {
                id: format!("message-deleted:{message_id}"),
                created: None,
                at_ms: now_ms,
                actor: None,
                member: author,
                data: EventData::MessageDeleted {
                    message_id: message_id.to_string(),
                    channel_id: channel_id.to_string(),
                },
            }]
        }
        Event::Message(MessageEvent::ReactionsChanged {
            channel_id,
            message_id,
            reactors,
            moved,
            ..
        }) => moved
            .iter()
            .flat_map(|change| change.each())
            .map(|m| {
                let count = reactors
                    .iter()
                    .find(|(emoji, _)| *emoji == m.emoji)
                    .map_or(0, |(_, who)| who.len());
                Built {
                    id: format!("reaction:{message_id}:{}:{now_ms}:{}", m.emoji, m.user_id),
                    created: None,
                    at_ms: now_ms,
                    actor: Some(m.user_id),
                    member: Some(m.user_id),
                    data: EventData::ReactionChanged {
                        message_id: message_id.to_string(),
                        channel_id: channel_id.to_string(),
                        emoji: m.emoji.clone(),
                        count: i64::try_from(count).unwrap_or(i64::MAX),
                        user_id: m.user_id.to_string(),
                        added: m.added,
                    },
                }
            })
            .collect(),
        // A call record's length landing is no edit a module made or should see.
        Event::Message(MessageEvent::Edited { call: Some(_), .. }) => Vec::new(),
        Event::Message(MessageEvent::Edited {
            message, op_seq, ..
        }) => {
            let is_bot = match message.author_id {
                Some(author) => store.user_profile(author).await?.is_some_and(|u| u.is_bot),
                None => false,
            };
            vec![Built {
                id: format!("message-edit:{}:{op_seq}", message.id),
                created: Some((message.id, message.author_id)),
                at_ms: message.edited_at.unwrap_or(now_ms),
                actor: None,
                member: message.author_id,
                data: EventData::MessageEdited {
                    message_id: message.id.to_string(),
                    channel_id: message.channel_id.to_string(),
                    author_id: message.author_id.map(|id| id.to_string()),
                    content: message.content.clone(),
                    edited_at_ms: message.edited_at.unwrap_or(now_ms),
                    is_bot,
                },
            }]
        }
        Event::Message(MessageEvent::PollVoted {
            channel_id,
            message_id,
            options,
            runoff,
            cast,
            ended_at: None,
            ..
        }) => vec![Built {
            id: format!("poll-vote:{message_id}:{now_ms}:{}", next_sequence()),
            created: None,
            at_ms: now_ms,
            actor: None,
            member: cast.as_ref().map(|c| c.user_id),
            data: EventData::PollVoted {
                message_id: message_id.to_string(),
                channel_id: channel_id.to_string(),
                options: options
                    .iter()
                    .map(|&(position, votes)| PollOptionCount { position, votes })
                    .collect(),
                ranked: runoff.is_some(),
                winner: runoff.as_ref().and_then(|r| r.winner),
            },
        }],
        Event::VoiceParticipantJoined {
            channel_id,
            user_id,
        } => {
            voice_event(store, *user_id, "voice-join", now_ms, || {
                EventData::VoiceParticipant {
                    channel_id: channel_id.to_string(),
                    user_id: user_id.to_string(),
                }
            })
            .await?
        }
        Event::VoiceParticipantLeft {
            channel_id,
            user_id,
        } => {
            voice_event(store, *user_id, "voice-leave", now_ms, || {
                EventData::VoiceParticipant {
                    channel_id: channel_id.to_string(),
                    user_id: user_id.to_string(),
                }
            })
            .await?
        }
        Event::VoiceScreenShareChanged {
            channel_id,
            user_id,
            is_sharing_screen,
        } => {
            voice_event(store, *user_id, "voice-share", now_ms, || {
                EventData::VoiceScreenShare {
                    channel_id: channel_id.to_string(),
                    user_id: user_id.to_string(),
                    sharing: *is_sharing_screen,
                }
            })
            .await?
        }
        Event::MemberRoleChanged {
            user_id,
            role_id,
            granted,
            role_name,
        } => vec![Built {
            id: format!("member-roles:{user_id}:{role_id}:{now_ms}"),
            created: None,
            at_ms: now_ms,
            actor: None,
            member: Some(*user_id),
            data: EventData::MemberRoles {
                user_id: user_id.to_string(),
                role_id: role_id.to_string(),
                granted: *granted,
                role_name: role_name.clone(),
            },
        }],
        Event::MemberJoined(user) => vec![member("member-join", *user, now_ms)],
        Event::MemberRemoved { user_id, .. } => vec![member("member-leave", *user_id, now_ms)],
        Event::VoiceSessionClosed {
            session_id,
            user_id,
            channel_id,
            joined_at_ms,
            left_at_ms,
            alone_ms,
        } if is_hidden(store, *user_id).await? => Vec::new(),
        Event::VoiceSessionClosed {
            session_id,
            user_id,
            channel_id,
            joined_at_ms,
            left_at_ms,
            alone_ms,
        } => vec![Built {
            id: format!("voice-session:{session_id}"),
            created: None,
            at_ms: *left_at_ms,
            actor: None,
            member: Some(*user_id),
            data: EventData::VoiceSessionClosed {
                session_id: *session_id,
                user_id: user_id.to_string(),
                channel_id: channel_id.to_string(),
                joined_at_ms: *joined_at_ms,
                left_at_ms: *left_at_ms,
                alone_ms: *alone_ms,
            },
        }],
        _ => Vec::new(),
    })
}

/// Whose message it was, which a deletion does not say; a failed read counts as nobody's.
async fn author_of(store: &Store, channel: ChannelId, message: MessageId) -> Option<UserId> {
    let found = store.message_authors_in(channel, &[message]).await.ok()?;
    found.first().and_then(|&(_, author)| author)
}

async fn is_hidden(store: &Store, user: UserId) -> anyhow::Result<bool> {
    Ok(store.presence_visibility(user).await? == Some(Visibility::Hidden))
}

/// A voice event for `user`, held back when they chose to appear hidden, as the live frames do (decision 0032).
async fn voice_event(
    store: &Store,
    user: UserId,
    prefix: &str,
    now_ms: i64,
    data: impl FnOnce() -> EventData,
) -> anyhow::Result<Vec<Built>> {
    if is_hidden(store, user).await? {
        return Ok(Vec::new());
    }
    Ok(vec![Built {
        id: format!("{prefix}:{user}:{now_ms}"),
        created: None,
        at_ms: now_ms,
        actor: None,
        member: Some(user),
        data: data(),
    }])
}

fn member(prefix: &str, user: UserId, now_ms: i64) -> Built {
    Built {
        id: format!("{prefix}:{user}:{now_ms}"),
        created: None,
        at_ms: now_ms,
        actor: None,
        member: Some(user),
        data: EventData::Member {
            user_id: user.to_string(),
        },
    }
}

/// A process-wide counter that keeps two ids minted in the same millisecond apart.
fn next_sequence() -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    NEXT.fetch_add(1, Ordering::Relaxed)
}
