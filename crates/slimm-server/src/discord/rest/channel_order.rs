// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moving channels and categories. Libraries number the text channels of a category apart
//! from its voice channels; natively they share one order, so each kind is put in its order
//! within the places its kind holds.

use std::collections::{BTreeMap, HashMap, HashSet};

use axum::Router;
use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::patch;
use serde::Deserialize;
use serde_json::json;
use slimm_discord::error;
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller, present};
use super::channel_edit::manages_channels;
use super::spot::Spot;
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::native::{Native, Refusal};
use crate::ids::{ChannelCategoryId, ChannelId};
use crate::ratelimit::Class;
use crate::store::VOICE_CHANNEL_KIND;

pub(super) fn routes() -> Router<Discord> {
    Router::new().route("/guilds/{guild}/channels", patch(reorder))
}

/// Where one channel shall go. A parent of `None` leaves it where it is.
#[derive(Clone, Copy, Default, Debug)]
pub(super) struct Move {
    pub(super) position: Option<i64>,
    pub(super) parent: Option<Option<ChannelCategoryId>>,
    /// Take over the new category's overwrites.
    pub(super) sync: bool,
}

/// How often a list of channels is read again that no longer holds when it arrives.
const TRIES: usize = 8;

/// Discord has no more channels in a server than half of this.
const MOVES_MAX: usize = 1000;

type Moves<Id> = HashMap<Id, Move>;

#[derive(Clone, Copy)]
struct Row<Id> {
    id: Id,
    parent: Option<ChannelCategoryId>,
    position: i64,
    voice: bool,
}

/// The rows of each category after the moves, a category that is left empty included. One that
/// lands on another's place goes behind it when it came from before, and before it otherwise.
fn arrange<Id: Copy + Eq + std::hash::Hash>(
    rows: &[Row<Id>],
    moves: &Moves<Id>,
) -> BTreeMap<Option<ChannelCategoryId>, Vec<Id>> {
    let mut before: BTreeMap<_, Vec<&Row<Id>>> = BTreeMap::new();
    let mut after: BTreeMap<_, Vec<&Row<Id>>> = BTreeMap::new();
    let parent = |row: &Row<Id>| {
        let to = moves.get(&row.id).and_then(|to| to.parent);
        to.unwrap_or(row.parent)
    };
    for row in rows {
        before.entry(row.parent).or_default().push(row);
        after.entry(row.parent).or_default();
        after.entry(parent(row)).or_default().push(row);
    }
    let key = |row: &&Row<Id>| {
        let from = (parent(row) == row.parent).then_some(row.position);
        let to = moves.get(&row.id).and_then(|to| to.position);
        match (to, from) {
            (Some(to), Some(from)) => (to, to.cmp(&from)),
            (Some(to), None) => (to, std::cmp::Ordering::Less),
            (None, Some(from)) => (from, std::cmp::Ordering::Equal),
            // Moved without a place: to the end.
            (None, None) => (i64::MAX, std::cmp::Ordering::Equal),
        }
    };
    let arranged = after.into_iter().map(|(category, mut rows)| {
        let stayed = before.get(&category).into_iter().flatten();
        let stayed = stayed.filter(|row| parent(row) == category);
        let came = rows.iter().filter(|row| row.parent != category);
        let kinds: Vec<bool> = stayed.chain(came).map(|row| row.voice).collect();
        rows.sort_by_key(key);
        let (voice, text): (Vec<&Row<Id>>, Vec<&Row<Id>>) =
            rows.into_iter().partition(|row| row.voice);
        let (mut voice, mut text) = (voice.into_iter(), text.into_iter());
        let next = |is_voice: bool| if is_voice { voice.next() } else { text.next() };
        let ids: Vec<Id> = kinds
            .into_iter()
            .filter_map(next)
            .map(|row| row.id)
            .collect();
        (category, ids)
    });
    arranged.collect()
}

