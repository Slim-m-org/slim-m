// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What happens to the two places themselves: channels close, people are barred, the link dies
//! or is away for long, and somebody deletes very much at once.

use slimm_server::discord::link::{Held, Way};

use super::super::rights::time_out_here;
use super::super::world::until;
use super::{Bar, Doors, LINKED, Play};

const FOREVER: u64 = 9_000_000_000_000;

impl Play {
    /// Only while nothing is on its way.
    pub async fn change_something(&mut self, n: usize) {
        self.calm().await;
        match self.dice.below(3) {
            0 => self.move_doors().await,
            1 => self.bar_somebody(n).await,
            _ => self.close_for_a_moment(n).await,
        }
        self.calm().await;
    }

    /// Closed here and open again before anybody has to have noticed. A link that is away finds
    /// what was said right before and after it. One that watches may begin anew, so before it only
    /// what had arrived counts, and after it what was said once the rules were compared.
    async fn close_for_a_moment(&mut self, n: usize) {
        let place = self.dice.below(super::CHANNELS.len());
        if self.places[place].doors != Doors::Open {
            return;
        }
        let here = self.places[place].here;
        let is_away = self.dice.coin();
        if is_away {
            self.link.links().halt().await;
        }
        self.say_as_keeper((place, format!("before the moment {n}")))
            .await;
        if !is_away {
            self.link.settled().await;
        }
        self.link.show_here(self.keeper(), (here, false)).await;
        self.places[place].doors = Doors::HiddenHere;
        self.say_as_keeper((place, format!("in the moment {n}")))
            .await;
        self.link.show_here(self.keeper(), (here, true)).await;
        self.places[place].doors = Doors::Open;
        if !is_away {
            until("the rules to be compared", async || {
                let unsure =
                    "SELECT COUNT(*) FROM discord_link_channels WHERE unsure_at IS NOT NULL";
                (self.link.side.count(unsure).await == 0).then_some(())
            })
            .await;
            self.link.until_way_out(here, true).await;
        }
        self.say_as_keeper((place, format!("after the moment {n}")))
            .await;
        if is_away {
            self.link.restart().await;
        }
    }

    async fn move_doors(&mut self) {
        let place = self.dice.below(super::CHANNELS.len());
        let next = Doors::ALL[self.dice.below(Doors::ALL.len())];
        let (there, here) = (self.places[place].there, self.places[place].here);
        match self.places[place].doors {
            Doors::Open => {}
            Doors::OnlyIn | Doors::OnlyOut | Doors::Off => self.link.set_mode(there, "both").await,
            Doors::HiddenThere => {
                self.link.show_there(there, true);
                until("the way here to open", async || {
                    self.link.closed(here).await.0.is_none().then_some(())
                })
                .await;
            }
            Doors::HiddenHere => {
                self.link.show_here(self.keeper(), (here, true)).await;
                self.link.until_way_out(here, true).await;
            }
        }
        self.places[place].doors = next;
        match next {
            Doors::Open => {}
            Doors::OnlyIn => self.link.set_mode(there, "in").await,
            Doors::OnlyOut => self.link.set_mode(there, "out").await,
            Doors::Off => self.link.set_mode(there, "off").await,
            Doors::HiddenThere => {
                self.link.show_there(there, false);
                until("the way here to close", async || {
                    self.link.closed(here).await.0
                })
                .await;
            }
            Doors::HiddenHere => {
                self.link.show_here(self.keeper(), (here, false)).await;
                self.link.until_way_out(here, false).await;
            }
        }
    }

    async fn bar_somebody(&mut self, n: usize) {
        let who = self.dice.below(LINKED.len());
        let there = LINKED[who].0;
        let fake = self.link.fake();
        let number = fake.world().people.id(there);
        match self.bars[who] {
            Bar::Free => {}
            Bar::TimedOutThere => fake.set_timeout(number, 0),
            Bar::TimedOutHere => {
                sqlx::query("DELETE FROM member_timeouts WHERE user_id = ?")
                    .bind(self.linked[who].id)
                    .execute(&self.link.side.pool)
                    .await
                    .unwrap();
            }
            Bar::BannedThere => {
                fake.unban(there);
                fake.join(there);
            }
        }
        let next = [
            Bar::Free,
            Bar::TimedOutThere,
            Bar::TimedOutHere,
            Bar::BannedThere,
        ][self.dice.below(4)];
        self.bars[who] = next;
        let fake = self.link.fake();
        match next {
            Bar::Free => {
                self.nicks[who] = format!("{} the {n}th", LINKED[who].1);
                fake.set_nick(there, Some(&self.nicks[who]));
            }
            Bar::TimedOutThere => fake.set_timeout(number, FOREVER),
            Bar::TimedOutHere => time_out_here(&self.link, self.linked[who].id.0).await,
            Bar::BannedThere => return fake.ban(there),
        }
        fake.announce_member(there);
    }

    /// The process dies, or only the line, and Discord may have forgotten all about it.
    pub async fn kill(&mut self) {
        let how = self.dice.below(4);
        if matches!(how, 1 | 3) {
            // What was put on an old message there has to be heard before Discord forgets it.
            if std::mem::take(&mut self.is_far_marked) {
                self.link.heard(self.marks).await;
            }
            self.has_gap = true;
        }
        match how {
            0 => self.link.fake().log().cut(false),
            1 => self.link.fake().log().cut(true),
            2 => self.link.restart().await,
            _ => {
                self.link.links().halt().await;
                self.link.fake().log().cut(true);
                self.link.restart().await;
            }
        }
    }

    /// The link is away while more is said than Discord gives in one answer, and while people
    /// change and delete what is older.
    pub async fn long_gap(&mut self, n: usize) {
        self.calm().await;
        self.link.links().halt().await;
        let place = self.dice.below(super::CHANNELS.len());
        for line in 0..130 {
            self.say_plainly((place, format!("line {line} of the gap at {n}")))
                .await;
        }
        for step in 0..8 {
            match step % 2 {
                0 => self.delete().await,
                _ => self.say(n * 1000 + step).await,
            }
        }
        self.link.fake().log().cut(true);
        self.has_gap = true;
        self.link.restart().await;
        self.calm().await;
    }

    /// Somebody there deletes more old messages at once than the brake lets through.
    pub async fn clear_history(&mut self) {
        self.calm().await;
        let general = self.places[0].there;
        let all = self.link.side.held(general).await;
        let is_old = |id: &u64| self.said.iter().all(|said| said.there != Some(*id));
        self.cleared = all.into_iter().filter(is_old).take(340).collect();
        assert_eq!(self.cleared.len(), 340, "too little was copied");
        for some in self.cleared.chunks(100) {
            self.link.fake().delete_many(general, some);
        }
        until("the brake", async || {
            self.link.status().await.is_held_in.then_some(())
        })
        .await;
    }

    pub async fn release(&mut self) {
        self.calm().await;
        let state = &self.link.side.state;
        let links = self.link.links();
        links
            .let_go(state, (Way::FromDiscord, Held::CarryOut))
            .await
            .unwrap();
        self.calm().await;
        assert!(
            !self.link.status().await.is_held_in,
            "one release is not enough"
        );
    }
}
