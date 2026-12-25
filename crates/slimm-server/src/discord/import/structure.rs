// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server itself: name, picture, roles, emoji, categories, channels and threads.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound_space::{Channel, Guild, rights_without_a_place};
use slimm_discord::people_out::without_people;
use slimm_discord::permissions::to_slim;
use slimm_discord::reach::{Reach, Readers};
use slimm_discord_reader::ReadError;

use super::closed;
use super::job::{Job, Stop, note};
use super::layout::{Layout, chosen, name_of};
use super::people;
use super::privates;
use super::problem::{DISCORD_AWAY, Problem};
use crate::hub::{Event, Renumbered};
use crate::ids::ChannelId;
use crate::permissions::Permissions;
use crate::permissions::names::names_of;
use crate::store::discord_import::{
    Everyone, Laying, LeftOut, ListedChannel, NewChannelRow, NewRole, POWERS,
};
use crate::store::now_ms;

/// slim-m's role colours, in the order `rolePalette` in the client names them.
const PALETTE: [u32; 10] = [
    0xC9A227, 0x58B4D8, 0x7A8FA6, 0x8A6FA8, 0x6FA88A, 0xA87A6F, 0xC75B5B, 0xD08A3E, 0xC46FA0,
    0x4FA3A0,
];

fn nearest_color(rgb: u32) -> i64 {
    let part = |color: u32, shift: u32| i64::from(color >> shift & 0xff);
    let distance = |other: u32| -> i64 {
        [16, 8, 0]
            .iter()
            .map(|&shift| (part(rgb, shift) - part(other, shift)).pow(2))
            .sum()
    };
    let nearest = (0..PALETTE.len()).min_by_key(|&index| distance(PALETTE[index]));
    nearest.unwrap_or(0) as i64
}

/// The last message of every channel and thread as Discord listed it, and which threads were open.
#[derive(Default)]
pub(super) struct Listing {
    pub newest: HashMap<Snowflake, Snowflake>,
    pub open_threads: HashSet<Snowflake>,
}

/// Reads the server and makes everything that is not here yet. Run again at the
/// end, it finds what was added meanwhile.
pub(super) async fn copy(job: &Job) -> Result<Listing, Stop> {
    let raw = job.patiently(|| job.source.guild()).await?;
    let guild = Guild::read(&raw)
        .ok_or_else(|| Stop::Later(Problem::new(DISCORD_AWAY, "Discord sent no server")))?;
    let store = &job.state.store;
    keep(job, "guild", &json!([raw])).await?;
    keep(job, "role", &raw["roles"]).await?;
    keep(job, "emoji", &raw["emojis"]).await?;
    keep(job, "sticker", &raw["stickers"]).await?;
    roles(job, &guild).await?;
    // From before the list: whatever is said later is not history any more.
    let seen_at = now_ms();
    let mut channels = job.patiently(|| job.source.channels()).await?;
    let read: Vec<Channel> = channels.iter().filter_map(Channel::read).collect();
    let (threads, raw_threads) = threads(job, &read).await?;
    channels.extend(raw_threads);
    let raws: HashMap<Snowflake, String> = channels
        .iter()
        .filter_map(|value| Some((slimm_discord::inbound::id(&value["id"])?, value.to_string())))
        .collect();
    let listing = Listing {
        newest: read
            .iter()
            .chain(&threads)
            .filter_map(|channel| Some((channel.id, channel.last_message?)))
            .collect(),
        open_threads: threads
            .iter()
            .filter(|thread| !thread.is_archived)
            .map(|thread| thread.id)
            .collect(),
    };
    let left_out = privates::left_out(job, &threads).await?;
    let mut rows = Layout::new(job, &guild, &read, (&threads, &left_out));
    people::refresh_blocked(job).await?;
    {
        let mut book = job.book.write().expect("nothing panics under this lock");
        let here = rows.known.iter().filter(|row| row.channel_id.is_some());
        book.channels.extend(here.map(|row| row.snowflake));
        book.roles
            .extend(guild.roles.iter().map(|role| (role.id, role.name.clone())));
        let named = read.iter().chain(&threads);
        let names = named.map(|c| (c.id, c.name.clone())).collect();
        rows.write_topics(&book, &names);
    }
    let laying = Laying {
        key: &job.key,
        everyone: (job.guild, job.everyone),
        since: store
            .discord_import(job.id)
            .await?
            .map_or(0, |import| import.created_at),
    };
    let mut left_out = store
        .place_discord_categories(&laying, &rows.categories)
        .await?;
    let placed = store
        .place_discord_channels(&laying, &rows.channels)
        .await?;
    left_out.extend(placed.left_out);
    note_left_out(job, &left_out).await?;
    let reach = Reach::of(&guild);
    let readers: HashMap<Snowflake, Readers> = read
        .iter()
        .map(|channel| (channel.id, reach.readers(&channel.rules)))
        .collect();
    let known: Vec<_> = rows
        .known
        .into_iter()
        .map(|row| {
            let raw = raws
                .get(&row.snowflake)
                .cloned()
                .unwrap_or_else(|| "{}".to_owned());
            let readers = readers.get(&row.snowflake).cloned().unwrap_or_default();
            ListedChannel { row, raw, readers }
        })
        .collect();
    store
        .save_discord_channels((job.guild_column(), seen_at), &known)
        .await?;
    closed::look(job, &laying, &guild, &read).await?;
    store.note_discord_import(job.id, &rows.notes).await?;
    job.state.hub.publish(Event::CategoryChanged);
    for id in placed.made {
        job.state.hub.wait_for_publish_headroom().await;
        // Read inside the turn, so that nobody's change since is told before this.
        let _in_order = job.state.hub.channel_news().await;
        if let Some(channel) = store.channel(id).await? {
            let is_private = channel.private_under.is_some();
            let restricted = is_private || store.channel_restricted(id).await?;
            job.state
                .hub
                .publish(Event::ChannelCreated(Arc::new(channel), restricted));
        }
    }
    make_way(job, &rows.channels).await?;
    Ok(listing)
}