/// Whether the list is to be read and written once more: another place came or went since it was
/// read, as when a bot makes many at once.
fn again(refused: Refusal, tries: &mut usize) -> Answer<()> {
    *tries += 1;
    match refused.status == StatusCode::BAD_REQUEST && *tries < TRIES {
        true => Ok(()),
        false => Err(refused.into()),
    }
}

/// Moves channels, which the caller has paid for.
pub(super) async fn move_channels(caller: &Caller, moves: &Moves<ChannelId>) -> Answer<()> {
    if moves.is_empty() {
        return Ok(());
    }
    let free = caller.native.lookup();
    let mut tries = 0;
    while let Err(refused) = put_channels(caller, &free, moves).await? {
        again(refused, &mut tries)?;
    }
    for (id, _) in moves.iter().filter(|(_, to)| to.sync) {
        let address = format!("/channels/{id}/overwrites/sync");
        let done = free.done(Method::POST, &address, None::<&()>).await;
        done.or_unknown(error::UNKNOWN_CHANNEL)?;
    }
    Ok(())
}

/// Reads where the channels are and says where all of them go.
async fn put_channels(
    caller: &Caller,
    native: &Native,
    moves: &Moves<ChannelId>,
) -> Answer<Result<(), Refusal>> {
    let view = caller.look_again();
    let mut rows = Vec::new();
    for channel in view.server_channels().await? {
        rows.push(Row {
            id: channel.id,
            parent: channel.category_id,
            position: channel.position,
            voice: channel.kind == VOICE_CHANNEL_KIND,
        });
    }
    let groups = arrange(&rows, moves).into_iter().map(|(category, ids)| {
        let ids: Vec<String> = ids.iter().map(ChannelId::to_string).collect();
        json!({"category_id": category.map(|id| id.to_string()), "channel_ids": ids})
    });
    let body = json!({"categories": groups.collect::<Vec<_>>()});
    let done = native.done(Method::PUT, "/channels/order", Some(&body));
    Ok(done.await)
}

#[derive(Deserialize)]
struct Known {
    id: uuid::Uuid,
    parent_id: Option<uuid::Uuid>,
    position: i64,
}

/// Moves categories, which the caller has paid for, among those beside them; on Discord none
/// holds another.
pub(super) async fn move_categories(
    caller: &Caller,
    moves: &Moves<ChannelCategoryId>,
) -> Answer<()> {
    if moves.is_empty() {
        return Ok(());
    }
    let free = caller.native.lookup();
    let mut tries = 0;
    while let Err(refused) = put_categories(&free, moves).await? {
        again(refused, &mut tries)?;
    }
    Ok(())
}

async fn put_categories(
    native: &Native,
    moves: &Moves<ChannelCategoryId>,
) -> Answer<Result<(), Refusal>> {
    let known: Vec<Known> = native.get("/categories").await?;
    let rows: Vec<Row<ChannelCategoryId>> = known
        .iter()
        .map(|one| Row {
            id: ChannelCategoryId(one.id),
            parent: one.parent_id.map(ChannelCategoryId),
            position: one.position,
            voice: false,
        })
        .collect();
    let groups = arrange(&rows, moves).into_iter().map(|(parent, ids)| {
        let ids: Vec<String> = ids.iter().map(ChannelCategoryId::to_string).collect();
        json!({"parent_id": parent.map(|id| id.to_string()), "category_ids": ids})
    });
    let body = json!({"groups": groups.collect::<Vec<_>>()});
    let done = native.done(Method::PUT, "/categories/order", Some(&body));
    Ok(done.await)
}

/// The category a channel shall go into.
pub(super) async fn category(
    caller: &Caller,
    id: Option<Snowflake>,
) -> Answer<Option<ChannelCategoryId>> {
    let Some(id) = id else { return Ok(None) };
    match caller.view.category_at(id).await? {
        Some(category) => Ok(Some(category.id)),
        None => {
            let said = "Not a category of this server.";
            let wrong = error::FieldErrors::one("parent_id", "CHANNEL_PARENT_INVALID", said);
            Err(wrong.into())
        }
    }
}

