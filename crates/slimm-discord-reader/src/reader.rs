// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One bot: its token, its limits and its line to Discord.

use std::fmt;
use std::sync::{Arc, Weak};
use std::time::{Duration, Instant};

use futures_util::future::BoxFuture;
use serde_json::Value;
use tokio::sync::{broadcast, oneshot};

use crate::consent::{Agreement, Consents, Offer};
use crate::error::ReadError;
use crate::fair::Lane;
use crate::files::Files;
use crate::http::Http;
use crate::moving::Move;
use crate::source::{Event, Source};
use crate::{command, gateway};

/// Requests that belong to no move, and that everything else waits for.
pub(crate) const FIRST: Lane = Lane {
    moving: 0,
    weight: u64::MAX,
};

#[derive(Clone)]
pub struct Token(String);

impl Token {
    pub fn new(token: &str) -> Self {
        let token = token.trim();
        Self(
            token
                .strip_prefix("Bot ")
                .unwrap_or(token)
                .trim()
                .to_owned(),
        )
    }

    pub(crate) fn header(&self) -> String {
        format!("Bot {}", self.0)
    }

    pub(crate) fn bare(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for Token {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Token(..)")
    }
}

#[derive(Debug, Clone)]
pub struct Config {
    pub api: String,
    /// Where pictures live.
    pub cdn: String,
    /// Every place an attachment's address may point to.
    pub file_origins: Vec<String>,
    /// Discord allows fifty a second per bot; a few stay free for the link.
    pub per_second: u32,
    /// Look at this server only: everything about another one is dropped unread.
    pub only_guild: Option<u64>,
    /// The token has to be of this application's bot; nothing of another one is touched.
    pub application: Option<u64>,
    /// Refuse a bot that may not read what messages say.
    pub needs_content: bool,
    /// Without a word over the live line for this long it counts as cut: `/move stop` would not
    /// be heard. Discord answers a heartbeat every 41 seconds.
    pub silent_after: Duration,
    /// Signing in is given up after this long, so that whoever asked for it gets an answer.
    pub sign_in_within: Duration,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            api: "https://discord.com/api/v10".to_owned(),
            cdn: "https://cdn.discordapp.com".to_owned(),
            file_origins: ["https://cdn.discordapp.com", "https://media.discordapp.net"]
                .map(str::to_owned)
                .to_vec(),
            per_second: 45,
            only_guild: None,
            application: None,
            needs_content: false,
            silent_after: Duration::from_secs(5 * 60),
            sign_in_within: Duration::from_secs(25),
        }
    }
}

/// The bot itself, and the two switches in the developer portal a copy needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Bot {
    pub id: u64,
    pub application: u64,
    pub name: String,
    pub reads_members: bool,
    pub reads_content: bool,
}

/// Message Content Intent, for a verified bot and for one in few servers.
const READS_CONTENT: u64 = 1 << 18 | 1 << 19;

/// Writes down that the owner of a server stopped its move, given its id and whether an agreement
/// is known here. Says whether one was written down; `None` when it could not be ended for good.
pub type OnStop = Box<dyn Fn(u64, bool) -> BoxFuture<'static, Option<bool>> + Send + Sync>;

pub struct Reader {
    pub(crate) http: Http,
    pub(crate) files: Files,
    pub(crate) config: Config,
    pub(crate) consents: Consents,
    pub(crate) on_stop: OnStop,
    pub(crate) events: broadcast::Sender<Arc<Event>>,
    bot: Bot,
    heard: std::sync::Mutex<Instant>,
    gateway: std::sync::Mutex<Option<tokio::task::JoinHandle<()>>>,
}

pub(crate) fn id_of(value: &Value) -> Option<u64> {
    value.as_str()?.parse().ok()
}

impl Reader {
    /// For whoever writes no agreement down.
    pub async fn connect(token: Token, config: Config) -> Result<Arc<Self>, ReadError> {
        let on_stop: OnStop = Box::new(|_, was_known| Box::pin(async move { Some(was_known) }));
        Self::connect_with(token, config, on_stop).await
    }