/// Takes the unused channel this Space began with away once the copy has one everybody sees.
async fn make_way(job: &Job, copied: &[NewChannelRow]) -> anyhow::Result<()> {
    let store = &job.state.store;
    let of_text = copied
        .iter()
        .filter(|row| row.kind == "text" && !row.is_thread && row.private.is_none());
    let mut has_open_one = false;
    for row in of_text {
        let id = ChannelId(row.id);
        if store.channel(id).await?.is_some() && !store.channel_restricted(id).await? {
            has_open_one = true;
            break;
        }
    }
    if !has_open_one {
        return Ok(());
    }
    let in_order = job.state.hub.channel_news().await;
    if let Some(id) = store.close_starting_channel(job.guild).await? {
        crate::http::channel_is_gone(&job.state, (id, &[]), true, in_order).await;
        let why = "the empty channel this Space began with was removed";
        job.note("starting_channel", "general", why).await?;
    }
    Ok(())
}

/// Powers over others that a new place would have given to whoever has a role here already.
async fn note_left_out(job: &Job, left_out: &[LeftOut]) -> anyhow::Result<()> {
    let notes: Vec<_> = left_out
        .iter()
        .map(|left| {
            let powers = names_of(left.powers).join(", ");
            let detail = format!(
                "not given to @{}, which people have here: {powers}",
                left.role
            );
            note("rule_rights", &left.place, &detail)
        })
        .collect();
    job.state.store.note_discord_import(job.id, &notes).await
}

/// Keeps a list as Discord sent it; a webhook's address is a password and stays out.
async fn keep(job: &Job, kind: &str, list: &Value) -> anyhow::Result<()> {
    let objects: Vec<_> = slimm_discord::inbound::list(list)
        .iter()
        .enumerate()
        .map(|(n, object)| {
            let mut object = object.clone();
            if let Some(fields) = object.as_object_mut() {
                fields.remove("token");
                fields.remove("url");
                without_people(fields);
            }
            // What has no number of its own must not meet that of another server.
            let made = Snowflake(job.guild.0 + n as u64);
            let id = slimm_discord::inbound::id(&object["id"]).unwrap_or(made);
            (id, object.to_string())
        })
        .collect();
    let store = &job.state.store;
    store
        .keep_discord_objects((kind, job.guild), &objects)
        .await
}

/// Lists slim-m has no counterpart for. A bot may lack the right to see one; the report says so.
pub(super) async fn keep_the_rest(job: &Job) -> Result<(), Stop> {
    for name in [
        "scheduled-events",
        "soundboard-sounds",
        "webhooks",
        "auto-moderation/rules",
        "onboarding",
        "welcome-screen",
    ] {
        match job.patiently(|| job.source.list(name)).await {
            Ok(value) => {
                let list = match &value {
                    Value::Array(_) => value,
                    Value::Object(fields) if fields.contains_key("items") => value["items"].clone(),
                    _ => json!([value]),
                };
                let count = slimm_discord::inbound::list(&list).len();
                keep(job, name, &list).await?;
                if count > 0 {
                    job.note(
                        "kept_only",
                        name,
                        &format!("{count} kept beside the Space, shown nowhere"),
                    )
                    .await?;
                }
            }
            Err(err @ (ReadError::Ended(_) | ReadError::Token)) => return Err(err.into()),
            Err(ReadError::NotFound) => {}
            Err(err) => job.note("not_read", name, &err.to_string()).await?,
        }
    }
    Ok(())
}

