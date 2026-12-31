// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The wire frame for a channel-scoped event that `authorization` has cleared
//! for this viewer and that needs no store read to build.

use super::ChannelDto;
use super::frames::ServerFrame;
use super::tally_frames::{OwnVoteDto, PollOptionCountDto};
use crate::http::link_preview::LinkPreviews;
use crate::hub::{CanvasEvent, CastBallot, Event, MessageEvent};
use crate::ids::UserId;
use crate::store::{Ballot, Channel, Store};

/// A channel as a live frame tells of it. What the sync with Discord does there is read now, so
/// that a frame never undoes a later one.
pub(super) async fn with_sync(
    store: &Store,
    channel: &Channel,
    restricted: bool,
) -> Result<ChannelDto, ()> {
    let sync = store.discord_sync_of(channel.id).await.map_err(|_| ())?;
    Ok(ChannelDto::with_restricted(channel.clone(), restricted).synced(sync))
}

/// The frame for `event`, `None` for an event no channel frame carries, or the event
/// back when its frame is built per viewer from the store.
pub(super) fn to_frame(
    link_previews: &LinkPreviews,
    viewer: UserId,
    event: Event,
) -> Result<Option<ServerFrame>, Box<Event>> {
    Ok(Some(match event {
        per_viewer @ (Event::Message(MessageEvent::Created { .. })
        | Event::Message(MessageEvent::Edited { .. })
        | Event::Message(MessageEvent::ReactionsChanged { .. })
        | Event::ChannelCreated(..)
        | Event::ChannelUpdated(..)) => {
            return Err(Box::new(per_viewer));
        }
        Event::Message(MessageEvent::Deleted {
            channel_id,
            message_id,
            op_seq,
            ..
        }) => ServerFrame::MessageDeleted {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
            op_seq,
        },
        // No per-viewer derivation: the output is the same for everyone past `authorization::authorize_unstamped`'s VIEW_CHANNEL gate, so it is delivered as-is.
        Event::Message(MessageEvent::CodeRunChanged {
            channel_id,
            message_id,
            block_index,
            module_id,
            command,
            ok,
            output,
            ran_by,
            ran_at,
        }) => ServerFrame::CodeRunChanged {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
            block_index,
            module_id,
            command,
            ok,
            output: output.to_string(),
            ran_by: ran_by.map(|u| u.to_string()),
            ran_at,
        },
        Event::Message(MessageEvent::CodeRunsCleared {
            channel_id,
            message_id,
        }) => ServerFrame::CodeRunsCleared {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
        },
        Event::Message(MessageEvent::ThreadUpdated {
            channel_id,
            parent_message_id,
            thread_channel_id,
            reply_count,
            last_reply_at,
        }) => ServerFrame::ThreadUpdated {
            channel_id: channel_id.to_string(),
            parent_message_id: parent_message_id.to_string(),
            thread_channel_id: thread_channel_id.to_string(),
            reply_count,
            last_reply_at,
        },
        Event::Message(MessageEvent::Pinned {
            channel_id,
            message_id,
            pinned_by,
            pinned_at,
        }) => ServerFrame::MessagePinned {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
            pinned_by: pinned_by.map(|id| id.to_string()),
            pinned_at,
        },
        Event::Message(MessageEvent::Unpinned {
            channel_id,
            message_id,
        }) => ServerFrame::MessageUnpinned {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
        },
        Event::Message(MessageEvent::PollVoted {
            channel_id,
            message_id,
            options,
            runoff,
            version,
            cast,
            ended_at,
        }) => ServerFrame::PollVoted {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
            options: options
                .into_iter()
                .map(|(position, votes)| PollOptionCountDto { position, votes })
                .collect(),
            own_vote: own_vote(viewer, cast.as_deref()),
            runoff: runoff.map(Into::into),
            version,
            ended_at,
        },
        Event::Message(MessageEvent::ComponentsChanged {
            channel_id,
            message_id,
            components,
            layout,
        }) => ServerFrame::MessageComponentsChanged {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
            components: (*components).clone(),
            layout: layout.map(|layout| {
                crate::http::messages::message_layouts::dtos(link_previews, (*layout).clone())
            }),
        },
        Event::Message(MessageEvent::EmbedsChanged {
            channel_id,
            message_id,
            embeds,
        }) => ServerFrame::MessageEmbedsChanged {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
            embeds: crate::http::embeds::dtos_from_stored(link_previews, (*embeds).clone()),
        },
        Event::Message(MessageEvent::AttachmentsChanged {
            channel_id,
            message_id,
            attachments,
        }) => ServerFrame::MessageAttachmentsChanged {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
            attachments: attachments.iter().cloned().map(Into::into).collect(),
        },
        Event::Message(MessageEvent::VoiceTranscript {
            channel_id,
            message_id,
            attachment_id,
            status,
            text,
        }) => ServerFrame::MessageVoiceTranscript {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
            attachment_id,
            status,
            text,
        },
        Event::Message(MessageEvent::LinkPreviewsRemoved {
            channel_id,
            message_id,
            op_seq,
        }) => ServerFrame::MessageLinkPreviewsRemoved {
            channel_id: channel_id.to_string(),
            message_id: message_id.to_string(),
            op_seq,
        },
        Event::TypingStarted {
            channel_id,
            user_id,
        } => ServerFrame::TypingStarted {
            channel_id: channel_id.to_string(),
            user_id: user_id.to_string(),
        },
        Event::TypingStopped {
            channel_id,
            user_id,
        } => ServerFrame::TypingStopped {
            channel_id: channel_id.to_string(),
            user_id: user_id.to_string(),
        },
        // A lock changes what its people may do there, which is what this frame has a client ask.
        Event::OverwriteChanged { channel_id, .. } | Event::ThreadChanged { channel_id } => {
            ServerFrame::OverwriteChanged {
                channel_id: channel_id.to_string(),
            }
        }
        Event::VoiceActivityChanged { channel_id } => ServerFrame::VoiceActivityChanged {
            channel_id: channel_id.to_string(),
        },
        Event::VoiceParticipantJoined {
            channel_id,
            user_id,
        } => ServerFrame::VoiceParticipantJoined {
            channel_id: channel_id.to_string(),
            user_id: user_id.to_string(),
        },
        Event::VoiceParticipantLeft {
            channel_id,
            user_id,
        } => ServerFrame::VoiceParticipantLeft {
            channel_id: channel_id.to_string(),
            user_id: user_id.to_string(),
        },
        Event::VoiceScreenShareChanged {
            channel_id,
            user_id,
            is_sharing_screen,
        } => ServerFrame::VoiceScreenShareChanged {
            channel_id: channel_id.to_string(),
            user_id: user_id.to_string(),
            is_sharing_screen,
        },
        Event::CallAudioChanged {
            channel_id,
            state,
            ended,
        } => ServerFrame::VoiceCallAudio {
            channel_id: channel_id.to_string(),
            state,
            ended,
        },
        Event::ModuleRoomChanged(change) => ServerFrame::ModuleRoom {
            channel_id: change.channel_id.to_string(),
            module_id: change.module_id.clone(),
            seq: change.seq,
            state: change.state.clone(),
            scene: change.scene.clone(),
            ended: change.ended,
        },
        Event::CallTranscriptChanged {
            channel_id,
            transcript_id,
            ended,
        } => ServerFrame::VoiceCallTranscript {
            channel_id: channel_id.to_string(),
            transcript_id: transcript_id.to_string(),
            ended,
        },
        Event::CallTranscriptLine {
            channel_id,
            transcript_id,
            line,
            ..
        } => ServerFrame::CallTranscriptLine {
            channel_id: channel_id.to_string(),
            transcript_id: transcript_id.to_string(),
            line: (*line).clone().into(),
        },
        Event::CallTranscriptMarkChanged {
            channel_id,
            transcript_id,
            mark_id,
            mark,
            ..
        } => ServerFrame::CallTranscriptMark(super::call_mark_frames::MarkFrame::new(
            channel_id,
            (transcript_id, mark_id),
            mark.as_deref(),
        )),
        Event::WatchTick(crate::hub::WatchTickNews {
            channel_id,
            bot_user_id,
            ended,
            item_id,
            playing,
            position_ms,
            sampled_at_ms,
            epoch,
            revision,
        }) => ServerFrame::WatchTick {
            channel_id: channel_id.to_string(),
            bot_user_id: bot_user_id.to_string(),
            ended,
            item_id,
            playing,
            position_ms,
            sampled_at_ms,
            epoch,
            revision,
        },
        Event::CallRinging {
            channel_id,
            ring_id,
            caller_id,
            mode,
            ..
        } => ServerFrame::CallRinging {
            channel_id: channel_id.to_string(),
            ring_id: ring_id.to_string(),
            caller_id: caller_id.to_string(),
            encrypted: mode.map(|mode| mode.is_none()),
            normal_because: mode.flatten().map(crate::voice::NormalBecause::as_str),
        },
        Event::CallRingEnded {
            channel_id,
            ring_id,
            outcome,
        } => ServerFrame::CallRingEnded {
            channel_id: channel_id.to_string(),
            ring_id: ring_id.to_string(),
            outcome: outcome.as_str().to_owned(),
        },
        Event::WebhooksChanged { channel_id } => ServerFrame::WebhooksChanged {
            channel_id: channel_id.to_string(),
        },
        Event::DmChanged { channel_id } => ServerFrame::DmChanged {
            channel_id: channel_id.to_string(),
        },
        // canvas_frames::to_frame already answered Ok for any of these.
        Event::Canvas(CanvasEvent::ObjectPlaced { .. })
        | Event::Canvas(CanvasEvent::ObjectsRemoved { .. })
        | Event::Canvas(CanvasEvent::Cleared { .. })
        | Event::Canvas(CanvasEvent::ObjectsRestored { .. })
        | Event::Canvas(CanvasEvent::CursorMoved { .. })
        | Event::Canvas(CanvasEvent::StrokePreview { .. })
        | Event::Canvas(CanvasEvent::ObjectPreview { .. })
        | Event::Canvas(CanvasEvent::MediaSlotPreview { .. })
        | Event::Canvas(CanvasEvent::ScreenAnnotation(_))
        | Event::Canvas(CanvasEvent::View { .. })
        | Event::Canvas(CanvasEvent::ObjectMoved { .. })
        | Event::Canvas(CanvasEvent::ObjectReordered { .. })
        | Event::Canvas(CanvasEvent::ObjectEdited { .. })
        | Event::Canvas(CanvasEvent::MediaSlotChanged { .. })
        | Event::Canvas(CanvasEvent::ObjectLockChanged { .. })
        | Event::Canvas(CanvasEvent::CommentChanged { .. })
        | Event::Canvas(CanvasEvent::TileSceneChanged { .. })
        | Event::Canvas(CanvasEvent::ViewerChanged { .. }) => {
            unreachable!("canvas_frames::to_frame")
        }
        // The deployment-wide and channel-deletion cases already answered by `deployment_frames::authorize`.
        Event::SessionRevoked(_)
        | Event::AccountSessionsRevoked { .. }
        | Event::PresenceChanged(_)
        | Event::MemberTimeoutChanged { .. }
        | Event::VoiceSilenceChanged { .. }
        | Event::JoinGateChanged { .. }
        | Event::MemberRemoved { .. }
        | Event::MemberRestored(_)
        | Event::MemberJoined(_)
        | Event::OwnerChanged(_)
        | Event::ProfileChanged(_)
        | Event::BotUiChanged(_)
        | Event::RoleChanged { .. }
        | Event::MemberRoleChanged { .. }
        | Event::ChannelDeleted { .. }
        | Event::CategoryChanged
        | Event::SpaceSettingsChanged
        | Event::SpaceThemesChanged
        | Event::EmojiChanged { .. }
        | Event::ImportedPeopleChanged
        | Event::ReportsChanged
        | Event::JoinRequestsChanged
        | Event::AdminAlertsChanged
        | Event::ImportChanged
        | Event::ReadStateChanged { .. }
        | Event::NotificationOverrideChanged { .. }
        | Event::CategoryMuteChanged { .. }
        | Event::BlocksChanged { .. }
        | Event::HostChanged { .. }
        | Event::AccountNotificationsChanged { .. }
        | Event::BotReply(_)
        | Event::InteractionCreated { .. }
        | Event::InviteCreated { .. }
        | Event::InviteEnded { .. }
        | Event::ThreadMembersChanged { .. }
        | Event::ConnectorRun(_)
        | Event::NewDeviceSignIn { .. }
        | Event::SpaceListChanged { .. }
        | Event::VoiceMoved { .. }
        | Event::VoiceRemoved { .. }
        | Event::CallRingDeclined(_)
        | Event::VoiceNotice { .. }
        | Event::DmLeft { .. }
        | Event::SoundboardPlayed { .. }
        | Event::TtsFailed { .. }
        | Event::VoiceCommandHeard { .. }
        | Event::VoiceCommandConfirm(_)
        | Event::CallCard(_)
        | Event::CallKeys(_)
        | Event::VoiceSessionClosed { .. }
        | Event::Park(_)
        | Event::Stamped { .. } => return Ok(None),
    }))
}

/// The viewer's own ballot, when it is the one that moved this poll.
fn own_vote(viewer: UserId, cast: Option<&CastBallot>) -> Option<OwnVoteDto> {
    let cast = cast.filter(|cast| cast.user_id == viewer)?;
    let (voted_option, voted_ranking, voted_options) = match cast.ballot.clone() {
        Ballot::Single(option) => (Some(option), None, None),
        Ballot::Ranked(ranking) => (ranking.first().copied(), Some(ranking), None),
        Ballot::Several(picks) => (picks.iter().min().copied(), None, Some(picks)),
    };
    Some(OwnVoteDto {
        voted_option,
        voted_ranking,
        voted_options,
    })
}