#[derive(Deserialize)]
struct Asked {
    id: Snowflake,
    #[serde(default)]
    position: Option<i64>,
    #[serde(default)]
    lock_permissions: Option<bool>,
    #[serde(default, deserialize_with = "present")]
    parent_id: Option<Option<Snowflake>>,
}

async fn reorder(caller: Caller, At(guild): At<Snowflake>, request: Request) -> Answer<StatusCode> {
    caller.charge(Class::Write)?;
    caller.guild(guild).await?;
    manages_channels(&caller).await?;
    let asked: Vec<Asked> = read_json(request).await?;
    let named: HashSet<Snowflake> = asked.iter().map(|one| one.id).collect();
    if asked.len() > MOVES_MAX || named.len() < asked.len() {
        let said = format!("Must name at most {MOVES_MAX} channels, each of them once.");
        return Err(error::FieldErrors::one("", "BASE_TYPE_BAD_VALUE", said).into());
    }
    let (mut channels, mut categories) = (Moves::new(), Moves::new());
    for one in asked {
        let mut to = Move {
            position: one.position,
            sync: one.lock_permissions == Some(true),
            ..Move::default()
        };
        match Spot::at(&caller, one.id).await? {
            Spot::Category(category) => {
                categories.insert(category.id, to);
            }
            Spot::Channel(channel) => {
                if let Some(parent) = one.parent_id {
                    to.parent = Some(category(&caller, parent).await?);
                }
                channels.insert(channel.id, to);
            }
            Spot::Thread(_) | Spot::Private(_) => return Err(error::WRONG_CHANNEL_TYPE.into()),
        }
    }
    move_categories(&caller, &categories).await?;
    move_channels(&caller, &channels).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use super::*;

    type Asked = (char, Option<i64>, Option<Option<ChannelCategoryId>>);

    fn home(n: u128) -> Option<ChannelCategoryId> {
        Some(ChannelCategoryId(uuid::Uuid::from_u128(n)))
    }

    /// Text channels are small letters and voice channels large ones, `ab` and `VW` in one category.
    fn after(moves: &[Asked]) -> Vec<String> {
        let row = |(at, id): (usize, char), parent| Row {
            id,
            parent,
            position: at as i64,
            voice: id.is_uppercase(),
        };
        let first = "aVbcW".chars().enumerate().map(|one| row(one, home(1)));
        let other = "x".chars().enumerate().map(|one| row(one, home(2)));
        let rows: Vec<_> = first.chain(other).collect();
        let moves = moves.iter().map(|&(id, position, parent)| {
            let to = Move {
                position,
                parent,
                sync: false,
            };
            (id, to)
        });
        let arranged = arrange(&rows, &moves.collect());
        arranged.into_values().map(String::from_iter).collect()
    }

    #[test]
    fn a_channel_moves_among_its_own_kind() {
        assert_eq!(after(&[]), ["aVbcW", "x"]);
        assert_eq!(after(&[('c', Some(0), None)]), ["cVabW", "x"]);
        assert_eq!(after(&[('a', Some(3), None)]), ["bVcaW", "x"]);
        assert_eq!(after(&[('W', Some(0), None)]), ["aWbcV", "x"]);
    }

    #[test]
    fn a_full_list_of_places_is_taken_as_it_is() {
        let all = [
            ('a', Some(2), None),
            ('b', Some(0), None),
            ('c', Some(1), None),
        ];
        assert_eq!(after(&all), ["bVcaW", "x"]);
    }

    #[test]
    fn a_channel_that_comes_from_elsewhere_goes_to_the_end_or_its_place() {
        assert_eq!(after(&[('x', None, Some(home(1)))]), ["aVbcWx", ""]);
        assert_eq!(after(&[('x', Some(0), Some(home(1)))]), ["xVabWc", ""]);
        assert_eq!(after(&[('b', None, Some(None))]), ["b", "aVcW", "x"]);
    }
}
