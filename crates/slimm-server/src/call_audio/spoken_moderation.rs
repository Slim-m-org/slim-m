// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "hey space, kick NAME" and "timeout NAME": offers the speaker who the name could mean, on the
//! call they are in. It never acts. The app asks them to choose and press, and the existing
//! kick and timeout routes check permission and rank again and write the audit row.

use std::collections::HashMap;

use super::AcceptedSegment;
use super::commands::names::{Person, match_people};
use super::commands::{Act, Order};
use super::recent_names::{RecentNames, Seen};
use crate::arrange::Arrange as _;
use crate::http::AppState;
use crate::hub::{Event, SpokenAct, SpokenCandidate, SpokenConfirm};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::now_ms;

/// A line older than this when it is handled is not acted on late.
const MAX_AGE_MS: i64 = 15_000;

/// A person as they are named now.
#[derive(Debug, Clone)]
pub struct Named {
    pub id: UserId,
    pub nickname: Option<String>,
    pub display_name: String,
    pub username: String,
}

impl Named {
    fn shown(&self) -> &str {
        self.nickname.as_deref().unwrap_or(&self.display_name)
    }

    fn current(&self) -> Vec<String> {
        let mut names: Vec<String> = self.nickname.iter().cloned().collect();
        names.push(self.display_name.clone());
        names.push(self.username.clone());
        names
    }
}

/// Records who is on each call that is being transcribed and what they are called, for [`RecentNames`].
pub async fn note_present(state: &AppState, recent: &mut RecentNames) {
    let now = now_ms();
    for channel in state.call_audio.channels(None) {
        if !state.call_audio.view(channel).is_some_and(|v| v.transcript) {
            continue;
        }
        let Some(present) = state.voice.trusted_roster(channel) else {
            continue;
        };
        match named(state, &present).await {
            Ok(people) => {
                for person in people {
                    recent.note(channel, person.id, &person.current(), now);
                }
            }
            Err(err) => tracing::warn!(%err, "could not read names for a call"),
        }
    }
    recent.forget(now);
}

/// Offers the speaker the people `order` could mean; says nothing when they may not act on anyone.
pub async fn offer(state: &AppState, segment: &AcceptedSegment, order: Order, recent: Vec<Seen>) {
    match try_offer(state, segment, &order, &recent).await {
        Ok(Some(confirm)) => state
            .hub
            .publish(Event::VoiceCommandConfirm(confirm.into())),
        Ok(None) => {}
        Err(err) => tracing::warn!(%err, "could not offer a spoken moderation"),
    }
}

async fn try_offer(
    state: &AppState,
    segment: &AcceptedSegment,
    order: &Order,
    recent: &[Seen],
) -> anyhow::Result<Option<SpokenConfirm>> {
    if now_ms() - segment.end_ms > MAX_AGE_MS {
        return Ok(None);
    }
    let (speaker, channel) = (segment.user_id, segment.channel);
    if !may_offer(state, speaker, channel, order.act).await? {
        return Ok(None);
    }
    let listed = state
        .voice
        .list_participants(channel)
        .await
        .map_err(|err| anyhow::anyhow!("could not list the call: {err:?}"))?;
    if !listed.iter().any(|p| p.user_id == speaker) {
        return Ok(None);
    }
    let mut ids: Vec<UserId> = listed.iter().map(|p| p.user_id).collect();
    ids.extend(recent.iter().map(|seen| seen.user_id));
    ids.arrange_by_key(ToString::to_string);
    ids.dedup();
    ids.retain(|id| *id != speaker);
    let mut people = named(state, &ids).await?;
    people.arrange_by(|a, b| a.username.cmp(&b.username));
    Ok(Some(confirm(speaker, channel, order, &people, recent)))
}

async fn may_offer(
    state: &AppState,
    speaker: UserId,
    channel: ChannelId,
    act: Act,
) -> anyhow::Result<bool> {
    Ok(match act {
        Act::Eject => state
            .store
            .permissions_in_channel(speaker, channel)
            .await?
            .contains(Permissions::VIEW_CHANNEL.union(Permissions::KICK_MEMBERS)),
        Act::TimeOut { .. } => state
            .store
            .base_permissions(speaker)
            .await?
            .contains(Permissions::KICK_MEMBERS),
    })
}

async fn named(state: &AppState, ids: &[UserId]) -> anyhow::Result<Vec<Named>> {
    let mut nicknames = state.store.nicknames_for(ids).await?;
    Ok(state
        .store
        .user_profiles(ids)
        .await?
        .into_iter()
        .map(|user| Named {
            nickname: nicknames.remove(&user.id),
            id: user.id,
            display_name: user.display_name,
            username: user.username,
        })
        .collect())
}

/// The offer for `order` among `people`, who are not the speaker, in the order they should tie-break.
pub fn confirm(
    speaker: UserId,
    channel_id: ChannelId,
    order: &Order,
    people: &[Named],
    recent: &[Seen],
) -> SpokenConfirm {
    let earlier: HashMap<UserId, &[String]> = recent
        .iter()
        .map(|seen| (seen.user_id, seen.names.as_slice()))
        .collect();
    let all: Vec<Person> = people
        .iter()
        .map(|person| Person {
            id: person.id,
            names: [
                person.current(),
                earlier
                    .get(&person.id)
                    .map_or_else(Vec::new, |n| n.to_vec()),
            ]
            .concat(),
        })
        .collect();
    let found = match_people(&order.name, &all);
    let candidates = found
        .ids
        .iter()
        .filter_map(|id| people.iter().find(|p| p.id == *id))
        .map(|person| SpokenCandidate {
            user_id: person.id,
            display_name: person.shown().to_owned(),
            username: person.username.clone(),
            was: was(
                &order.name,
                person,
                earlier.get(&person.id).copied().unwrap_or(&[]),
            ),
        })
        .collect();
    SpokenConfirm {
        speaker,
        channel_id,
        act: match order.act {
            Act::Eject => SpokenAct::Eject,
            Act::TimeOut { seconds } => SpokenAct::TimeOut { seconds },
        },
        heard: order.name.clone(),
        candidates,
        more: found.more,
    }
}

/// The earlier name that matched, when none of their names now does.
fn was(heard: &str, person: &Named, earlier: &[String]) -> Option<String> {
    let alone = |names: Vec<String>| {
        let only = [Person {
            id: person.id,
            names,
        }];
        !match_people(heard, &only).ids.is_empty()
    };
    if alone(person.current()) {
        return None;
    }
    earlier
        .iter()
        .find(|name| alone(vec![(*name).clone()]))
        .cloned()
}

#[cfg(test)]
mod tests;
