// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which events are news about one account, so that `http::joining` can keep those about an
//! account that still waits from everybody who does not let people in.

use std::sync::atomic::Ordering;

use super::{Event, Hub, moves_permissions, moves_places};
use crate::ids::UserId;

/// Whom everybody would learn about, for an event that can be about an account that waits.
///
/// Exhaustive on purpose: a new variant does not compile until somebody decides. `None` is for an
/// event that names no account, that reaches only its own account or people with a right to it, or
/// that takes a connection or a member's route, neither of which an account that waits has.
pub(crate) fn news_about(event: &Event) -> Option<UserId> {
    match event {
        Event::MemberTimeoutChanged { user_id, .. }
        | Event::VoiceSilenceChanged { user_id, .. }
        | Event::MemberRemoved { user_id, .. }
        | Event::MemberRoleChanged { user_id, .. }
        | Event::MemberRestored(user_id)
        | Event::MemberJoined(user_id)
        | Event::OwnerChanged(user_id)
        | Event::ProfileChanged(user_id) => Some(*user_id),
        Event::JoinGateChanged { user_id } => *user_id,
        Event::Stamped { event, .. } => news_about(event),
        // Live connections, calls, conversations and threads: only members have or are in them.
        Event::PresenceChanged(_)
        | Event::TypingStarted { .. }
        | Event::TypingStopped { .. }
        | Event::Canvas(_)
        | Event::Message(_)
        | Event::EphemeralMessage { .. }
        | Event::ThreadChanged { .. }
        | Event::ThreadMembersChanged { .. }
        | Event::DmChanged { .. }
        | Event::DmLeft { .. }
        | Event::VoiceActivityChanged { .. }
        | Event::VoiceParticipantJoined { .. }
        | Event::VoiceParticipantLeft { .. }
        | Event::VoiceScreenShareChanged { .. }
        | Event::VoiceMoved { .. }
        | Event::VoiceRemoved { .. }
        | Event::VoiceNotice { .. }
        | Event::VoiceSessionClosed { .. }
        | Event::VoiceCommandHeard { .. }
        | Event::VoiceCommandConfirm(_)
        | Event::SoundboardPlayed { .. }
        | Event::TtsFailed { .. }
        | Event::WatchTick(_)
        | Event::CallAudioChanged { .. }
        | Event::CallTranscriptChanged { .. }
        | Event::CallTranscriptLine { .. }
        | Event::CallTranscriptMarkChanged { .. }
        | Event::CallRinging { .. }
        | Event::CallRingEnded { .. }
        | Event::CallCard(_)
        | Event::CallKeys(_)
        | Event::InteractionCreated { .. }
        | Event::InteractionAnswered { .. }
        | Event::InteractionForm { .. }
        | Event::CommandTaken { .. }
        | Event::ConnectorRun(_)
        | Event::ModuleRoomChanged(_)
        // A bot never waits.
        | Event::BotUiChanged(_)
        // Told to the account itself.
        | Event::SessionRevoked(_)
        | Event::AccountSessionsRevoked { .. }
        | Event::NewDeviceSignIn { .. }
        | Event::ReadStateChanged { .. }
        | Event::NotificationOverrideChanged { .. }
        | Event::CategoryMuteChanged { .. }
        | Event::BlocksChanged { .. }
        | Event::AccountNotificationsChanged { .. }
        | Event::CallRingDeclined(_)
        // Names nobody.
        | Event::RoleChanged { .. }
        | Event::OverwriteChanged { .. }
        | Event::ChannelCreated(..)
        | Event::ChannelUpdated(..)
        | Event::ChannelDeleted { .. }
        | Event::CategoryChanged
        | Event::WebhooksChanged { .. }
        | Event::SpaceSettingsChanged
        | Event::SpaceThemesChanged
        | Event::EmojiChanged { .. }
        | Event::ImportedPeopleChanged
        | Event::InviteCreated { .. }
        | Event::InviteEnded { .. }
        | Event::ReportsChanged
        | Event::JoinRequestsChanged
        | Event::AdminAlertsChanged
        | Event::Park(_) => None,
    }
}

impl Hub {
    /// Ends every cached answer that `event` may have changed. [`Self::publish`] does it by
    /// itself; whoever has to wait between a commit and its event calls it before the wait.
    pub(crate) fn outdate_answers(&self, event: &Event) {
        if moves_permissions(event) {
            self.permissions_epoch.fetch_add(1, Ordering::Release);
        }
        self.outdate_places(event);
    }

    pub(super) fn outdate_places(&self, event: &Event) {
        if moves_places(event) {
            self.places_epoch.fetch_add(1, Ordering::Release);
        }
    }
}
