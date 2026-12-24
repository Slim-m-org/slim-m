// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The opening events: who the bot is, and the server it is in.

use serde_json::json;
use slimm_discord::user::OwnUser;

use super::session::Session;

const INTENTS_ALLOWED: u64 = (1 << 13) | (1 << 15) | (1 << 19);

pub(super) async fn open(session: &mut Session, shard: [u32; 2]) -> anyhow::Result<()> {
    let view = session.view();
    let user = OwnUser::from(view.user_or_gone(view.bot()).await?);
    let guild = view.guild_id().await?;
    let guilds = match session.terms.has_guild {
        true => vec![json!({"id": guild, "unavailable": true})],
        false => Vec::new(),
    };
    let ready = json!({
        "v": 10,
        "application": {"id": user.user.id, "flags": INTENTS_ALLOWED},
        "user": user,
        "guilds": guilds,
        "session_id": session.terms.id,
        "session_type": "normal",
        "resume_gateway_url": session.terms.origin.socket(),
        "shard": shard,
        "user_settings": {},
        "relationships": [],
        "private_channels": [],
        "presences": [],
        "guild_join_requests": [],
        "geo_ordered_rtc_regions": [],
        "_trace": [],
    });
    session.tell("READY", ready, false)?;
    tell_server(session, Some(false)).await
}

/// The server as it is now, with all that the bot sees of it.
pub(super) async fn tell_server(
    session: &mut Session,
    unavailable: Option<bool>,
) -> anyhow::Result<()> {
    let view = session.view();
    let (channels, threads) = session.places(&view, true).await?;
    session.translator.remember(&channels, &threads);
    let seen = (&*channels, &*threads);
    let mut opening = view.guild_create(session.terms.large, seen).await?;
    opening.unavailable = unavailable;
    if session.terms.intents & slimm_discord::gateway::intent::GUILD_PRESENCES != 0 {
        let ids = opening
            .members
            .iter()
            .filter_map(|m| m.user.as_ref())
            .map(|user| user.id);
        opening.presences = view.presences(ids.collect()).await?;
    }
    session.tell("GUILD_CREATE", serde_json::to_value(opening)?, false)
}
