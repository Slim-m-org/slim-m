// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The made-up Discord as a program, for speed runs against a real server process.
//!
//! `slimm-fake-discord [name=value ...]` with `port`, `messages`, `people`, `seed`,
//! `biggest` (a part of one), `speed` (0 turns the limits off), `files` (0 or 1),
//! `threads_every`, `more` (channels) and `link_seconds`. `/_agree?code=` plays the owner,
//! `/_go_on` changes messages all over the server, `/_answer_nothing` empties single pages,
//! `signin=<port>` serves only the sign-in page; `/_now` shows everything without limits, for `against_discord.py`.

use std::collections::HashMap;

use slimm_fake_discord::rest::{TOKEN, serve_on};
use slimm_fake_discord::{Limits, Spec, World};

#[tokio::main]
async fn main() -> std::io::Result<()> {
    let given: HashMap<String, f64> = std::env::args()
        .skip(1)
        .filter_map(|arg| {
            let (name, value) = arg.split_once('=')?;
            Some((name.to_owned(), value.parse().ok()?))
        })
        .collect();
    let of = |name: &str, or: f64| given.get(name).copied().unwrap_or(or);
    if let Some(port) = given.get("signin") {
        let (at, _signin) = slimm_fake_discord::signin::serve(*port as u16).await?;
        println!("{at}");
        return std::future::pending().await;
    }
    let spec = Spec {
        seed: of("seed", 1.0) as u64,
        messages: of("messages", 100_000.0) as u64,
        people: of("people", 2_000.0) as u64,
        biggest: of("biggest", 0.28),
        threads_every: of("threads_every", 500.0) as u64,
        files: of("files", 1.0) > 0.0,
        more: of("more", 0.0) as u64,
    };
    let speed = of("speed", 1.0);
    let limits = Limits {
        speed: speed.max(0.001),
        off: speed == 0.0,
        ..Limits::default()
    };
    let world = World::new(spec);
    let total: usize = world
        .channels
        .iter()
        .map(|chan| world.ids(chan).count())
        .sum();
    let guild = world.guild;
    let threads = world.threads().count();
    let life = of("link_seconds", 86_400.0) as u64;
    let (base, _fake) = serve_on(world, limits, life, of("port", 0.0) as u16).await?;
    let about = format!(
        r#"{{"base":"{base}","guild":"{guild}","token":"{TOKEN}","messages":{total},"threads":{threads}}}"#
    );
    println!("{about}");
    std::future::pending().await
}
