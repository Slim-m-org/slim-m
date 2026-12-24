// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Changing the server's settings.
//!
//! What has no counterpart here can only be "changed" to what it is already: a bot that sends
//! everything back passes, and one that wants something else is told which field cannot be.

use axum::body::Body;
use axum::extract::Request;
use axum::http::Method;
use axum::routing::patch;
use axum::{Json, Router};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};
use slimm_discord::channel::VOICE;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::guild::{Guild, SUPPRESS_JOINS};
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller, present};
use super::users::picture;
use crate::discord::Discord;
use crate::discord::channel_extras::plain_name;
use crate::discord::compose::read_pictures;
use crate::discord::fault::{Answer, Fault};
use crate::discord::native::Native;
use crate::ids::ChannelId;
use crate::permissions::Permissions;
use crate::ratelimit::Class;

const DESCRIPTION_MAX: usize = 280;
/// The waits Discord knows, in seconds.
const WAITS: [i64; 5] = [60, 300, 900, 1800, 3600];

pub(super) fn routes() -> Router<Discord> {
    Router::new().route("/guilds/{guild}", patch(edit))
}

/// Doubled options tell a field that says null from one that is not there.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Wanted {
    name: Option<String>,
    #[serde(deserialize_with = "present")]
    description: Option<Option<String>>,
    #[serde(deserialize_with = "present")]
    icon: Option<Option<String>>,
    #[serde(deserialize_with = "present")]
    banner: Option<Option<String>>,
    #[serde(deserialize_with = "present")]
    afk_channel_id: Option<Option<Snowflake>>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_number")]
    afk_timeout: Option<i64>,
    #[serde(deserialize_with = "present")]
    system_channel_id: Option<Option<Snowflake>>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_number")]
    system_channel_flags: Option<i64>,
    owner_id: Option<Snowflake>,
    #[serde(flatten)]
    rest: Map<String, Value>,
}

/// The fields of a server that are the same for good here.
const FIXED: &[&str] = &[
    "region",
    "verification_level",
    "default_message_notifications",
    "explicit_content_filter",
    "preferred_locale",
    "splash",
    "discovery_splash",
    "home_header",
    "features",
    "rules_channel_id",
    "safety_alerts_channel_id",
    "public_updates_channel_id",
    "premium_progress_bar_enabled",
];

/// The native AFK settings, which are only ever written whole.
#[derive(Deserialize, Serialize)]
struct Afk {
    timeout_minutes: i64,
    action: String,
    channel_id: Option<String>,
}

/// A picture to put up, or none any more.
enum Picture {
    New(Vec<u8>),
    Gone,
}

impl Wanted {
    fn check(&self, now: &Guild) -> Answer<()> {
        let mut wrong = FieldErrors::default();
        if let Some(name) = &self.name {
            let seen = if plain_name(name).is_empty() {
                ""
            } else {
                name
            };
            wrong.length("name", seen, 2, 100);
        }
        if let Some(Some(text)) = &self.description {
            wrong.length("description", text, 0, DESCRIPTION_MAX);
        }
        if self.afk_timeout.is_some_and(|wait| !WAITS.contains(&wait)) {
            let said = "Value must be one of {60, 300, 900, 1800, 3600}.";
            wrong.add("afk_timeout", "BASE_TYPE_CHOICES", said);
        }
        let now = serde_json::to_value(now).unwrap_or_default();
        for field in FIXED {
            let asked = self.rest.get(*field).filter(|asked| !asked.is_null());
            if asked.is_some_and(|asked| *asked != now[*field]) {
                wrong.add(field, "NOT_SUPPORTED", "This server has no such setting.");
            }
        }
        Ok(wrong.done()?)
    }
}

fn new_picture(field: &str, wanted: Option<&Option<String>>) -> Answer<Option<Picture>> {
    Ok(match wanted {
        None => None,
        Some(None) => Some(Picture::Gone),
        Some(Some(address)) => {
            Some(Picture::New(picture(address).ok_or_else(|| {
                FieldErrors::one(field, "IMAGE_INVALID", "Invalid image data")
            })?))
        }
    })
}