    /// Signs the bot in, offers its `/move` command and starts listening.
    pub async fn connect_with(
        token: Token,
        config: Config,
        on_stop: OnStop,
    ) -> Result<Arc<Self>, ReadError> {
        let http = Http::new(token, &config)?;
        let me = http.get(FIRST, "/users/@me").await?;
        let about = http.get(FIRST, "/applications/@me").await?;
        let flags = about["flags"].as_u64().unwrap_or(0);
        let broken = || ReadError::Unavailable("the bot has no id".to_owned());
        let bot = Bot {
            id: id_of(&me["id"]).ok_or_else(broken)?,
            application: id_of(&about["id"]).ok_or_else(broken)?,
            name: me["username"].as_str().unwrap_or("bot").to_owned(),
            reads_members: flags & (1 << 14 | 1 << 15) != 0,
            reads_content: flags & READS_CONTENT != 0,
        };
        if config
            .application
            .is_some_and(|wanted| wanted != bot.application)
        {
            return Err(ReadError::OtherBot);
        }
        if config.needs_content && !bot.reads_content {
            return Err(ReadError::NoContent);
        }
        let reader = Arc::new(Self {
            files: Files::new(&config.file_origins)?,
            http,
            consents: Consents::default(),
            on_stop,
            events: broadcast::channel(4096).0,
            bot,
            config,
            heard: std::sync::Mutex::new(Instant::now()),
            gateway: std::sync::Mutex::new(None),
        });
        command::register(&reader).await?;
        let task = tokio::spawn(gateway::listen(Arc::downgrade(&reader)));
        *reader
            .gateway
            .lock()
            .expect("nothing panics under this lock") = Some(task);
        Ok(reader)
    }

    pub fn bot(&self) -> &Bot {
        &self.bot
    }

    /// Something came over the live line just now.
    pub(crate) fn heard(&self) {
        *self.heard.lock().expect("nothing panics under this lock") = Instant::now();
    }

    pub(crate) fn is_silent(&self) -> bool {
        let heard = self.heard.lock().expect("nothing panics under this lock");
        heard.elapsed() > self.config.silent_after
    }

    /// Takes back every offer; an owner who agreed already has agreed.
    pub fn withdraw(&self) {
        self.consents.withdraw();
    }

    /// Waits for a server's owner to answer `offer`; dropping the receiver takes it back.
    pub fn offer(&self, offer: Offer) -> oneshot::Receiver<Agreement> {
        self.consents.offer(offer)
    }

    /// Goes on under an agreement given earlier, after asking Discord who owns the server now.
    pub async fn open(
        self: &Arc<Self>,
        agreement: &Agreement,
    ) -> Result<Arc<dyn Source>, ReadError> {
        if self
            .config
            .only_guild
            .is_some_and(|only| only != agreement.guild)
        {
            return Err(ReadError::Forbidden);
        }
        let end = self.consents.hold(agreement);
        let moving = Arc::new(Move::new(self.clone(), agreement, end));
        moving.confirm().await?;
        Ok(moving)
    }

    /// The server as it is now; reads no channel.
    pub(crate) async fn owner_now(&self, guild: u64) -> Result<(u64, Value), ReadError> {
        let value = self.http.get(FIRST, &format!("/guilds/{guild}")).await?;
        let owner = id_of(&value["owner_id"]);
        Ok((owner.ok_or(ReadError::NotFound)?, value))
    }

    /// Whether Discord sends the text of messages, which can be switched off at any time.
    pub async fn reads_content_now(&self) -> Result<bool, ReadError> {
        let about = self.http.get(FIRST, "/applications/@me").await?;
        let flags = about["flags"].as_u64();
        let flags =
            flags.ok_or_else(|| ReadError::Unavailable("the bot has no flags".to_owned()))?;
        Ok(flags & READS_CONTENT != 0)
    }

    pub(crate) fn upgrade(weak: &Weak<Self>) -> Option<Arc<Self>> {
        weak.upgrade()
    }
}

impl Drop for Reader {
    fn drop(&mut self) {
        if let Some(task) = self.gateway.lock().ok().and_then(|mut task| task.take()) {
            task.abort();
        }
    }
}
