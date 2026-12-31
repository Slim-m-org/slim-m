// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How a move with the host's bot stands there. Only the host knows which server was chosen,
//! whether its bot is still in it, and how far messages and files are together.

use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use tokio::sync::Mutex;
use tokio::time::Instant;

use super::{Gate, Imports};
use crate::hidden_chars::name_from_elsewhere;

/// Many open pages together ask no more often than this.
const FRESH: Duration = Duration::from_secs(5);
/// Nobody waits longer for the page of a copy because the host does not answer.
const PATIENCE: Duration = Duration::from_secs(2);
/// For so long the last answer counts when no new one comes.
const KEPT: Duration = Duration::from_secs(60);
const LONGEST_NAME: usize = 100;
const LARGEST: usize = 16 * 1024;
const STATES: [&str; 6] = ["none", "chosen", "copying", "paused", "done", "stopped"];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostMove {
    /// none, chosen, copying, paused, done or stopped.
    pub state: String,
    pub server: Option<String>,
    /// Where the owner goes on; null where the app does it all itself.
    #[serde(default)]
    pub page: Option<String>,
    /// Of messages and files together, once a copy has begun.
    #[serde(default)]
    pub percent: Option<i64>,
    /// Why nothing moves, or why it ended early, as one of the words in schema/openapi.yaml.
    #[serde(default)]
    pub trouble: Option<String>,
    /// Once Discord has confirmed that the bot is out of the server.
    #[serde(default)]
    pub bot_left_at: Option<i64>,
    /// What the bot is called at Discord.
    #[serde(default)]
    pub bot_name: Option<String>,
}

#[derive(Deserialize)]
struct Bot {
    name: String,
}

#[derive(Deserialize)]
struct Answer {
    bot: Option<Bot>,
    r#move: Option<HostMove>,
}

impl HostMove {
    /// `None` for what this version cannot show.
    fn checked(mut self, bot: Option<Bot>) -> Option<Self> {
        let short = |text: String| name_from_elsewhere(&text, LONGEST_NAME);
        let is_page = self.page.as_deref().is_none_or(|page| {
            page.len() <= 500
                && reqwest::Url::parse(page)
                    .is_ok_and(|page| matches!(page.scheme(), "https" | "http"))
        });
        if !STATES.contains(&self.state.as_str()) || !is_page {
            return None;
        }
        let is_word = |word: &String| {
            word.len() <= 40 && word.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
        };
        self.server = self.server.map(short);
        self.trouble = self.trouble.filter(is_word);
        self.percent = self.percent.map(|percent| percent.clamp(0, 100));
        self.bot_name = bot.map(|bot| short(bot.name));
        Some(self)
    }
}

#[derive(Default)]
struct Kept {
    asked: Option<Instant>,
    answered: Option<Instant>,
    said: Option<HostMove>,
}

#[derive(Default)]
pub struct HostSays {
    kept: Mutex<Kept>,
    /// Something has changed here, so the last answer may be about before.
    is_old: AtomicBool,
    http: OnceLock<reqwest::Client>,
}

fn client() -> reqwest::Client {
    reqwest::Client::builder()
        .timeout(PATIENCE)
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .expect("an HTTP client with a timeout builds")
}

async fn ask(http: &reqwest::Client, gate: &Gate) -> anyhow::Result<Option<HostMove>> {
    let asked = http.get(format!("{}/hosted/move", gate.url));
    let asked = asked.header("authorization", format!("Bot {}", gate.key));
    let mut answer = asked.send().await?.error_for_status()?;
    let mut text = Vec::new();
    while let Some(part) = answer.chunk().await? {
        text.extend(part);
        anyhow::ensure!(text.len() <= LARGEST, "the answer is too long");
    }
    let said: Answer = serde_json::from_slice(&text)?;
    let of_the_gate = said.r#move.map(|mut it| {
        it.page = it.page.filter(|_| !gate.has_line);
        it
    });
    Ok(of_the_gate.and_then(|it| it.checked(said.bot)))
}

impl Imports {
    /// `None` when nobody hosts this Space, the host has nothing to show or does not answer.
    pub async fn host_move(&self) -> Option<HostMove> {
        let gate = self.0.gate.as_ref()?;
        let host = &self.0.host;
        let mut kept = host.kept.lock().await;
        let is_old = host.is_old.swap(false, Ordering::Relaxed);
        if is_old || kept.asked.is_none_or(|at| at.elapsed() >= FRESH) {
            match ask(host.http.get_or_init(client), gate).await {
                Ok(said) => (kept.said, kept.answered) = (said, Some(Instant::now())),
                Err(err) => {
                    tracing::debug!(error = %err, "the host does not say how a move stands");
                    if kept.answered.is_none_or(|at| at.elapsed() >= KEPT) {
                        kept.said = None;
                    }
                }
            }
            kept.asked = Some(Instant::now());
        }
        kept.said.clone()
    }

    /// The host learns from the question itself that this Space is awake and may have news.
    pub(in crate::discord::import) fn ask_host_again(&self) {
        if self.0.gate.is_none() {
            return;
        }
        self.0.host.is_old.store(true, Ordering::Relaxed);
        let imports = self.clone();
        crate::sleep::work::spawn("discord_import", async move {
            imports.host_move().await;
        });
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    fn read(change: impl FnOnce(&mut Value)) -> Option<HostMove> {
        let mut said =
            json!({ "state": "copying", "server": "Chess", "page": "https://host.example/move" });
        change(&mut said);
        let said: HostMove = serde_json::from_value(said).unwrap();
        let name = "Mover".to_owned();
        said.checked(Some(Bot { name }))
    }

    #[test]
    fn only_what_can_be_shown_is_passed_on() {
        let said = read(|_| ()).unwrap();
        assert_eq!(said.bot_name.as_deref(), Some("Mover"));
        assert_eq!((said.percent, said.trouble), (None, None));
        assert_eq!(read(|it| it["state"] = json!("flying")), None);
        assert_eq!(read(|it| it["page"] = json!("javascript:alert(1)")), None);
        let odd = read(|it| {
            it["percent"] = json!(900);
            it["trouble"] = json!("Bot <gone>");
            it["server"] = json!("x".repeat(900));
        });
        let odd = odd.unwrap();
        assert_eq!((odd.percent, odd.trouble), (Some(100), None));
        assert_eq!(odd.server.unwrap().len(), 100);
    }
}
