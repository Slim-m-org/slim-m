// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What people put on messages: reactions and pins.

use serde_json::Value;
use uuid::Uuid;

use super::super::world::number;
use super::{Doors, EMOJI, Play, Said};

impl Play {
    /// Only where both sides see the message and what is put on it.
    pub fn is_shared(&self, said: &Said) -> bool {
        said.has_crossed && self.doors(said.place) == Doors::Open
    }

    /// Whether what is put on this message there may never be looked at: it is far back, and
    /// Discord forgot the session. Without that it is heard like everything else.
    fn is_out_of_reach(&mut self, channel: u64, there: u64) -> bool {
        let newer = |message: &&Value| number(message) > there;
        let is_far = self.link.new_there(channel).iter().filter(newer).count() >= 95;
        self.is_far_marked |= is_far && !self.has_gap;
        is_far && self.has_gap
    }

    pub async fn react(&mut self) {
        let Some(message) = self.pick(Self::is_shared) else {
            return;
        };
        let emoji = self.dice.below(EMOJI.len());
        let place = self.places[self.said[message].place].there;
        if self.dice.coin() {
            let who = 10 + self.dice.below(8) as u64;
            let who = self.link.fake().world().people.id(who);
            let Some(there) = self.there(message).await else {
                return;
            };
            if self.link.fake().is_deleted(there) || self.is_out_of_reach(place, there) {
                return;
            }
            let is_on = flip(&mut self.said[message].from_there, (who, emoji));
            let fake = self.link.fake();
            fake.react((place, there), who, EMOJI[emoji], is_on);
        } else if self.is_here(message).await {
            let who = self.dice.below(self.people.len());
            let is_on = flip(&mut self.said[message].from_here, (who, emoji));
            let here = self.said[message].here;
            self.link
                .react(&self.people[who], here, EMOJI[emoji], is_on)
                .await;
        }
    }

    pub async fn is_pinned_here(&self, id: Uuid) -> bool {
        sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM pinned_messages WHERE message_id = ?)")
            .bind(id)
            .fetch_one(&self.link.side.pool)
            .await
            .unwrap()
    }

    /// Whether a pin set or taken down here is on its way there. Until it arrived it holds
    /// against what somebody does there in that moment.
    async fn is_pin_on_its_way(&self, id: Uuid) -> bool {
        self.is_on_its_way(id, "pin").await
    }

    pub async fn is_on_its_way(&self, id: Uuid, line: &str) -> bool {
        sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_link_outbox WHERE message_id = ? AND line = ?)",
        )
        .bind(id)
        .bind(line)
        .fetch_one(&self.link.side.pool)
        .await
        .unwrap()
    }

    /// Somebody can only take down a pin they see, so a side that lags behind is left alone.
    pub async fn pin(&mut self) {
        let Some(message) = self.pick(Self::is_shared) else {
            return;
        };
        let wanted = !self.said[message].is_pinned;
        let (here, place) = (self.said[message].here, self.said[message].place);
        let (channel, channel_here) = (self.places[place].there, self.places[place].here);
        let there = self.there(message).await;
        let there = there.filter(|there| !self.link.fake().is_deleted(*there));
        if let (true, Some(there)) = (self.dice.coin(), there) {
            let shown = self.link.fake().message(channel, there);
            if shown.is_none_or(|shown| (shown["pinned"] == true) == wanted)
                || self.is_pin_on_its_way(here).await
                || self.is_out_of_reach(channel, there)
            {
                return;
            }
            self.link.fake().set_pin(channel, there, wanted);
        } else if self.is_here(message).await && self.is_pinned_here(here).await != wanted {
            let path = format!("/channels/{channel_here}/messages/{here}/pin");
            let method = if wanted { "PUT" } else { "DELETE" };
            self.ask_as(self.keeper(), (method, &path), Value::Null)
                .await;
        } else {
            return;
        }
        self.said[message].is_pinned = wanted;
    }
}

/// Puts something on or takes it off, and says whether it is on now.
fn flip<T: PartialEq>(all: &mut Vec<T>, one: T) -> bool {
    match all.iter().position(|known| *known == one) {
        Some(at) => {
            all.remove(at);
            false
        }
        None => {
            all.push(one);
            true
        }
    }
}
