// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Compares both sides with what was said, field by field. What differs is said in words.

use std::collections::{HashMap, HashSet};
use std::time::Duration;

use serde_json::Value;
use uuid::Uuid;

use super::super::kept_out::OVERLAPPING;
use super::super::media::files;
use super::super::world::number;
use super::{EMOJI, Play, Said, Who};

/// Discord writes a line of its own under every pin.
const PIN_LINE: i64 = 6;

/// Without the spaces and lines where a long text was cut.
fn squeezed(text: &str) -> String {
    text.chars().filter(|c| !c.is_whitespace()).collect()
}

/// The line about the answered message, if there is one, and the words below it.
fn answer(text: &str) -> (Option<&str>, &str) {
    match text.split_once('\n') {
        Some((line, words)) if line.starts_with("-# ") => (Some(line), words),
        _ => (None, text),
    }
}

impl Play {
    pub async fn differences(&self) -> Vec<String> {
        let mut found = Vec::new();
        for (n, said) in self.said.iter().enumerate() {
            let name = format!("{n} ({:.40?}, {:?})", said.text, said.who);
            for what in self.of_one((n, said)).await {
                found.push(format!("{name}: {what}"));
            }
        }
        for place in 0..self.places.len() {
            for what in self.of_place(place).await {
                found.push(format!("place {place}: {what}"));
            }
        }
        for id in &self.cleared {
            if self
                .link
                .words(self.link.copy_of(*id).await)
                .await
                .is_some()
            {
                found.push(format!(
                    "{id} was deleted with many others and is still here"
                ));
            }
        }
        for (_, id) in &self.copies {
            if self
                .link
                .words(self.link.copy_of(*id).await)
                .await
                .is_some()
            {
                found.push(format!("{id} went round in a circle"));
            }
        }
        if self.link.side.count(OVERLAPPING).await > 0 {
            found.push("stretches that were left out lie in each other".to_owned());
        }
        let status = self.link.status().await;
        if status.set_aside > 0 {
            found.push(format!("set aside: {:?}", status.aside));
        }
        found
    }

    /// The messages there that one message is.
    async fn shown(&self, (n, said): (usize, &Said)) -> Vec<Value> {
        let ids = match said.there {
            Some(there) => vec![there],
            None => self.parts(n).await,
        };
        let fake = self.link.fake();
        let channel = self.places[said.place].there;
        ids.into_iter()
            .filter(|id| !fake.is_deleted(*id))
            .filter_map(|id| fake.message(channel, id))
            .collect()
    }

    async fn of_one(&self, (n, said): (usize, &Said)) -> Vec<String> {
        let mut found = Vec::new();
        let here = self.link.words(said.here).await;
        let there = self.shown((n, said)).await;
        if said.is_gone {
            if here.is_some() || !there.is_empty() {
                found.push(format!("deleted, but {here:?} is here and {there:?} there"));
            }
            return found;
        }
        let (is_here, is_there) = match said.is_from_there {
            true => (said.has_crossed, true),
            false => (true, said.has_crossed),
        };
        if (here.is_some(), !there.is_empty()) != (is_here, is_there) {
            let is = (here.is_some(), !there.is_empty());
            found.push(format!(
                "(here, there) is {is:?} and should be {:?}",
                (is_here, is_there)
            ));
            return found;
        }
        let (text_here, text_there) = match said.is_from_there {
            true => (&said.text_across, &said.text),
            false => (&said.text, &said.text_across),
        };
        if let Some(here) = here.filter(|here| here != text_here) {
            found.push(format!("{here:?} here, not {text_here:?}"));
        }
        if !there.is_empty() {
            found.extend(self.of_words((said, text_there), &there).await);
        }
        if is_here && is_there {
            found.extend(self.of_files(said, &there[0]).await);
            found.extend(self.of_marks(said, &there[0]).await);
            if said.is_from_there {
                found.extend(self.of_author(said).await);
            }
        }
        found
    }

    /// Words, author and answer as Discord shows them.
    async fn of_words(&self, (said, wanted): (&Said, &str), there: &[Value]) -> Vec<String> {
        let mut found = Vec::new();
        let words = there
            .iter()
            .map(|part| part["content"].as_str().unwrap_or(""));
        let words: Vec<&str> = words.collect();
        let words = words.join("\n");
        if said.is_from_there {
            if words != wanted {
                found.push(format!("{words:?} there, not {wanted:?}"));
            }
            return found;
        }
        let (line, words) = answer(&words);
        if squeezed(words) != squeezed(wanted) {
            found.push(format!("{words:?} there, not {wanted:?}"));
        }
        if line.is_some() != said.answers.is_some() {
            found.push(format!("the line about an answer is {line:?}"));
        }
        // What stayed here is not told by an answer to it.
        if let (Some(line), Some(to)) = (line, said.answers) {
            let to = &self.said[to];
            let has_stayed = !to.is_from_there && !to.has_crossed;
            if has_stayed && !line.contains("only in the Space") && !line.contains("deleted") {
                found.push(format!("it tells of what stayed here: {line}"));
            }
        }
        // A text that grew later has parts under the name of that day.
        for (at, part) in there.iter().enumerate() {
            let name = part["author"]["username"].as_str().unwrap_or("");
            let is_of_then = at > 0 && said.grown_as.iter().any(|then| then == name);
            if name != said.name && !is_of_then {
                found.push(format!("{name:?} there, not {:?}", said.name));
            }
        }
        found
    }

