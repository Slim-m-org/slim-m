// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A workspace of any size. Messages are spread evenly over its channels and days.

use std::io::{self, Write};

use serde_json::{Value, json};

use crate::zip::{Raw, Writer};

const WORDS: [&str; 16] = [
    "anchor", "harbour", "please", "the", "review", "tomorrow", "build", "and", "again", "with",
    "ship", "we", "plan", "looks", "good", "maybe",
];
const DAY: i64 = 86_400;

#[derive(Debug, Clone)]
pub struct Spec {
    pub people: u64,
    pub channels: u64,
    /// All lines, answers in threads among them.
    pub messages: u64,
    pub days: u64,
    /// When it began, in seconds since 1970.
    pub since: i64,
    /// One line in so many brings a file; 0 for none.
    pub files_every: u64,
    /// Where links to files lead.
    pub at: String,
}

impl Default for Spec {
    fn default() -> Self {
        Self {
            people: 200,
            channels: 40,
            messages: 100_000,
            days: 700,
            since: 1_600_000_000,
            files_every: 0,
            at: "https://files.slack.com".to_owned(),
        }
    }
}

/// A number that looks random and is the same every time.
fn mixed(n: u64) -> u64 {
    let n = (n ^ (n >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    let n = (n ^ (n >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    n ^ (n >> 31)
}

fn person(n: u64) -> String {
    format!("U{n:08}")
}

impl Spec {
    /// Line `n` of a channel's day, of `all` lines there. Every tenth begins a thread, which the
    /// two after it answer.
    fn message(&self, (channel, day): (u64, u64), n: u64, all: u64) -> Value {
        let seed = mixed(channel << 40 | day << 20 | n);
        let step = DAY as u64 / (all + 1);
        let ts = |n: u64| {
            let at = self.since + day as i64 * DAY + (n * step) as i64;
            format!("{at}.{:06}", mixed(channel ^ n) % 1_000_000)
        };
        let count = 4 + seed % 20;
        let words = (0..count).map(|k| WORDS[(mixed(seed + k) % 16) as usize]);
        let mut text = words.collect::<Vec<_>>().join(" ");
        match seed % 12 {
            0 => text = format!("<@{}> *{text}*", person(seed / 7 % self.people)),
            1 => text = format!("{text} <https://harbour.example/{n}|here> &amp; there"),
            _ => {}
        }
        let mut message = json!({ "client_msg_id": format!("{seed:032x}"), "type": "message",
            "user": person(seed / 13 % self.people), "text": text, "ts": ts(n), "team": "T0LARGE" });
        match n % 10 {
            0 if n + 2 < all => {
                message["thread_ts"] = json!(ts(n));
                message["reply_count"] = json!(2);
            }
            1 | 2 if n - n % 10 + 2 < all => message["thread_ts"] = json!(ts(n - n % 10)),
            _ => {}
        }
        if seed.is_multiple_of(9) {
            message["reactions"] =
                json!([{ "name": "tada", "users": [person(seed % self.people)], "count": 1 }]);
        }
        if self.files_every > 0 && n % self.files_every == 5 {
            let id = format!("F{channel:04}{day:05}{n:05}");
            message["files"] = json!([{ "id": id, "name": "notes.txt", "size": 400, "mode": "hosted",
                "url_private": format!("{}/files-pri/{id}/notes.txt?t=xoxe-made-up", self.at) }]);
        }
        message
    }

    pub fn write<W: Write>(&self, into: W) -> io::Result<W> {
        let mut zip = Writer::new(into);
        let mut add = |name: &str, list: Vec<Value>| {
            zip.add(&Raw::deflated(
                name,
                Value::Array(list).to_string().as_bytes(),
            ))
        };
        let people = (0..self.people).map(|n| {
            json!({ "id": person(n), "team_id": "T0LARGE", "name": format!("person{n}"), "is_bot": false,
                "profile": { "real_name": format!("Person {n}"), "email": format!("p{n}@large.example") } })
        });
        add("users.json", people.collect())?;
        let channels = (0..self.channels).map(|c| {
            json!({ "id": format!("C{c:08}"), "name": format!("channel-{c}"), "created": self.since - 10,
                "is_archived": c % 8 == 7, "is_general": c == 0, "members": [], "topic": { "value": "about boats" } })
        });
        add("channels.json", channels.collect())?;
        let slots = self.channels * self.days;
        for channel in 0..self.channels {
            for day in 0..self.days {
                let slot = channel * self.days + day;
                let all = self.messages / slots + u64::from(slot < self.messages % slots);
                if all > 0 {
                    let date = date(self.since / DAY + day as i64);
                    let list = (0..all).map(|n| self.message((channel, day), n, all));
                    add(&format!("channel-{channel}/{date}.json"), list.collect())?;
                }
            }
        }
        zip.finish()
    }
}

/// `2024-02-29` from the days since 1970.
fn date(days: i64) -> String {
    let z = days + 719_468;
    let (era, day) = (z.div_euclid(146_097), z.rem_euclid(146_097));
    let year = (day - day / 1460 + day / 36_524 - day / 146_096) / 365;
    let day = day - (365 * year + year / 4 - year / 100);
    let part = (5 * day + 2) / 153;
    let month = if part < 10 { part + 3 } else { part - 9 };
    let year = year + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{:02}", day - (153 * part + 2) / 5 + 1)
}

#[cfg(test)]
mod tests {
    use super::date;

    #[test]
    fn days_have_their_names() {
        assert_eq!(
            (date(0).as_str(), date(19_782).as_str()),
            ("1970-01-01", "2024-02-29")
        );
    }
}
