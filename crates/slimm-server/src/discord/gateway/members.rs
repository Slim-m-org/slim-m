// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Answers to a request for members, in chunks.

use serde_json::{Value, json};
use slimm_discord::error;
use slimm_discord::gateway::{RequestMembers, intent};
use slimm_discord::ids::Snowflake;
use slimm_discord::member::Member;

use crate::discord::fault::Answer;
use crate::discord::view::View;

const CHUNK: usize = 1000;
const IDS_MAX: usize = 100;
const NONCE_MAX: usize = 32;

/// One id or a list of them, as libraries send either.
fn ids(value: &Value) -> Vec<Snowflake> {
    let one = |value: &Value| match value {
        Value::Number(number) => number.as_u64().map(Snowflake),
        value => Snowflake::parse(value.as_str()?),
    };
    match value {
        Value::Array(all) => all.iter().filter_map(one).collect(),
        single => one(single).into_iter().collect(),
    }
}

/// Whether the request is for the whole list, or as good as that.
pub(super) fn is_everybody(asked: &RequestMembers) -> bool {
    let names_nobody = asked.query.as_deref().is_none_or(str::is_empty);
    names_nobody && ids(&asked.user_ids).is_empty()
}

pub(super) async fn chunks(view: &View, asked: RequestMembers, intents: u64) -> Answer<Vec<Value>> {
    let guild = view.guild_id().await?;
    if !ids(&asked.guild_id).contains(&guild) {
        return Err(error::UNKNOWN_GUILD.into());
    }
    let limit = asked
        .limit
        .and_then(|limit| usize::try_from(limit).ok())
        .unwrap_or(0);
    let limit = if limit == 0 { usize::MAX } else { limit };
    let (mut found, mut missing) = (Vec::<Member>::new(), Vec::new());
    let wanted = ids(&asked.user_ids);
    if !wanted.is_empty() {
        for id in wanted.into_iter().take(IDS_MAX) {
            let member = match view.ids().find_user(id).await? {
                Some(user) => view.member(user).await?,
                None => None,
            };
            match member {
                Some(member) => found.push(member),
                None => missing.push(id),
            }
        }
    } else if let Some(query) = asked.query.as_deref().filter(|query| !query.is_empty()) {
        found = view.members_named(query, limit.min(100)).await?;
    } else {
        found = view.members(None, limit).await?;
    }
    let nonce = asked.nonce.filter(|nonce| nonce.len() <= NONCE_MAX);
    let count = found.len().div_ceil(CHUNK).max(1);
    let mut chunks = Vec::with_capacity(count);
    for index in 0..count {
        let part: Vec<Member> = found
            .iter()
            .skip(index * CHUNK)
            .take(CHUNK)
            .cloned()
            .collect();
        let people = part
            .iter()
            .filter_map(|m| m.user.as_ref())
            .map(|user| user.id)
            .collect();
        let mut chunk = json!({
            "guild_id": guild, "members": part, "chunk_index": index, "chunk_count": count,
        });
        if index == 0 && !missing.is_empty() {
            chunk["not_found"] = json!(missing);
        }
        if asked.presences && intents & intent::GUILD_PRESENCES != 0 {
            chunk["presences"] = Value::from(view.presences(people).await?);
        }
        if let Some(nonce) = &nonce {
            chunk["nonce"] = json!(nonce);
        }
        chunks.push(chunk);
    }
    Ok(chunks)
}
