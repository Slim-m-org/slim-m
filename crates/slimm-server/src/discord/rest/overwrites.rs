// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is let in or kept out of a channel or category.
//!
//! On Discord a right that is both allowed and denied in one overwrite is allowed. Here the
//! two never overlap, so the allowed one is what is stored. A right slim-m has no name for
//! changes nothing, and one only slim-m knows stays as it was.

use std::collections::BTreeMap;

use axum::Router;
use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::put;
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::channel::{OVERWRITE_MEMBER, OVERWRITE_ROLE};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::permissions as wire;
use uuid::Uuid;

use super::caller::{At, Caller};
use super::spot::Spot;
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::Native;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::now_ms;

/// The most the native API takes at once.
const MOST: usize = 64;

/// How long a list a bot sends may be older than the news that somebody was let in.
const NEWS_TAKES_MS: i64 = 60_000;

pub(super) fn routes() -> Router<Discord> {
    Router::new().route(
        "/channels/{channel}/permissions/{overwrite}",
        put(set).delete(clear),
    )
}

/// One overwrite of a request. The rights may be missing, null, a number or a number in quotes.
#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Asked {
    id: Option<Snowflake>,
    #[serde(rename = "type")]
    kind: Option<Value>,
    allow: Option<Value>,
    deny: Option<Value>,
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
enum Whose {
    Role(Uuid),
    Member(Uuid),
}

impl Whose {
    fn named(self) -> (&'static str, Uuid) {
        match self {
            Self::Role(id) => ("role", id),
            Self::Member(id) => ("member", id),
        }
    }
}

/// slim-m's bits, never overlapping.
#[derive(Clone, Copy, Default, PartialEq, Eq, Debug)]
struct Bits {
    allow: i64,
    deny: i64,
}

type Rows = BTreeMap<Whose, Bits>;

impl Bits {
    fn asked(allow: u64, deny: u64, before: Bits) -> Self {
        let bar = !Permissions::ADMINISTRATOR.bits();
        let allow = wire::to_slim(allow, before.allow) & bar;
        Self {
            allow,
            deny: wire::to_slim(deny, before.deny) & bar & !allow,
        }
    }
}

fn rights(said: Option<&Value>, field: &str) -> Answer<u64> {
    match said {
        None | Some(Value::Null) => Ok(0),
        Some(said) => wire::parse(said).ok_or_else(|| {
            let said = "Value is not a number of permissions.";
            FieldErrors::one(field, "NUMBER_TYPE_COERCE", said).into()
        }),
    }
}

/// Whether the overwrite is a member's, when it says; older libraries write it as a word.
fn is_member(kind: Option<&Value>) -> Option<bool> {
    let kind = kind?;
    let word = kind.as_str();
    let number = kind.as_u64().or_else(|| word?.parse().ok());
    match (number, word) {
        (Some(n), _) if n == u64::from(OVERWRITE_MEMBER) => Some(true),
        (Some(n), _) if n == u64::from(OVERWRITE_ROLE) => Some(false),
        (_, Some("member")) => Some(true),
        (_, Some("role")) => Some(false),
        _ => None,
    }
}

async fn whose(caller: &Caller, id: Snowflake, kind: Option<&Value>) -> Answer<Whose> {
    let ids = caller.view.ids();
    let is_member = is_member(kind);
    if is_member != Some(true)
        && let Some(role) = ids.find_role(id).await?
        && caller.view.roles().await?.iter().any(|one| one.id == role)
    {
        return Ok(Whose::Role(role.0));
    }
    if is_member != Some(false)
        && let Some(user) = ids.find_user(id).await?
        && !caller.view.store().is_held(user).await?
    {
        return Ok(Whose::Member(user.0));
    }
    let missing = match is_member {
        Some(true) => error::UNKNOWN_USER,
        _ => error::UNKNOWN_ROLE,
    };
    Err(missing.into())
}

async fn is_stranger(caller: &Caller, id: Snowflake) -> anyhow::Result<bool> {
    let ids = caller.view.ids();
    if let Some(role) = ids.find_role(id).await? {
        return Ok(!caller.view.roles().await?.iter().any(|one| one.id == role));
    }
    Ok(match ids.find_user(id).await? {
        Some(user) => caller.view.user(user).await?.is_none(),
        None => true,
    })
}

/// What a bot may give itself in one place: a look inside and what everybody has. The rest it
/// holds by its roles, and natively nobody may turn that into something that outlasts them.
async fn own_limit(caller: &Caller) -> Answer<i64> {
    let roles = caller.view.roles().await?;
    let everyone = roles.iter().find(|role| role.is_everyone);
    let everyone = everyone.map_or(Permissions::NONE, |role| role.permissions);
    Ok(everyone.union(Permissions::VIEW_CHANNEL).bits())
}

