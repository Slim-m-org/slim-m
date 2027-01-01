// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What follows once a message is gone, whoever or whatever removed it: open clients are told,
//! reply counts move and its files are freed. docs/internals.md has the table of every way.

use std::collections::HashSet;
use std::sync::Arc;

use crate::arrange::Arrange as _;
use crate::forward_events::publish_detached;
use crate::hub::{Event, Hub, MessageEvent};
use crate::ids::{ChannelId, MessageId};
use crate::media::Media;
use crate::store::{
    BulkDeletion, DetachedForward, ForwardCascade, MessageDeletion, Store, SweptMessageRetention,
};
use crate::thread_events::notify_reply;

struct Gone {
    channel_id: ChannelId,
    message_id: MessageId,
    was_pinned: bool,
    batch: Option<Arc<Vec<MessageId>>>,
}

enum Step {
    Gone(Gone),
    /// A forward that keeps its own words and loses what it passed on.
    Detached(DetachedForward),
}

/// What one removal did, all of it committed.
#[derive(Default)]
pub(crate) struct RemovedMessages {
    /// Each with its number in its channel's stream of changes.
    steps: Vec<(Option<i64>, Step)>,
    freed: Vec<String>,
}

impl RemovedMessages {
    /// One message, or nothing when it was gone already.
    pub(crate) fn one(
        (channel_id, message_id): (ChannelId, MessageId),
        outcome: MessageDeletion,
    ) -> Self {
        let mut removed = Self::default();
        if outcome.deleted {
            let gone = Gone {
                channel_id,
                message_id,
                was_pinned: outcome.was_pinned,
                batch: None,
            };
            removed.steps.push((outcome.op_seq, Step::Gone(gone)));
        }
        removed.with_files(outcome.freed_attachments, outcome.cascade)
    }

    /// Several of one channel in one act, which clients may show as one.
    pub(crate) fn several(channel_id: ChannelId, outcome: BulkDeletion) -> Self {
        let all: Vec<MessageId> = outcome.deleted.iter().map(|one| one.message_id).collect();
        let batch = (all.len() > 1).then(|| Arc::new(all));
        let gone = outcome.deleted.into_iter().map(|one| {
            let gone = Gone {
                channel_id,
                message_id: one.message_id,
                was_pinned: one.was_pinned,
                batch: batch.clone(),
            };
            (Some(one.op_seq), Step::Gone(gone))
        });
        let removed = Self {
            steps: gone.collect(),
            freed: Vec::new(),
        };
        removed.with_files(outcome.freed_attachments, outcome.cascade)
    }

    /// What grew too old; its copies are among the pruned already.
    pub(crate) fn expired(swept: SweptMessageRetention) -> Self {
        let mut removed = Self::default();
        for one in swept.pruned {
            let gone = Gone {
                channel_id: one.channel_id,
                message_id: one.message_id,
                was_pinned: one.was_pinned,
                batch: None,
            };
            removed.steps.push((one.op_seq, Step::Gone(gone)));
            removed.freed.extend(one.freed_attachments);
        }
        removed.detach(swept.detached);
        removed
    }

    /// Messages of a channel nobody sees any more: only their copies elsewhere are told of.
    pub(crate) fn out_of_sight(freed: Vec<String>, cascade: ForwardCascade) -> Self {
        Self::default().with_files(freed, cascade)
    }

    fn detach(&mut self, detached: Vec<DetachedForward>) {
        let detached = detached.into_iter();
        self.steps
            .extend(detached.map(|one| (Some(one.op_seq), Step::Detached(one))));
    }

    fn with_files(mut self, freed: Vec<String>, cascade: ForwardCascade) -> Self {
        self.freed.extend(freed);
        for copy in cascade.deleted {
            let gone = Gone {
                channel_id: copy.channel_id,
                message_id: copy.message_id,
                was_pinned: copy.was_pinned,
                batch: None,
            };
            self.steps.push((Some(copy.op_seq), Step::Gone(gone)));
            self.freed.extend(copy.freed_attachments);
        }
        self.detach(cascade.detached);
        self
    }

    /// Tells of it at once, for a removal somebody waits for.
    pub(crate) async fn announce(self, store: &Store, hub: &Hub, media: &Media) {
        self.tell(store, hub, media, false).await;
    }

    /// Tells of it no faster than open clients take it in, for a big removal nobody waits for.
    pub(crate) async fn announce_paced(self, store: &Store, hub: &Hub, media: &Media) {
        self.tell(store, hub, media, true).await;
    }

    async fn tell(mut self, store: &Store, hub: &Hub, media: &Media, mut paced: bool) {
        // A client that sees a number out of turn asks for the whole stretch again.
        self.steps.arrange_by_key(|(op_seq, _)| *op_seq);
        let mut channels = HashSet::new();
        for (op_seq, step) in self.steps {
            // A stalled subscriber would cost the full wait each time, so stop pacing for it.
            paced = paced && hub.wait_for_publish_headroom().await;
            match step {
                Step::Detached(forward) => publish_detached(store, hub, &[forward]).await,
                Step::Gone(gone) => {
                    channels.insert(gone.channel_id);
                    publish_gone(hub, op_seq, gone);
                }
            }
        }
        for channel_id in channels {
            paced = paced && hub.wait_for_publish_headroom().await;
            notify_reply(store, hub, channel_id).await;
        }
        for hex in self.freed {
            crate::blobs::release(store, media, &hex).await;
        }
    }
}

fn publish_gone(hub: &Hub, op_seq: Option<i64>, gone: Gone) {
    let (channel_id, message_id) = (gone.channel_id, gone.message_id);
    hub.publish(Event::Message(MessageEvent::Deleted {
        channel_id,
        message_id,
        op_seq,
        batch: gone.batch,
    }));
    // The DB trigger already dropped the pin row; tell live clients too.
    if gone.was_pinned {
        hub.publish(Event::Message(MessageEvent::Unpinned {
            channel_id,
            message_id,
        }));
    }
}
