// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The record a finished DM call leaves in its transcript, shared by every path that ends a ring.

use std::sync::Arc;

use super::{CallRingOutcome, OpenCall, VoiceService};
use crate::hub::{Event, Hub, MessageEvent};
use crate::ids::{CallRingId, ChannelId, UserId};
use crate::push::{PushSender, SentMessage};
use crate::store::{Store, Wake, now_ms};

/// The sender for a finished ring's pushes: none when nobody was told about it, so they are not disturbed after all.
pub(crate) fn push_if_heard(push: &PushSender, heard: bool) -> PushSender {
    if heard {
        push.clone()
    } else {
        PushSender::disabled()
    }
}

/// Writes the record a finished call leaves in its DM, wakes the callee's devices and fans it out live.
///
/// Best-effort on purpose: a call that happened is more important than its
/// record, and a store error here must not fail the request or sweep that
/// ended the ring. It is logged instead.
///
/// Every terminal outcome writes one, including `Answered` - the transcript is
/// the call history. `duration_ms` starts null even on an answered call: how
/// long it lasted is only known when the last participant leaves, and
/// [`finish_answered_call`] fills it in then. The answered record comes back so
/// that end can find it.
///
/// A ring the caller gave up on, or nobody answered, is a missed call to the
/// callee, so those two push through [`PushSender::notify_message`] rather than
/// a kind of their own: a missed call is a transcript row, so the message path
/// is already right about muting, blocks, sealed-envelope previews and bursts.
pub(crate) async fn record_finished_call(
    store: &Store,
    hub: &Hub,
    push: &PushSender,
    channel_id: ChannelId,
    ring_id: CallRingId,
    caller_id: UserId,
    outcome: CallRingOutcome,
) -> Option<OpenCall> {
    push.notify_call_end(store.clone(), channel_id, ring_id, caller_id);
    let is_missed = matches!(
        outcome,
        CallRingOutcome::Canceled | CallRingOutcome::TimedOut
    );
    let wake = match is_missed {
        true => {
            push.owed(
                Wake::by(caller_id),
                (channel_id, ""),
                (store, &hub.presence()),
            )
            .await
        }
        false => None,
    };
    let (sent, record) = match store
        .record_call(channel_id, caller_id, outcome.as_str(), None, wake)
        .await
    {
        Ok(sent) => sent,
        Err(err) => {
            tracing::warn!(error = %err, %channel_id, "failed to record a finished call");
            return None;
        }
    };
    if is_missed {
        push.notify_message(
            store.clone(),
            SentMessage {
                channel_id,
                author_id: caller_id,
                message_id: sent.message.id,
                seq: sent.message.seq,
                content: sent.message.content.clone(),
                presence: hub.presence(),
                reply_ping: None,
                mass_authority: Some(caller_id),
                mention_only: None,
            },
        );
    }
    let seq = sent.message.seq.0;
    let open = OpenCall {
        message_id: sent.message.id,
        answered_at_ms: record.created_at,
    };
    hub.publish(Event::Message(MessageEvent::Created {
        message: Arc::new(sent.message),
        attachments: Arc::new(Vec::new()),
        forwarded: None,
        app_surface: None,
        code_run: None,
        poll: None,
        embeds: Arc::new(Vec::new()),
        call: Some(Arc::new(record)),
        components: Arc::new(Vec::new()),
        lookups: Default::default(),
    }));
    let marked =
        crate::read_announce::advance_and_announce(store, hub, caller_id, channel_id, seq).await;
    if let Err(err) = marked {
        tracing::warn!(error = %err, %channel_id, "failed to advance the caller's read marker");
    }
    (outcome == CallRingOutcome::Answered).then_some(open)
}

/// Gives the answered call in `channel_id` its length once nobody is left on it.
///
/// Called from every way the last member can leave; does nothing while anyone is still in the
/// call or when no answered call is open, so a second end changes nothing. Best-effort like
/// [`record_finished_call`]: the record keeps no length if the store fails.
pub(crate) async fn finish_answered_call(
    store: &Store,
    hub: &Hub,
    voice: &VoiceService,
    channel_id: ChannelId,
) {
    if voice.anyone_on_call(channel_id) {
        return;
    }
    if let Some(open) = voice.open_calls().take(channel_id) {
        store_length(store, hub, channel_id, open, now_ms()).await;
    }
}

/// Opens the answered call `open`, giving the one it takes over from its length up to here.
pub(crate) async fn begin_answered_call(
    store: &Store,
    hub: &Hub,
    voice: &VoiceService,
    channel_id: ChannelId,
    open: OpenCall,
) {
    if let Some(before) = voice.open_calls().begin(channel_id, open) {
        store_length(store, hub, channel_id, before, open.answered_at_ms).await;
    }
    // Everyone may have left while the record was being written, with no later leave to finish it.
    finish_answered_call(store, hub, voice, channel_id).await;
}

async fn store_length(
    store: &Store,
    hub: &Hub,
    channel_id: ChannelId,
    call: OpenCall,
    ended_at_ms: i64,
) {
    let length = (ended_at_ms - call.answered_at_ms).max(0);
    match store.set_call_duration(call.message_id, length).await {
        Ok(Some(done)) => hub.publish(Event::Message(MessageEvent::Edited {
            message: Arc::new(done.message),
            op_seq: done.op_seq,
            forwarded: None,
            call: Some(Arc::new(done.record)),
            lookups: Default::default(),
        })),
        Ok(None) => {}
        Err(err) => tracing::warn!(error = %err, %channel_id, "failed to store a call's length"),
    }
}
