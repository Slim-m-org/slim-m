// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What people wrote.

use crate::seed::mix;
use crate::world::World;

const WORDS: [&str; 48] = [
    "bridge", "server", "lantern", "coffee", "update", "please", "restart", "weekend", "kernel",
    "window", "maybe", "really", "thanks", "picture", "music", "tomorrow", "nobody", "driver",
    "monitor", "keyboard", "again", "broken", "works", "today", "raid", "queue", "patch", "ladder",
    "castle", "river", "somebody", "launch", "settings", "color", "purple", "train", "ticket",
    "garden", "message", "voice", "stream", "potato", "engine", "forest", "winter", "summer",
    "deploy", "rollback",
];

pub fn word(roll: u64) -> &'static str {
    WORDS[(roll % WORDS.len() as u64) as usize]
}

fn words(roll: u64, count: u64) -> String {
    let mut out = String::with_capacity(count as usize * 7);
    for n in 0..count {
        if n > 0 {
            out.push(' ');
        }
        out.push_str(word(mix(&[roll, n])));
    }
    out
}

/// Lines nobody plans for; `{user}`, `{role}`, `{channel}` and `{emoji}` are real ids.
const ODD: [&str; 22] = [
    "hey <@{user}> look at this",
    "old style mention <@!{user}>",
    "<@&{role}> please check <#{channel}>",
    "nice <:party_{n}:{emoji}> <a:spin_{n}:{emoji}>",
    "that was <t:1600000000:R>, see you <t:1700000000:F> or <t:1700000000>",
    "@everyone read the rules",
    "use </ban user:{user}> for that",
    "**bold** __under__ *it* ~~gone~~ ||secret|| `code`",
    "```rust\nfn main() { println!(\"<@{user}> stays code\"); }\n```",
    "> quoted\n> twice\nanswer",
    ">>> quoted to the end\nand on",
    "# Big\n## Middle\n### Small\n-# tiny",
    "[named link](https://example.com/a_(b)) and <https://example.com/no-preview>",
    "\u{202e}gnitirw sdrawkcab",
    "zero\u{200b}width\u{200b}joined 👩\u{200d}👩\u{200d}👧\u{200d}👦",
    "日本語のメッセージです。検索できますか",
    "مرحبا بالعالم",
    "Z͑ͫ̓ͪ̂ͫ̽͏̴̙̤̞͉͚̯̞̠͍A̴̵̜̰͔ͫ͗͢L̠ͨͧͩ͘G̴̻͈͍͔̹̑͗̎̅͛́Ǫ̵̹̻̝̳͂̌̌͘!",
    "   leading and trailing   ",
    "<@1> <#2> <@&3> <:gone:4>",
    "https://discord.com/channels/{guild}/{channel}/{message}",
    "NUL\u{1}and other \u{7f} control characters",
];

/// The text of one message.
pub fn content(world: &World, channel: u64, n: u64, id: u64) -> String {
    let roll = mix(&[world.spec.seed, 30, channel, n]);
    match roll % 100 {
        0..=13 => odd(world, channel, roll >> 8, id),
        14 => words(roll, 300 + roll % 200).chars().take(4000).collect(),
        15..=24 => words(roll, 25 + roll % 60),
        25..=29 => "👍".repeat((roll >> 8) as usize % 5 + 1),
        _ => words(roll, 2 + (roll >> 8) % 14),
    }
}

fn odd(world: &World, channel: u64, roll: u64, id: u64) -> String {
    let pick = |list: &[u64], at: u64| list[(at % list.len() as u64) as usize].to_string();
    let user = world.people.id((roll >> 5) % world.people.count);
    ODD[(roll % ODD.len() as u64) as usize]
        .replace("{user}", &user.to_string())
        .replace("{role}", &pick(&world.roles, roll >> 7))
        .replace("{emoji}", &pick(&world.emoji, roll >> 9))
        .replace("{channel}", &channel.to_string())
        .replace("{guild}", &world.guild.to_string())
        .replace("{message}", &id.to_string())
        .replace("{n}", &((roll >> 9) % world.emoji.len() as u64).to_string())
}
