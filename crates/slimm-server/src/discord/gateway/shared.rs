// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the sessions that follow the same events read once for all of them.

use std::collections::VecDeque;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use tokio::sync::OnceCell;

use crate::discord::view::{Common, Places, View};
use crate::hub::{Event, MessageEvent};
use crate::ids::ChannelId;

/// Events whose reads are kept. A session further behind reads for itself.
const KEPT: usize = 64;
/// How old the list may be that a starting session is given. A new message moves what a
/// channel says its last message is, and that is no change of the channel.
const FRESH: Duration = Duration::from_secs(5);

#[derive(Default)]
struct Slot {
    /// The hub's `places_epoch` this list was asked for at.
    epoch: u64,
    places: Arc<OnceCell<Places>>,
}

#[derive(Default)]
pub(super) struct Shared {
    /// The event is kept too: its address is what tells it from others.
    events: Mutex<VecDeque<(Event, Arc<Common>)>>,
    places: Mutex<Slot>,
}

/// Whether both are the same publish of the same event, as far as that can be told.
fn is_same(one: &Event, other: &Event) -> bool {
    let (Event::Message(one), Event::Message(other)) = (one, other) else {
        return false;
    };
    match (one, other) {
        (
            MessageEvent::Created { message: one, .. },
            MessageEvent::Created { message: other, .. },
        )
        | (
            MessageEvent::Edited { message: one, .. },
            MessageEvent::Edited { message: other, .. },
        ) => Arc::ptr_eq(one, other),
        (
            MessageEvent::ComponentsChanged {
                components: one, ..
            },
            MessageEvent::ComponentsChanged {
                components: other, ..
            },
        ) => Arc::ptr_eq(one, other),
        (
            MessageEvent::EmbedsChanged { embeds: one, .. },
            MessageEvent::EmbedsChanged { embeds: other, .. },
        ) => Arc::ptr_eq(one, other),
        (
            MessageEvent::AttachmentsChanged {
                attachments: one, ..
            },
            MessageEvent::AttachmentsChanged {
                attachments: other, ..
            },
        ) => Arc::ptr_eq(one, other),
        (
            MessageEvent::ReactionsChanged {
                moved: Some(one), ..
            },
            MessageEvent::ReactionsChanged {
                moved: Some(other), ..
            },
        ) => Arc::ptr_eq(one, other),
        _ => false,
    }
}

impl Shared {
    /// What was read for this event so far; nothing yet for one that cannot be told apart.
    pub(super) fn of(&self, event: &Event) -> Arc<Common> {
        if !is_same(event, event) {
            return Arc::default();
        }
        let mut events = self.events.lock().unwrap_or_else(PoisonError::into_inner);
        let known = events.iter().rev().find(|(one, _)| is_same(one, event));
        if let Some((_, common)) = known {
            return common.clone();
        }
        if events.len() >= KEPT {
            events.pop_front();
        }
        let common = Arc::<Common>::default();
        events.push_back((event.clone(), common.clone()));
        common
    }

    /// Takes a channel that was just deleted out of the list instead of having all of it read
    /// again. Only when that is all that changed: the list is one change old and still has the
    /// channel, so its deletion is that change. One with threads is left to the reading, which
    /// knows what becomes of them.
    pub(super) fn forget(&self, epoch: u64, channel: ChannelId) {
        let mut slot = self.places.lock().unwrap_or_else(PoisonError::into_inner);
        if slot.epoch + 1 != epoch {
            return;
        }
        let without = slot.places.get().and_then(|all| all.without(channel));
        if let Some(without) = without {
            *slot = Slot {
                epoch,
                places: Arc::new(OnceCell::new_with(Some(without))),
            };
        }
    }

    /// Every channel as of the last change of any, for `view` to pick from.
    pub(super) async fn places(
        &self,
        view: &View,
        is_start: bool,
    ) -> anyhow::Result<Arc<OnceCell<Places>>> {
        // Read before the list is, so a change during the reading makes the next one ask again.
        let epoch = view.discord.app.hub.places_epoch();
        let cell = {
            let mut slot = self.places.lock().unwrap_or_else(PoisonError::into_inner);
            let read_at = slot.places.get().map(|places| places.read_at);
            let is_old = is_start && read_at.is_some_and(|at| at.elapsed() > FRESH);
            if slot.epoch < epoch || is_old {
                *slot = Slot {
                    epoch,
                    places: Arc::default(),
                };
            }
            slot.places.clone()
        };
        cell.get_or_try_init(|| view.all_places()).await?;
        Ok(cell)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::MessageId;

    fn change() -> Event {
        Event::Message(MessageEvent::EmbedsChanged {
            channel_id: ChannelId::generate(),
            message_id: MessageId::generate(),
            embeds: Arc::default(),
        })
    }

    #[test]
    fn one_event_is_read_for_once_and_only_the_last_are_kept() {
        let shared = Shared::default();
        let first = change();
        let common = shared.of(&first);
        assert!(Arc::ptr_eq(&common, &shared.of(&first.clone())));
        assert!(!Arc::ptr_eq(&common, &shared.of(&change())));
        for _ in 0..KEPT {
            shared.of(&change());
        }
        assert!(!Arc::ptr_eq(&common, &shared.of(&first)));
        assert_eq!(shared.events.lock().unwrap().len(), KEPT);
        let gone = Event::CategoryChanged;
        assert!(!Arc::ptr_eq(&shared.of(&gone), &shared.of(&gone)));
    }
}
