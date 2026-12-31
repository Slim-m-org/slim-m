// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What people here ask of the host about a sync with its bot: the page on which the owner of the
//! Discord server agrees, a rest, and the end.

use std::time::{Duration, Instant};

use serde_json::json;

use super::hosted::{MARK, asks};
use super::{Links, Refusal, STILL_HELD, Status, open_link, start};
use crate::host_line::{HostLine, Page, Refused, State, Sync, SyncAsk};
use crate::ids::UserId;
use crate::sleep::work;
use crate::state::AppState;
use crate::store::discord_link::{Link, LinkState, Mode, NewLink};
use crate::store::now_ms;

/// Whoever looks at the page asks again and again; the host is asked no more often than this.
const ASKED_LATELY: Duration = Duration::from_secs(5);
const LOOK_SOON: Duration = Duration::from_secs(2);
/// For a page of which the host does not say how long it opens.
const PAGE_LASTS_MS: i64 = 10 * 60 * 1000;

/// The page that is out, and when the host last spoke of it.
#[derive(Debug, Clone)]
pub(super) struct Asked {
    at: Instant,
    page: Option<SyncAsk>,
    /// What became of the way to Discord, when it did not work out.
    problem: Option<&'static str>,
}

/// What the trip to Discord came to, for people.
fn why_no_trip(said: &str) -> Option<&'static str> {
    Some(match said {
        "ok" => return None,
        "needs_owner" => "whoever was at Discord does not own that server",
        "turned_back" => "whoever was at Discord did not let the bot in",
        "no_rights" => "the bot was let in with too few rights",
        "no_server" => "the bot was let into another server",
        "taken" => "another Space already syncs with that server",
        "too_late" => "the link had run out",
        _ => "Discord did not answer",
    })
}

impl Links {
    /// How this server and whoever hosts it speak, where a sync with their bot is possible.
    pub(crate) fn line_of_host(&self) -> Option<&HostLine> {
        self.host().map(|host| &host.line)
    }

    fn line(&self) -> Result<&HostLine, Refusal> {
        let line = self.line_of_host();
        line.ok_or(Refusal::Conflict("nobody hosts this Space with a bot"))
    }

    /// Has the host make the page for the owner of the Discord server, or another one.
    pub async fn ask_hosted(&self, state: &AppState, by: UserId) -> Result<Status, Refusal> {
        let store = &state.store;
        let profile = store.user_profile(by).await?;
        let name = profile.map(|it| it.display_name).unwrap_or_default();
        let last = store.latest_discord_link().await?;
        let open = last.filter(|link| link.state != LinkState::Ended);
        if open
            .as_ref()
            .is_some_and(|link| link.state != LinkState::Waiting)
        {
            return Err(Refusal::Conflict("there is a link already"));
        }
        if open.is_none() && store.held_discord_deletes().await? != (0, 0) {
            return Err(STILL_HELD);
        }
        let copied = start::copied_guild(store).await;
        let copied = copied.map_err(|refusal| match refusal {
            Refusal::Conflict(_) => Refusal::Host(Refused::Because("not_now")),
            other => other,
        })?;
        let (page, bot) = self.page_for(by, &name, copied).await?;
        if open.is_none() {
            let new = NewLink {
                by,
                token: MARK,
                bot: (0, &bot),
                space: self.0.address.as_deref().unwrap_or_default(),
                only_guild: Some(copied),
                mode: Mode::Replies,
                is_hosted: true,
            };
            let made = store.create_discord_link(&new).await?;
            made.ok_or(Refusal::Conflict("there is a link already"))?;
        }
        self.has_asked(Asked {
            at: Instant::now(),
            page: Some(page),
            problem: None,
        });
        self.keep_looking(state);
        self.shown(state).await
    }

    async fn page_for(
        &self,
        by: UserId,
        name: &str,
        copied: i64,
    ) -> Result<(SyncAsk, String), Refusal> {
        let line = self.line()?;
        let said = line.ask::<State>("sync", by, asks("ask", copied, name));
        let said = match said.await {
            Ok(said) => said,
            // The bot is not there, and only its owner can let it in.
            Err(Refused::Because("needs_owner")) => State::default(),
            Err(refused) => return Err(refused.into()),
        };
        let bot = said.bot.map(|bot| bot.name).unwrap_or_default();
        if let Some(page) = said.sync.and_then(|sync| sync.ask) {
            return Ok((page, bot));
        }
        let more = json!({ "for": "sync", "guild": copied.to_string(), "name": name });
        let page: Page = line.ask("trip", by, more).await?;
        let lasts = page.seconds.map_or(PAGE_LASTS_MS, |seconds| seconds * 1000);
        let page = SyncAsk {
            url: page.url,
            until: now_ms() + lasts,
        };
        Ok((page, bot))
    }

    fn has_asked(&self, asked: Asked) {
        if let Some(host) = self.host() {
            *host.asked.lock().expect("nothing panics under this lock") = Some(asked);
        }
    }

