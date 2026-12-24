// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who writes: people, bots and webhooks, with names nobody would choose for a test.

use serde_json::{Value, json};

use crate::seed::{iso, mix, snowflake};

const START: u64 = 1_440_000_000_000;
const ODD_NAMES: [&str; 14] = [
    "Zoë",
    "ᴛɪɴʏ ᴄᴀᴘs",
    "名前",
    "Ж̶у̶к̶",
    "a",
    "  spaced  out  ",
    "ＦＵＬＬ width",
    "\u{202e}backwards",
    "z\u{0301}\u{0302}\u{0303}algo",
    "عَرَبِيّ",
    "<script>alert(1)</script>",
    "@everyone",
    "\u{200b}\u{200b}",
    "name with a very long tail 1234567",
];
/// How many webhooks and bots a made-up server has.
pub const WEBHOOKS: u64 = 5;
pub const BOTS: u64 = 4;

#[derive(Clone, Copy)]
pub struct People {
    pub seed: u64,
    pub count: u64,
}

impl People {
    pub fn id(&self, n: u64) -> u64 {
        snowflake(START + n * 7_919_000, mix(&[self.seed, 1, n]))
    }

    pub fn webhook_id(&self, n: u64) -> u64 {
        snowflake(START + 1 + n * 86_400_000, mix(&[self.seed, 2, n]))
    }

    pub fn is_bot(&self, n: u64) -> bool {
        n > 0 && n <= BOTS
    }

    /// One in eleven wrote here and has left since; the owner and the bots stay.
    pub fn has_left(&self, n: u64) -> bool {
        n > BOTS && n % 11 == 7
    }

    /// Of those who left, some were banned.
    pub fn is_banned(&self, n: u64) -> bool {
        self.has_left(n) && n % 33 == 7
    }

    pub fn username(&self, n: u64) -> String {
        match n % 17 {
            3 => format!("dotted.name_{n}"),
            9 => format!("a_quite_long_user_name.{n:08}"),
            _ => format!("user{n}"),
        }
    }

    pub fn global_name(&self, n: u64) -> Option<String> {
        match n % 5 {
            0 => None,
            1 => Some(ODD_NAMES[(n / 5) as usize % ODD_NAMES.len()].to_owned()),
            _ => Some(format!("Person {n}")),
        }
    }

    pub fn nick(&self, n: u64) -> Option<String> {
        (n % 7 == 2).then(|| format!("Nick {n}"))
    }

    pub fn avatar(&self, n: u64) -> Option<String> {
        (!n.is_multiple_of(4)).then(|| format!("{:032x}", u128::from(mix(&[self.seed, 3, n]))))
    }

    pub fn user(&self, n: u64) -> Value {
        json!({
            "id": self.id(n).to_string(),
            "username": self.username(n),
            "discriminator": if self.is_bot(n) { format!("{:04}", 1000 + n) } else { "0".into() },
            "global_name": self.global_name(n),
            "avatar": self.avatar(n),
            "bot": self.is_bot(n),
            "public_flags": n % 3 * 64,
            "avatar_decoration_data": null,
            "primary_guild": null,
        })
    }

    pub fn member(&self, n: u64, roles: &[u64]) -> Value {
        let mut held: Vec<String> = Vec::new();
        for (at, role) in roles.iter().enumerate() {
            if mix(&[self.seed, 4, n, at as u64]).is_multiple_of(4) {
                held.push(role.to_string());
            }
        }
        json!({
            "user": self.user(n),
            "nick": self.nick(n),
            "avatar": null,
            "roles": held,
            "joined_at": iso(START + 100_000_000_000 + n * 60_000),
            "premium_since": if n % 40 == 5 { Some(iso(START + 200_000_000_000)) } else { None },
            "deaf": false,
            "mute": n % 200 == 9,
            "flags": 0,
            "pending": false,
            "communication_disabled_until": null,
        })
    }

    /// A webhook's author, under the name this one message was sent with.
    pub fn webhook_author(&self, n: u64, name: &str) -> Value {
        json!({
            "id": self.webhook_id(n).to_string(),
            "username": name,
            "discriminator": "0000",
            "avatar": self.avatar(n + name.len() as u64),
            "bot": true,
            "global_name": null,
        })
    }

    /// People write in very different amounts; squaring makes a few write most.
    pub fn author_of(&self, roll: u64) -> u64 {
        let unit = (roll % 1_000_000) as f64 / 1_000_000.0;
        ((unit * unit * self.count as f64) as u64).min(self.count - 1)
    }
}