async fn roles(job: &Job, guild: &Guild) -> anyhow::Result<()> {
    let store = &job.state.store;
    let mut notes = Vec::new();
    let mut everyone_rights = 0;
    let mut held_back = Permissions::NONE;
    let mut roles = Vec::new();
    let before = store
        .role(job.everyone)
        .await?
        .map_or(0, |role| role.permissions.bits());
    let mut ordered: Vec<_> = guild.roles.iter().collect();
    // Discord lets two roles share a place; the older one is above then.
    ordered.sort_by_key(|role| (role.position, std::cmp::Reverse(role.id)));
    for role in ordered {
        let lost = rights_without_a_place(role.permissions);
        if !lost.is_empty() {
            notes.push(note("role_rights", &role.name, &lost.join(", ")));
        }
        if role.id == guild.id {
            // Whoever owns the server on Discord may be an ordinary member here.
            let wanted = to_slim(role.permissions, before);
            // It is about the Space's own channels too, so a copied one says itself who sees it.
            let view = Permissions::VIEW_CHANNEL.bits();
            everyone_rights = wanted & (!POWERS.bits() | before) & !view | before & view;
            held_back = Permissions::from_bits(wanted & !everyone_rights);
            continue;
        }
        if role.managed {
            notes.push(note(
                "managed_role",
                &role.name,
                "belonged to a bot or a subscription, is an ordinary role here",
            ));
        }
        roles.push(NewRole {
            snowflake: role.id,
            name: name_of(&role.name, "role"),
            permissions: to_slim(role.permissions, 0),
            color: role.color.map(nearest_color),
            hoist: role.hoist,
            mentionable: role.mentionable,
        });
    }
    let everyone = Everyone {
        rights: everyone_rights,
        chosen_for: job.options.everyone_rights.then_some(job.id),
    };
    let placed = store
        .place_discord_roles(&job.key, guild.id, &everyone, &roles)
        .await?;
    if placed.everyone_kept && everyone_rights != before {
        let why = "people use this Space already, so what everyone may do stayed as it was";
        notes.push(note("everyone_kept", "@everyone", why));
    } else if held_back != Permissions::NONE {
        let names = names_of(held_back).join(", ");
        notes.push(note("everyone_held_back", "@everyone", &names));
    }
    store.note_discord_import(job.id, &notes).await?;
    if placed.renumbered {
        job.state.discord_renumbered(Renumbered::Server);
    }
    if placed.added > 0 || placed.everyone_changed {
        job.state.hub.publish(Event::RoleChanged {
            role_id: job.everyone,
            change: None,
        });
    }
    Ok(())
}

/// Every thread there is: the running ones in one list, the archived ones per channel.
async fn threads(job: &Job, channels: &[Channel]) -> Result<(Vec<Channel>, Vec<Value>), Stop> {
    let mut raw = job.patiently(|| job.source.active_threads()).await?;
    let holders = channels
        .iter()
        .filter(|c| matches!(c.kind, 0 | 5 | 15 | 16) && chosen(job, c.id));
    for channel in holders {
        for private in [false, true] {
            // Private threads exist in ordinary channels alone.
            if private && channel.kind != 0 {
                continue;
            }
            let mut before: Option<String> = None;
            loop {
                let ask = || {
                    job.source
                        .archived_threads(channel.id.0, private, before.clone())
                };
                match job.patiently(ask).await {
                    Ok(page) => {
                        let last = page
                            .threads
                            .last()
                            .and_then(Channel::read)
                            .and_then(|t| t.archived_at);
                        raw.extend(page.threads);
                        if !page.has_more || last.is_none() || last == before {
                            break;
                        }
                        before = last;
                    }
                    // Deleted since it was listed, which its own walk finds as well.
                    Err(ReadError::NotFound) => break,
                    Err(ReadError::Forbidden) if private && !job.options.private_threads => break,
                    Err(ReadError::Forbidden) => {
                        let what = if private {
                            "private threads"
                        } else {
                            "archived threads"
                        };
                        job.note("no_access", &channel.name, what).await?;
                        break;
                    }
                    Err(err) => return Err(err.into()),
                }
            }
        }
    }
    let mut seen = HashSet::new();
    let read: Vec<Channel> = raw
        .iter()
        .filter_map(Channel::read)
        .filter(|t| seen.insert(t.id))
        .collect();
    Ok((read, raw))
}

#[cfg(test)]
mod tests {
    use super::nearest_color;

    #[test]
    fn a_colour_finds_its_nearest_neighbour() {
        assert_eq!(nearest_color(0xC9A227), 0);
        assert_eq!(nearest_color(0xFF0000), 6);
        assert_eq!(nearest_color(0x00FFFF), 1);
    }
}
