// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The people of the server, to read.

use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::member::Member;

use super::caller::{Ask, At, Caller};
use super::{kicks, member_edit};
use crate::discord::Discord;
use crate::discord::fault::{Answer, OrUnknown};
use crate::ids::UserId;
use crate::ratelimit::Class;

const PAGE_MAX: usize = 1000;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/guilds/{guild}/members", get(list))
        .route("/guilds/{guild}/members/search", get(search))
        .route(
            "/guilds/{guild}/members/{user}",
            get(one).patch(member_edit::edit).delete(kicks::kick),
        )
}

#[derive(Deserialize)]
struct Page {
    limit: Option<usize>,
    after: Option<Snowflake>,
    #[serde(default)]
    query: String,
}

impl Page {
    fn limit(&self) -> Answer<usize> {
        match self.limit.unwrap_or(1) {
            limit @ 1..=PAGE_MAX => Ok(limit),
            _ => {
                let said = "int value should be between 1 and 1000.";
                Err(FieldErrors::one("limit", "NUMBER_TYPE_MAX", said).into())
            }
        }
    }
}

async fn list(
    caller: Caller,
    At(guild): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Vec<Member>>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    let after = match page.after.filter(|id| id.0 != 0) {
        // Libraries may page from an id nobody has.
        Some(id) => match caller.view.ids().find_user(id).await? {
            Some(user) => Some(user),
            None => Some(UserId(id.uuid_range().1)),
        },
        None => None,
    };
    Ok(Json(caller.view.members(after, page.limit()?).await?))
}

async fn search(
    caller: Caller,
    At(guild): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Vec<Member>>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    if page.query.is_empty() {
        let mut wrong = FieldErrors::default();
        wrong.required("query");
        return Err(wrong.into());
    }
    let limit = page.limit()?;
    Ok(Json(caller.view.members_named(&page.query, limit).await?))
}

async fn one(
    caller: Caller,
    At((guild, user)): At<(Snowflake, Snowflake)>,
) -> Answer<Json<Member>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    let found = caller.view.ids().find_user(user).await?;
    let found = found.or_unknown(error::UNKNOWN_USER)?;
    let member = caller.view.member(found).await?;
    member.map(Json).or_unknown(error::UNKNOWN_MEMBER)
}