/// What becomes of an overwrite on nobody this server knows.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Strangers {
    LeftOut,
    Refused,
}

async fn translate(
    caller: &Caller,
    asked: &[Asked],
    before: &Rows,
    strangers: Strangers,
) -> Answer<Rows> {
    if asked.len() > MOST {
        let said = format!("Must be {MOST} or fewer in length.");
        let wrong = FieldErrors::one("permission_overwrites", "BASE_TYPE_MAX_LENGTH", said);
        return Err(wrong.into());
    }
    let own_limit = own_limit(caller).await?;
    let mut rows = Rows::new();
    for (at, one) in asked.iter().enumerate() {
        let path = |field: &str| format!("permission_overwrites.{at}.{field}");
        let Some(id) = one.id else {
            let mut wrong = FieldErrors::default();
            wrong.required(&path("id"));
            return Err(wrong.into());
        };
        let allow = rights(one.allow.as_ref(), &path("allow"))?;
        let deny = rights(one.deny.as_ref(), &path("deny"))?;
        if strangers == Strangers::LeftOut && is_stranger(caller, id).await? {
            continue;
        }
        let whose = whose(caller, id, one.kind.as_ref()).await?;
        let old = before.get(&whose).copied().unwrap_or_default();
        let mut bits = Bits::asked(allow, deny, old);
        if whose == Whose::Member(caller.view.bot().0) {
            bits.allow &= own_limit | old.allow;
        }
        rows.insert(whose, bits);
    }
    Ok(rows)
}

/// The native body for the overwrites a new channel or category is made with.
///
/// Those on a number that is neither a role's nor a person's are left out, as there: bots keep
/// such numbers in their settings long after the role is gone. One that is the other of the two
/// than it says is still refused, for leaving it out could open the channel to somebody.
pub(super) async fn first(caller: &Caller, asked: &[Asked]) -> Answer<Vec<Value>> {
    let rows = translate(caller, asked, &Rows::new(), Strangers::LeftOut).await?;
    Ok(rows
        .into_iter()
        .map(|(who, bits)| entry(who, bits))
        .collect())
}

fn entry(who: Whose, bits: Bits) -> Value {
    let (kind, id) = who.named();
    json!({"kind": kind, "id": id, "allow": bits.allow, "deny": bits.deny})
}

#[derive(Deserialize)]
struct NativeRow {
    kind: String,
    id: Uuid,
    allow: i64,
    deny: i64,
}

async fn current(native: &Native, address: &str) -> Answer<Rows> {
    #[derive(Deserialize)]
    struct Body {
        overwrites: Vec<NativeRow>,
    }
    let body: Body = native
        .get(address)
        .await
        .or_unknown(error::UNKNOWN_CHANNEL)?;
    let read = |row: NativeRow| {
        let whose = match row.kind.as_str() {
            "role" => Whose::Role(row.id),
            _ => Whose::Member(row.id),
        };
        let bits = Bits {
            allow: row.allow,
            deny: row.deny,
        };
        (whose, bits)
    };
    Ok(crate::arrange::map_of(
        body.overwrites.into_iter().map(read),
    ))
}

/// Makes `asked` the whole list. Only what differs is written, so an overwrite the bot may not
/// touch does not stand in the way as long as it is sent back unchanged.
pub(super) async fn replace(
    caller: &Caller,
    native: &Native,
    spot: &Spot,
    asked: &[Asked],
) -> Answer<()> {
    let address = spot.overwrites();
    let mut before = current(native, &address).await?;
    let after = translate(caller, asked, &before, Strangers::Refused).await?;
    keep_unseen(caller, &mut before, &after).await?;
    let changes: Vec<Value> = changes(&before, &after);
    let free = caller.native.lookup();
    for some in changes.chunks(MOST) {
        let body = json!({"overwrites": some});
        let done = free.done(Method::PUT, &address, Some(&body)).await;
        done.or_unknown(error::UNKNOWN_CHANNEL)?;
    }
    Ok(())
}

/// Takes the rows out of `before` that this bot did not name and may not know of yet, which would
/// otherwise count as left out on purpose: those on people who wait or were only just let in.
async fn keep_unseen(caller: &Caller, before: &mut Rows, after: &Rows) -> Answer<()> {
    let member = |whose: &Whose| match whose {
        Whose::Member(id) => Some(UserId(*id)),
        Whose::Role(_) => None,
    };
    let people: Vec<UserId> = before.keys().filter_map(member).collect();
    let since = now_ms() - NEWS_TAKES_MS;
    let store = caller.view.store();
    let unseen = store.held_or_let_in_since(&people, since).await?;
    before.retain(|whose, _| {
        after.contains_key(whose) || !member(whose).is_some_and(|user| unseen.contains(&user))
    });
    Ok(())
}

