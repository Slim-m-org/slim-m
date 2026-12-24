// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The order to leave a socket to the front door goes the way of the events and says how many
//! went before it.

use super::{Event, Hub};
use crate::ids::{ChannelId, UserId};
use crate::sleep::parking::Sleep;

fn fleeting() -> Event {
    Event::TtsFailed {
        user_id: UserId::generate(),
        channel_id: ChannelId::generate(),
    }
}

#[test]
fn the_order_comes_behind_the_events_and_counts_those_before_it() {
    let hub = Hub::new();
    let mut events = hub.subscribe();
    hub.publish(Event::ReportsChanged);
    hub.publish(fleeting());
    hub.publish(Event::CategoryChanged);
    hub.order_to_park(Sleep::new());
    hub.publish(Event::ReportsChanged);

    assert!(matches!(events.try_recv(), Ok(Event::ReportsChanged)));
    assert!(matches!(events.try_recv(), Ok(Event::CategoryChanged)));
    let Ok(Event::Park(order)) = events.try_recv() else {
        panic!("the order comes third");
    };
    assert_eq!(order.heard, 2, "nobody waits for a fleeting one");
    assert_eq!(hub.published(), 3, "the late one shows, the order does not");
}