async fn edit(mut caller: Caller, At(id): At<Snowflake>, request: Request) -> Answer<Json<Guild>> {
    caller.guild(id).await?;
    let rights = caller
        .view
        .store()
        .base_permissions(caller.view.bot())
        .await?;
    if !rights.contains(Permissions::MANAGE_SERVER) {
        caller.charge(Class::Write)?;
        return Err(error::MISSING_PERMISSIONS.into());
    }
    let wanted: Wanted = read_pictures(request).await?;
    let now = caller.view.guild().await?;
    wanted.check(&now)?;
    if wanted.owner_id.is_some_and(|owner| owner != now.owner_id) {
        // There only the owner may, and a bot never is one here.
        return Err(error::MISSING_PERMISSIONS.into());
    }
    let icon = new_picture("icon", wanted.icon.as_ref())?;
    let banner = new_picture("banner", wanted.banner.as_ref())?;
    let settings = settings(&caller, &wanted, &now).await?;
    let afk = afk(&caller, &wanted).await?;

    // Paid for once and first: see "One path" in docs/discord-compat/design.md.
    let is_upload = [&icon, &banner]
        .into_iter()
        .any(|one| matches!(one, Some(Picture::New(_))));
    caller.charge(if is_upload {
        Class::Upload
    } else {
        Class::Write
    })?;
    caller.has_paid();
    let native = &caller.native;
    // The native route takes no empty change.
    if settings.as_object().is_some_and(|all| !all.is_empty()) {
        let path = "/space/settings";
        native.done(Method::PATCH, path, Some(&settings)).await?;
    }
    if let Some(afk) = afk {
        native.done(Method::PATCH, "/space/afk", Some(&afk)).await?;
    }
    for (path, picture) in [("/space/icon", icon), ("/space/banner", banner)] {
        put_up(native, path, picture).await?;
    }
    Ok(Json(caller.look_again().guild().await?))
}

async fn put_up(native: &Native, path: &str, picture: Option<Picture>) -> Answer<()> {
    match picture {
        None => {}
        Some(Picture::Gone) => {
            native.done(Method::DELETE, path, None::<&()>).await?;
        }
        Some(Picture::New(bytes)) => {
            let request = Request::post(path).body(Body::from(bytes));
            let request = request.map_err(|error| Fault::Broken(error.into()))?;
            native.raw(request).await?;
        }
    }
    Ok(())
}

/// The channel a setting names, which has to be one the bot sees.
async fn channel(caller: &Caller, wanted: Option<Snowflake>) -> Answer<Option<ChannelId>> {
    Ok(match wanted {
        Some(id) => Some(caller.channel(id).await?.id),
        None => None,
    })
}

/// The channel for system messages is where people are welcomed.
async fn settings(caller: &Caller, wanted: &Wanted, now: &Guild) -> Answer<Value> {
    let mut body = json!({});
    if let Some(name) = &wanted.name {
        body["name"] = json!(plain_name(name));
    }
    if let Some(text) = &wanted.description {
        body["description"] = json!(text.as_deref().unwrap_or_default());
    }
    let mut welcomes = None;
    if let Some(place) = wanted.system_channel_id {
        let place = channel(caller, place).await?;
        body["welcome_channel_id"] = json!(place.map_or(String::new(), |id| id.to_string()));
        if place.is_none() {
            welcomes = Some(false);
        }
    }
    let has_place = match wanted.system_channel_id {
        Some(place) => place.is_some(),
        None => now.system_channel_id.is_some(),
    };
    if let Some(flags) = wanted.system_channel_flags.filter(|_| has_place) {
        welcomes = Some(flags & SUPPRESS_JOINS == 0);
    }
    if let Some(welcomes) = welcomes {
        body["welcome_enabled"] = json!(welcomes);
    }
    Ok(body)
}

/// Moving whoever is silent to a channel is on while there is a channel and a wait.
async fn afk(caller: &Caller, wanted: &Wanted) -> Answer<Option<Afk>> {
    if wanted.afk_channel_id.is_none() && wanted.afk_timeout.is_none() {
        return Ok(None);
    }
    let mut afk: Afk = caller.native.lookup().get("/space/afk").await?;
    let moves = afk.action == "move";
    if let Some(place) = wanted.afk_channel_id {
        if let Some(place) = place {
            let place = caller.channel(place).await?;
            if caller.view.channel(&place).await?.kind != VOICE {
                return Err(FieldErrors::one(
                    "afk_channel_id",
                    "CHANNEL_INVALID",
                    "The channel is no voice channel.",
                )
                .into());
            }
            afk.channel_id = Some(place.id.to_string());
            afk.action = "move".to_owned();
            afk.timeout_minutes = match afk.timeout_minutes {
                0 => WAITS[1] / 60,
                kept => kept,
            };
        } else {
            afk.channel_id = None;
            // Somebody else may have asked for silent people to be put out of the call.
            if moves {
                afk.timeout_minutes = 0;
            }
        }
    }
    if let Some(wait) = wanted.afk_timeout
        && afk.channel_id.is_some()
    {
        afk.timeout_minutes = wait / 60;
    }
    Ok(Some(afk))
}