fn changes(before: &Rows, after: &Rows) -> Vec<Value> {
    let gone = before.keys().filter(|who| !after.contains_key(who));
    let gone = gone.map(|who| {
        let mut entry = entry(*who, Bits::default());
        entry["remove"] = json!(true);
        entry
    });
    let new = after
        .iter()
        .filter(|(who, bits)| before.get(who) != Some(bits));
    gone.chain(new.map(|(who, bits)| entry(*who, *bits)))
        .collect()
}

type Place = (Snowflake, Snowflake);

async fn set(caller: Caller, At((channel, id)): At<Place>, request: Request) -> Answer<StatusCode> {
    caller.charge(Class::Write)?;
    let spot = Spot::at(&caller, channel).await?.with_overwrites()?;
    let asked: Asked = read_json(request).await?;
    let whose = whose(&caller, id, asked.kind.as_ref()).await?;
    let native = caller.native.lookup();
    let address = spot.overwrites();
    let before = current(&native, &address).await?;
    let asked = [Asked {
        id: Some(id),
        ..asked
    }];
    let after = translate(&caller, &asked, &before, Strangers::Refused).await?;
    write(&native, &address, &after[&whose], whose).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn write(native: &Native, address: &str, bits: &Bits, whose: Whose) -> Answer<()> {
    let body = json!({"overwrites": [entry(whose, *bits)]});
    let done = native.done(Method::PUT, address, Some(&body)).await;
    done.or_unknown(error::UNKNOWN_CHANNEL)
}

/// Deleting one that is not there is refused, as there.
async fn clear(caller: Caller, At((channel, id)): At<Place>) -> Answer<StatusCode> {
    caller.charge(Class::Write)?;
    let spot = Spot::at(&caller, channel).await?.with_overwrites()?;
    let native = caller.native.lookup();
    let address = spot.overwrites();
    let before = current(&native, &address).await?;
    let missing = || Fault::from(error::UNKNOWN_OVERWRITE);
    let whose = whose(&caller, id, None).await.map_err(|_| missing())?;
    if !before.contains_key(&whose) {
        return Err(missing());
    }
    let mut row = entry(whose, Bits::default());
    row["remove"] = json!(true);
    let body = json!({"overwrites": [row]});
    let done = native.done(Method::PUT, &address, Some(&body)).await;
    done.or_unknown(error::UNKNOWN_CHANNEL)?;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use super::*;

    const VIEW: i64 = Permissions::VIEW_CHANNEL.bits();
    const SEND: i64 = Permissions::SEND_MESSAGES.bits();
    const CANVAS: i64 = 1 << 13;

    #[test]
    fn what_is_allowed_and_denied_at_once_is_allowed() {
        let both = wire::VIEW_CHANNEL | wire::SEND_MESSAGES;
        let bits = Bits::asked(wire::VIEW_CHANNEL, both, Bits::default());
        assert_eq!((bits.allow, bits.deny), (VIEW, SEND));
    }

    #[test]
    fn an_administrator_is_never_made_by_an_overwrite() {
        let bits = Bits::asked(u64::MAX, 0, Bits::default());
        assert_eq!(bits.allow & Permissions::ADMINISTRATOR.bits(), 0);
        let bits = Bits::asked(0, u64::MAX, Bits::default());
        assert_eq!(bits.deny & Permissions::ADMINISTRATOR.bits(), 0);
    }

    #[test]
    fn a_right_only_slim_m_knows_stays_as_it_was() {
        let before = Bits {
            allow: 0,
            deny: CANVAS,
        };
        let bits = Bits::asked(0, wire::VIEW_CHANNEL, before);
        assert_eq!((bits.allow, bits.deny), (0, VIEW | CANVAS));
    }

    #[test]
    fn only_what_differs_is_written() {
        let who = |n: u128| Whose::Role(Uuid::from_u128(n));
        let view = Bits {
            allow: VIEW,
            deny: 0,
        };
        let before = Rows::from([(who(1), view), (who(2), view), (who(3), view)]);
        let shut = Bits {
            allow: 0,
            deny: VIEW,
        };
        let after = Rows::from([(who(1), view), (who(2), shut)]);
        let changes = changes(&before, &after);
        assert_eq!(changes.len(), 2);
        assert_eq!(
            (changes[0]["id"].clone(), &changes[0]["remove"]),
            (json!(Uuid::from_u128(3)), &json!(true))
        );
        assert_eq!(changes[1]["deny"], VIEW);
    }

    #[test]
    fn the_kind_is_read_as_a_number_or_a_word() {
        assert_eq!(is_member(Some(&json!(1))), Some(true));
        assert_eq!(is_member(Some(&json!("0"))), Some(false));
        assert_eq!(is_member(Some(&json!("member"))), Some(true));
        assert_eq!(is_member(None), None);
    }
}