    /// The page that is out now, and what went wrong with it.
    pub(super) async fn asked(
        &self,
        state: &AppState,
        link: &Link,
    ) -> (Option<SyncAsk>, Option<&'static str>) {
        let Some(host) = self.host().filter(|_| link.state == LinkState::Waiting) else {
            return (None, None);
        };
        let known = host
            .asked
            .lock()
            .expect("nothing panics under this lock")
            .clone();
        let is_new = |asked: &Asked| asked.at.elapsed() < ASKED_LATELY;
        if known.as_ref().is_none_or(|asked| !is_new(asked))
            && let Some(said) = self.said_of(state, &host.line).await
        {
            let trip = said.trip.filter(|trip| trip.purpose == "sync");
            let problem = trip.and_then(|trip| why_no_trip(&trip.said));
            let refused = "the owner of the Discord server said no";
            let was_refused = |sync: &Sync| sync.state == "refused";
            let is_refused = said.sync.as_ref().is_some_and(was_refused);
            let page = said.sync.and_then(|sync| sync.ask);
            // The page of a trip is in no answer after the first.
            let last = known.as_ref().and_then(|asked| asked.page.clone());
            let page = page.or(last).filter(|_| !is_refused);
            self.has_asked(Asked {
                at: Instant::now(),
                page,
                problem: if is_refused { Some(refused) } else { problem },
            });
        }
        let known = host.asked.lock().expect("nothing panics under this lock");
        let page = known.as_ref().and_then(|asked| asked.page.clone());
        let page = page.filter(|page| page.until > now_ms());
        (page, known.as_ref().and_then(|asked| asked.problem))
    }

    async fn said_of(&self, state: &AppState, line: &HostLine) -> Option<State> {
        let owner = crate::http::space_owner::settled_owner(state)
            .await
            .ok()
            .flatten()?;
        line.ask("state", owner, json!({})).await.ok()
    }

    /// Begins to carry, or goes on, for somebody in the app.
    pub async fn start_as(&self, state: &AppState, by: UserId) -> Result<Status, Refusal> {
        let link = open_link(state).await?;
        if !link.is_hosted {
            return self.start(state).await;
        }
        if link.state == LinkState::Waiting {
            return Err(Refusal::Conflict(
                "the owner of the Discord server has not agreed yet",
            ));
        }
        let copied = link.only_guild.unwrap_or_default();
        let asked = self
            .line()?
            .ask::<State>("sync", by, asks("go_on", copied, ""));
        asked.await?;
        // From here on it does not rest because of anybody here.
        let store = &state.store;
        store
            .set_discord_link_state(link.id, LinkState::Ready, None)
            .await?;
        self.wishes(true);
        self.look(state).await?;
        self.look_soon(state);
        self.shown(state).await
    }

    fn wishes(&self, goes_on: bool) {
        if let Some(host) = self.host() {
            let at = goes_on.then(Instant::now);
            *host.goes_on.lock().expect("nothing panics under this lock") = at;
        }
    }

    /// Until the gate has heard that it goes on, or for a minute. After that it is looked at less often.
    fn look_soon(&self, state: &AppState) {
        let (links, state) = (self.clone(), state.clone());
        work::spawn("discord_link_goes_on", async move {
            for _ in 0..30 {
                let link = state.store.latest_discord_link().await;
                let waits = |link: &Link| link.is_hosted && link.state == LinkState::Ready;
                if !link.ok().flatten().is_some_and(|link| waits(&link)) {
                    return;
                }
                tokio::time::sleep(LOOK_SOON).await;
                if let Err(refusal) = links.look(&state).await {
                    tracing::debug!(?refusal, "the gate did not say whether it goes on");
                }
            }
            links.keep_looking(&state);
        });
    }

    /// Holds it at once, whatever the host answers.
    pub async fn pause_as(&self, state: &AppState) -> Result<Status, Refusal> {
        let link = open_link(state).await?;
        if !link.is_hosted || link.state != LinkState::Running {
            return self.pause(state).await;
        }
        self.wishes(false);
        self.rest(state, &link, None).await?;
        self.tell_host(state, &link, "pause").await;
        self.shown(state).await
    }

    pub(super) async fn tell_host(&self, state: &AppState, link: &Link, act: &str) -> bool {
        let owner = crate::http::space_owner::settled_owner(state)
            .await
            .ok()
            .flatten();
        let (Ok(line), Some(owner)) = (self.line(), owner) else {
            return true;
        };
        let copied = link.only_guild.unwrap_or_default();
        match line
            .ask::<State>("sync", owner, asks(act, copied, ""))
            .await
        {
            // What the host does not know it has nothing to do about.
            Ok(_) | Err(Refused::Because(_)) => true,
            Err(refused) => {
                tracing::warn!(
                    ?refused,
                    act,
                    "the host does not know this about the sync yet"
                );
                false
            }
        }
    }

    /// The host hears that a sync ended here, now or once it answers again.
    pub(super) async fn tell_the_end(&self, state: &AppState, link: &Link) -> bool {
        let act = match link.agreed_at {
            Some(_) => "end",
            None => "drop",
        };
        if !self.tell_host(state, link, act).await {
            return false;
        }
        let told = state.store.owes_host_the_end(link.id, false).await;
        if let Err(err) = &told {
            tracing::error!(error = %err, "it could not be written down that the host knows");
        }
        told.is_ok()
    }
}
