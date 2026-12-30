// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which channel's permissions decide whether a channel-scoped [`Event`]
//! reaches a connection.

use crate::hub::{CanvasEvent, Event, MessageEvent};
use crate::ids::ChannelId;

/// `None` for an event with no channel to check, which is never delivered past this point.
pub(super) fn channel_of(event: &Event) -> Option<ChannelId> {
    if let Some(channel_id) = super::canvas_frames::channel_id(event) {
        return Some(channel_id);
    }
    Some(match event {
        Event::Message(MessageEvent::Created { message, .. }) => message.channel_id,
        Event::Message(MessageEvent::Edited { message, .. }) => message.channel_id,
        Event::Message(MessageEvent::Deleted { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::ReactionsChanged { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::CodeRunChanged { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::CodeRunsCleared { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::ThreadUpdated { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::Pinned { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::Unpinned { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::PollVoted { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::ComponentsChanged { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::EmbedsChanged { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::AttachmentsChanged { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::VoiceTranscript { channel_id, .. }) => *channel_id,
        Event::Message(MessageEvent::LinkPreviewsRemoved { channel_id, .. }) => *channel_id,
        Event::TypingStarted { channel_id, .. } | Event::TypingStopped { channel_id, .. } => {
            *channel_id
        }
        Event::ChannelCreated(channel, _) | Event::ChannelUpdated(channel, _) => channel.id,
        Event::OverwriteChanged { channel_id, .. } => *channel_id,
        Event::ThreadChanged { channel_id } => *channel_id,
        Event::VoiceActivityChanged { channel_id } => *channel_id,
        Event::VoiceParticipantJoined { channel_id, .. } => *channel_id,
        Event::VoiceParticipantLeft { channel_id, .. } => *channel_id,
        Event::VoiceScreenShareChanged { channel_id, .. } => *channel_id,
        Event::WatchTick(tick) => tick.channel_id,
        Event::CallAudioChanged { channel_id, .. } => *channel_id,
        Event::CallTranscriptChanged { channel_id, .. } => *channel_id,
        Event::ModuleRoomChanged(change) => change.channel_id,
        Event::CallTranscriptLine { channel_id, .. } => *channel_id,
        Event::CallTranscriptMarkChanged { channel_id, .. } => *channel_id,
        Event::CallRinging { channel_id, .. } => *channel_id,
        Event::CallRingEnded { channel_id, .. } => *channel_id,
        Event::DmChanged { channel_id } => *channel_id,
        Event::WebhooksChanged { channel_id } => *channel_id,
        // canvas_frames::channel_id already answered Some for any of these.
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
            unreachable!("canvas_frames::channel_id")
        }
        // Control events are handled in the loop; the rest already returned above.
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
        | Event::ReadStateChanged { .. }
        | Event::NotificationOverrideChanged { .. }
        | Event::CategoryMuteChanged { .. }
        | Event::BlocksChanged { .. }
        | Event::AccountNotificationsChanged { .. }
        | Event::EphemeralMessage { .. }
        | Event::InteractionCreated { .. }
        | Event::InviteCreated { .. }
        | Event::InviteEnded { .. }
        | Event::ThreadMembersChanged { .. }
        | Event::CommandTaken { .. }
        | Event::InteractionAnswered { .. }
        | Event::ConnectorRun(_)
        | Event::InteractionForm { .. }
        | Event::NewDeviceSignIn { .. }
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
        | Event::Stamped { .. } => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::UserId;

    #[test]
    fn a_voice_session_closing_names_a_channel_yet_reaches_no_connection() {
        let event = Event::VoiceSessionClosed {
            session_id: 1,
            user_id: UserId::generate(),
            channel_id: ChannelId::generate(),
            joined_at_ms: 0,
            left_at_ms: 1,
            alone_ms: 0,
        };
        assert_eq!(channel_of(&event), None);
        assert!(super::super::authorization_bits::extra_bit(&event).is_none());
    }
}
