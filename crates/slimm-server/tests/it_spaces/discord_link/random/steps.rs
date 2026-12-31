// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What people do on both sides, one thing at a time.

use std::time::{Duration, Instant};

use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use uuid::Uuid;

use super::super::media::{file_there, upload};
use super::super::world::{Member, number};
use super::{Bar, Doors, LINKED, Play, Said, Who};

/// What is known of a message before it is said.
struct Draft {
    place: usize,
    who: Who,
    text: String,
    has_file: bool,
    answers: Option<usize>,
}

/// Four thousand characters at most here, which are two or three messages there.
fn long(text: &str) -> String {
    let line = format!("{text} {}", "goes on ".repeat(140));
    [line.trim(); 3].join("\n")
}

impl Play {
    pub async fn step(&mut self, n: usize) {
        match self.dice.below(100) {
            0..=43 => self.say(n).await,
            44..=58 => self.rewrite(n).await,
            59..=69 => self.delete().await,
            70..=83 => self.react().await,
            84..=90 => self.pin().await,
            91..=95 => self.repeat().await,
            _ => self.open_thread(n).await,
        }
    }

    /// Whether what somebody does in a place on their side may be on the other.
    fn may_cross(&self, (place, who): (usize, Who), is_from_there: bool) -> bool {
        let doors = self.doors(place);
        let is_open = match is_from_there {
            true => doors.lets_in(),
            false => doors.lets_out(),
        };
        is_open && self.bar(who) == Bar::Free
    }

    fn who_there(&mut self) -> Who {
        let who = self.dice.below(LINKED.len());
        match self.dice.below(10) {
            0 => Who::Bridge,
            // Discord itself lets nobody speak whom it timed out or banned.
            1..=3 if matches!(self.bars[who], Bar::Free | Bar::TimedOutHere) => Who::Both(who),
            _ => Who::There(10 + self.dice.below(8) as u64),
        }
    }

    fn who_here(&mut self, place: usize) -> Who {
        let keeper = Who::Here(self.people.len() - 1);
        if self.doors(place).is_hidden() {
            return keeper;
        }
        let who = self.dice.below(LINKED.len());
        match self.dice.below(10) {
            0 => keeper,
            1..=3 if self.bars[who] != Bar::TimedOutHere => Who::Both(who),
            _ => Who::Here(self.dice.below(self.people.len() - 1)),
        }
    }

    pub async fn say(&mut self, n: usize) {
        let place = self.dice.below(self.places.len());
        let is_there = self.dice.coin();
        let text = format!("number {n} of all");
        let who = match is_there {
            true => self.who_there(),
            false => self.who_here(place),
        };
        let (text, has_file, is_answer) = match self.dice.below(10) {
            0 if !is_there => (long(&text), false, false),
            1 => (text, true, false),
            2 | 3 => (text, false, true),
            _ => (text, false, false),
        };
        // Whoever answers sees what they answer.
        let mut answers = None;
        if is_answer {
            answers = self.pick(|_, said| said.place == place);
            if let Some(to) = answers {
                let is_seen = match is_there {
                    true => self.there(to).await.is_some(),
                    false => self.is_here(to).await,
                };
                answers = answers.filter(|_| is_seen);
            }
        }
        let draft = Draft {
            place,
            who,
            text,
            has_file,
            answers,
        };
        match is_there {
            true => self.say_there(draft).await,
            false => self.say_here(draft).await,
        };
    }

    /// Plain words there, by somebody without an account here.
    pub async fn say_plainly(&mut self, (place, text): (usize, String)) -> usize {
        let who = Who::There(10 + self.dice.below(8) as u64);
        let draft = Draft {
            place,
            who,
            text,
            has_file: false,
            answers: None,
        };
        self.say_there(draft).await
    }

    /// Plain words here, by the administrator, who sees every channel.
    pub async fn say_as_keeper(&mut self, (place, text): (usize, String)) {
        let draft = Draft {
            place,
            who: Who::Here(self.people.len() - 1),
            text,
            has_file: false,
            answers: None,
        };
        self.say_here(draft).await;
    }