    async fn of_author(&self, said: &Said) -> Option<String> {
        let row: (Uuid, Option<i64>) = sqlx::query_as(
            "SELECT m.author_id, p.snowflake FROM messages m
               LEFT JOIN imported_people p ON p.user_id = m.author_id WHERE m.id = ?",
        )
        .bind(said.here)
        .fetch_one(&self.link.side.pool)
        .await
        .unwrap();
        let people = &self.link.fake().world().people;
        let is_right = match said.who {
            Who::Both(who) => row.0 == self.linked[who].id.0,
            Who::There(who) => row.1 == Some(people.id(who) as i64),
            _ => true,
        };
        (!is_right).then(|| format!("{row:?} is not {:?}", said.who))
    }

    /// Files are fetched in their own time, so they are waited for.
    async fn of_files(&self, said: &Said, there: &Value) -> Option<String> {
        let wanted: Vec<_> = said.file.clone().into_iter().collect();
        let shown: Vec<(String, i64)> = match said.is_from_there {
            true => {
                let mut here = files(&self.link, said.here).await;
                for _ in 0..600 {
                    if here == wanted {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                    here = files(&self.link, said.here).await;
                }
                here
            }
            false => {
                let all = there["attachments"].as_array().into_iter().flatten();
                let of = |file: &Value| {
                    let name = file["filename"].as_str()?.to_owned();
                    Some((name, file["size"].as_i64()?))
                };
                all.filter_map(of).collect()
            }
        };
        (shown != wanted).then(|| format!("files {shown:?}, not {wanted:?}"))
    }

    async fn of_marks(&self, said: &Said, there: &Value) -> Vec<String> {
        let mut found = Vec::new();
        let pins = (
            self.is_pinned_here(said.here).await,
            there["pinned"] == true,
        );
        if pins != (said.is_pinned, said.is_pinned) {
            let wanted = said.is_pinned;
            found.push(format!("pinned {wanted}, but (here, there) is {pins:?}"));
        }
        let bot = self.link.fake().world().people.id(1);
        let place = self.places[said.place].there;
        for (at, emoji) in EMOJI.iter().enumerate() {
            let theirs = said.from_there.iter().filter(|(_, e)| *e == at).count() as i64;
            let ours = said.from_here.iter().filter(|(_, e)| *e == at).count() as i64;
            let count: i64 = sqlx::query_scalar(
                "SELECT (SELECT COUNT(*) FROM reactions WHERE message_id = ?1 AND emoji = ?2)
                      + COALESCE((SELECT count FROM imported_reactions WHERE message_id = ?1 AND emoji = ?2), 0)",
            )
            .bind(said.here)
            .bind(emoji)
            .fetch_one(&self.link.side.pool)
            .await
            .unwrap();
            if count != theirs + ours {
                found.push(format!("{count} {emoji} here, not {theirs} + {ours}"));
            }
            let shown = self.link.fake().reactors(place, number(there), emoji);
            if shown.contains(&bot) != (ours > 0) {
                found.push(format!("the bot's {emoji} there with {ours} here"));
            }
        }
        found
    }

    /// Nothing more than was said, and everything in its order.
    async fn of_place(&self, place: usize) -> Vec<String> {
        let mut found = Vec::new();
        let of = &self.places[place];
        let from = match of.head {
            Some(_) => 0,
            None => 1_099_511_627_776_i64,
        };
        let here: Vec<Uuid> = sqlx::query_scalar(
            "SELECT id FROM messages WHERE channel_id = ? AND deleted_at IS NULL AND seq >= ? ORDER BY seq",
        )
        .bind(of.here)
        .bind(from)
        .fetch_all(&self.link.side.pool)
        .await
        .unwrap();
        let there = self.link.new_there(of.there).into_iter();
        let there: Vec<u64> = there
            .filter(|message| message["type"] != PIN_LINE)
            .map(|message| number(&message))
            .collect();

        let mut by_here = HashMap::new();
        let mut by_there = HashMap::new();
        let said = self.said.iter().enumerate();
        for (n, one) in said.filter(|(_, one)| one.place == place) {
            by_here.insert(one.here, n);
            match one.there {
                Some(there) => drop(by_there.insert(there, n)),
                None => by_there.extend(self.parts(n).await.into_iter().map(|id| (id, n))),
            }
        }
        let mut firsts = HashSet::new();
        let copies: HashSet<u64> = self.copies.iter().map(|(_, id)| *id).collect();
        let strange = here.iter().filter(|id| !by_here.contains_key(id));
        found.extend(strange.map(|id| format!("nobody said {id}, which is here")));
        let strange = there.iter();
        let strange = strange.filter(|id| !by_there.contains_key(id) && !copies.contains(id));
        found.extend(strange.map(|id| format!("nobody said {id}, which is there")));

        let here = here.iter().filter_map(|id| by_here.get(id).copied());
        let there = there.iter().filter_map(|id| by_there.get(id).copied());
        let there = there.filter(|n| firsts.insert(*n) || self.said[*n].grown_as.is_empty());
        found.extend(self.of_order(("here", here.collect())));
        found.extend(self.of_order(("there", there.collect())));
        found
    }

    /// What one side said keeps its order, and nothing comes before what was said long before.
    fn of_order(&self, (side, order): (&str, Vec<usize>)) -> Vec<String> {
        let mut found = Vec::new();
        for from_there in [true, false] {
            let of = order.iter();
            let of: Vec<_> = of
                .filter(|n| self.said[**n].is_from_there == from_there)
                .collect();
            if !of.is_sorted() {
                found.push(format!(
                    "another order {side} of what came from there ({from_there}): {of:?}"
                ));
            }
        }
        let times: Vec<_> = order.iter().map(|n| self.said[*n].time).collect();
        if !times.is_sorted() {
            found.push(format!("later before earlier {side}: {times:?}"));
        }
        found
    }
}