    async fn say_there(&mut self, draft: Draft) -> usize {
        let fake = self.link.fake();
        let channel = self.places[draft.place].there;
        let mut parts = json!({ "content": draft.text });
        let mut file = None;
        if draft.has_file {
            let name = format!("theirs-{}.bin", self.said.len());
            let (about, size) = file_there(&self.link, channel, &name);
            parts["attachments"] = json!([about]);
            file = Some((name, size));
        }
        if let Some(to) = draft.answers {
            let there = self.there(to).await.expect("whoever answers saw it");
            parts["type"] = json!(19);
            parts["message_reference"] = json!({ "type": 0, "channel_id": channel.to_string(),
                "message_id": there.to_string() });
            parts["referenced_message"] = json!(fake.message(channel, there));
        }
        let who = match draft.who {
            Who::There(who) => who,
            Who::Both(n) => LINKED[n].0,
            _ => {
                parts["webhook_id"] = json!("77");
                parts["author"] =
                    json!({ "id": "77", "username": "some bridge", "bot": true, "avatar": null });
                5
            }
        };
        let there = fake.post(channel, who, parts);
        let here = self.link.side.id(Kind::Message, there).await;
        self.note(draft, (here, Some(there)), file)
    }

    async fn say_here(&mut self, draft: Draft) -> usize {
        let who = self.member(draft.who);
        let mut parts = json!({ "content": draft.text });
        let mut file = None;
        if draft.has_file {
            let name = format!("mine-{}.bin", self.said.len());
            let bytes = name.repeat(20).into_bytes();
            file = Some((name.clone(), bytes.len() as i64));
            let about = upload(&self.link, who, &name, bytes).await;
            parts["attachment_ids"] = json!([about["id"]]);
        }
        if let Some(to) = draft.answers {
            parts["reply_to_id"] = json!(self.said[to].here);
        }
        let channel = self.places[draft.place].here;
        let here = self.link.say_in(who, channel, parts).await;
        self.note(draft, (here, None), file)
    }

    fn name_there(&self, who: Who) -> String {
        match who {
            Who::Both(n) => self.nicks[n].clone(),
            Who::Here(0) => "ann (slim-m)".to_owned(),
            Who::Here(1) => "ben (slim-m)".to_owned(),
            _ => "Admin (slim-m)".to_owned(),
        }
    }

    fn note(
        &mut self,
        draft: Draft,
        (here, there): (Uuid, Option<u64>),
        file: Option<(String, i64)>,
    ) -> usize {
        let is_from_there = there.is_some();
        self.said.push(Said {
            place: draft.place,
            who: draft.who,
            is_from_there,
            has_crossed: self.may_cross((draft.place, draft.who), is_from_there),
            here,
            there,
            text_across: draft.text.clone(),
            text: draft.text,
            name: self.name_there(draft.who),
            file,
            answers: draft.answers,
            has_thread: false,
            time: self.time,
            at: Instant::now(),
            is_gone: false,
            from_there: Vec::new(),
            from_here: Vec::new(),
            is_pinned: false,
            grown_as: Vec::new(),
            was_cut: false,
        });
        self.said.len() - 1
    }

    async fn rewrite(&mut self, n: usize) {
        // Only where the author still can: a ban there and a timeout here take that away.
        let can = |play: &Self, said: &Said| match said.is_from_there {
            true => play.bar(said.who) != Bar::BannedThere,
            false => {
                let is_keeper = said.who == Who::Here(play.people.len() - 1);
                play.bar(said.who) != Bar::TimedOutHere
                    && (is_keeper || !play.doors(said.place).is_hidden())
            }
        };
        let Some(message) = self.pick(can) else {
            return;
        };
        let mut text = format!("changed by {n}");
        let was_long = self.said[message].text.len() > 2000;
        if self.dice.below(6) == 0 && !self.said[message].is_from_there {
            text = long(&text);
            let name = self.name_there(self.said[message].who);
            self.said[message].grown_as.push(name);
        } else {
            self.said[message].was_cut |= was_long;
        }
        let said = &self.said[message];
        let (place, who) = (said.place, said.who);
        match said.there {
            Some(there) => {
                let channel = self.places[place].there;
                self.link.fake().say_anew(channel, there, &text);
            }
            None => {
                let (channel, here) = (self.places[place].here, said.here);
                let path = format!("/channels/{channel}/messages/{here}");
                self.asks(who, ("PATCH", &path), json!({ "content": text }))
                    .await;
            }
        }
        let crosses = self.may_cross((place, who), self.said[message].is_from_there);
        let said = &mut self.said[message];
        if said.has_crossed && crosses {
            said.text_across.clone_from(&text);
        }
        said.text = text;
    }

    async fn asks(&self, who: Who, (method, path): (&str, &str), body: Value) -> Value {
        self.ask_as(self.member(who), (method, path), body).await
    }

    pub async fn ask_as(&self, who: &Member, (method, path): (&str, &str), body: Value) -> Value {
        let (status, answer) = self.link.ask(who, (method, path), body).await;
        assert!(status.is_success(), "{method} {path}: {status} {answer}");
        answer
    }

    /// What is deleted goes on both sides, whatever else is closed.
    pub async fn delete(&mut self) {
        let Some(message) = self.pick(|_, said| !said.has_thread) else {
            return;
        };
        let place = &self.places[self.said[message].place];
        let mut there: Vec<u64> = match self.said[message].there {
            Some(there) => vec![there],
            None => self.parts(message).await,
        };
        there.retain(|id| !self.link.fake().is_deleted(*id));
        if self.dice.coin() && !there.is_empty() {
            // Any part stands for all of a long text, unless it goes because the text got shorter.
            let is_changing = self.is_on_its_way(self.said[message].here, "words").await;
            let is_shrinking = is_changing && self.said[message].was_cut;
            let most = if is_shrinking { 1 } else { there.len() };
            let part = there[self.dice.below(most)];
            self.link.fake().delete(place.there, part);
        } else if self.is_here(message).await {
            let path = format!(
                "/channels/{}/messages/{}",
                place.here, self.said[message].here
            );
            self.ask_as(self.keeper(), ("DELETE", &path), Value::Null)
                .await;
        } else {
            return;
        }
        self.said[message].is_gone = true;
    }

    /// Another bridge brings back what the link carried a moment ago.
    async fn repeat(&mut self) {
        let is_fresh = |play: &Self, said: &Said| {
            !said.is_from_there
                && play.is_shared(said)
                && said.at.elapsed() < Duration::from_secs(60)
                && said.answers.is_none()
                && said.file.is_none()
                && said.text == said.text_across
                && said.text.starts_with("number")
                && said.text.len() < 100
        };
        let Some(message) = self.pick(is_fresh) else {
            return;
        };
        // It repeats what it sees there or here, and both after the link sent it.
        if self.there(message).await.is_none() {
            return;
        }
        let (place, text) = (self.said[message].place, &self.said[message].text);
        let name = self.said[message].name.trim_end_matches(" (slim-m)");
        let text = match self.dice.below(3) {
            0 => text.clone(),
            1 => format!("**{name}**: {text}"),
            _ => format!("<{name}> {text}"),
        };
        let parts = json!({ "content": text, "webhook_id": "78",
            "author": { "id": "78", "username": "a circle", "bot": true, "avatar": null } });
        let id = self.link.fake().post(self.places[place].there, 5, parts);
        self.copies.push((place, id));
    }

    async fn open_thread(&mut self, n: usize) {
        if self.places.len() >= super::CHANNELS.len() + 3 {
            return self.say(n).await;
        }
        self.calm().await;
        let fits = |play: &Self, said: &Said| {
            play.is_shared(said) && !said.has_thread && play.places[said.place].head.is_none()
        };
        let Some(message) = self.pick(fits) else {
            return;
        };
        let there = self.there(message).await.expect("nothing is on its way");
        let head = self.said[message].place;
        self.said[message].has_thread = true;
        let text = format!("number {n} of all, in a thread");
        if self.dice.coin() {
            let channel = self.places[head].there;
            let fake = self.link.fake();
            fake.open_thread(channel, Some(there), &format!("talk {n}"));
            fake.announce_channel(there);
            let writer = 10 + self.dice.below(8) as u64;
            let id = self.link.fake().say(there, writer, &text);
            let here = self.link.copy_of(id).await;
            self.link.until_words(here, Some(&text)).await;
            let thread: Uuid = sqlx::query_scalar("SELECT channel_id FROM messages WHERE id = ?")
                .bind(here)
                .fetch_one(&self.link.side.pool)
                .await
                .unwrap();
            self.add_place((there, thread), head);
            self.first_in_thread((Who::There(writer), text), (here, Some(id)));
        } else {
            let channel = self.places[head].here;
            let path = format!(
                "/channels/{channel}/messages/{}/thread",
                self.said[message].here
            );
            let who = Who::Here(0);
            let thread = self.asks(who, ("POST", &path), json!({})).await;
            let thread: Uuid = thread["id"].as_str().unwrap().parse().unwrap();
            let words = json!({ "content": text });
            let here = self.link.say_in(self.member(who), thread, words).await;
            let first = self.link.there(there, &text).await;
            assert!(number(&first) > there);
            self.add_place((there, thread), head);
            self.first_in_thread((who, text), (here, None));
        }
    }

    fn add_place(&mut self, (there, here): (u64, Uuid), head: usize) {
        self.places.push(super::Place {
            there,
            here,
            head: Some(head),
            doors: Doors::Open,
        });
    }

    fn first_in_thread(&mut self, (who, text): (Who, String), ids: (Uuid, Option<u64>)) {
        let draft = Draft {
            place: self.places.len() - 1,
            who,
            text,
            has_file: false,
            answers: None,
        };
        self.note(draft, ids, None);
    }
}
