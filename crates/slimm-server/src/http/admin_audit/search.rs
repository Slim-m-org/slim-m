// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Fills a page of the filtered log. Target and text filters can match through a row's hidden
//! detail, so the reader's sight is applied to every match and the scan goes on until the page is full.

use std::collections::HashSet;

use unicode_normalization::UnicodeNormalization;
use unicode_normalization::char::is_combining_mark;

use super::AdminChangeDto;
use super::filters::LogQuery;
use super::redaction::Sight;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::ids::UserId;
use crate::store::{AdminAuditMatch, AdminAuditNamed};

/// Rows read per scan step, so a run of hidden matches costs few round trips.
const SCAN_STEP: i64 = 500;

/// Lower case without accents, so "Zoe" finds "Zoé".
fn fold(text: &str) -> String {
    text.nfkd()
        .filter(|c| !is_combining_mark(*c))
        .flat_map(char::to_lowercase)
        .collect()
}

pub(super) async fn page(
    state: &AppState,
    reader: UserId,
    query: LogQuery,
) -> Result<Vec<AdminChangeDto>, ApiError> {
    let mut sight = Sight::of(state, reader).await?;
    let text = match &query.text {
        Some(text) => Some(matches_for(state, &mut sight, &fold(text)).await?),
        None => None,
    };
    let narrowed_by_detail = query.target.is_some() || text.is_some();
    let step = if narrowed_by_detail {
        SCAN_STEP.max(query.limit)
    } else {
        query.limit
    };
    let mut filter = query.filter;
    let mut page: Vec<AdminChangeDto> = Vec::new();
    loop {
        let rows = state
            .store
            .admin_changes_matching(&filter, query.target.as_deref(), text.as_ref(), step)
            .await?;
        let last_step = rows.len() < usize::try_from(step).unwrap_or(usize::MAX);
        filter.before = rows.last().map(|row| row.id);
        for row in rows {
            let actor_matched = text.as_ref().is_some_and(|m| {
                row.actor_id
                    .is_some_and(|actor| m.actors.contains(&actor.to_string()))
            });
            let mut change = AdminChangeDto::from(row);
            if sight
                .hides(state, &change.action, change.target_id.as_deref())
                .await?
            {
                // Only what an unfiltered read shows may match a hidden row: never its target.
                if query.target.is_some() || (text.is_some() && !actor_matched) {
                    continue;
                }
                sight.redact(&mut change);
            }
            page.push(change);
            if i64::try_from(page.len()).unwrap_or(i64::MAX) >= query.limit {
                return Ok(page);
            }
        }
        if last_step {
            return Ok(page);
        }
    }
}

/// The ids a search text names, from current names and from names older rows recorded.
async fn matches_for(
    state: &AppState,
    sight: &mut Sight,
    needle: &str,
) -> Result<AdminAuditMatch, ApiError> {
    let hit = |name: &str| fold(name).contains(needle);
    let mut matches = AdminAuditMatch::default();
    for person in state.store.admin_audit_people().await? {
        if person.names.iter().any(|n| hit(n)) {
            matches.actors.insert(person.id.clone());
            matches.targets.insert(person.id);
        }
    }
    let mut targets = HashSet::new();
    let mut current = HashSet::new();
    for AdminAuditNamed { id, name } in state.store.admin_audit_current_names().await? {
        current.insert(id.clone());
        if hit(&name) {
            targets.insert(id);
        }
    }
    for id in state.store.admin_audit_module_ids().await? {
        if hit(&id) {
            targets.insert(id);
        }
    }
    for logged in state.store.admin_audit_logged_names().await? {
        if !hit(&logged.name)
            || sight
                .hides(state, &logged.action, logged.target_id.as_deref())
                .await?
        {
            continue;
        }
        matches.names.insert(logged.name);
        // A thing with no current name is shown by its recorded one on every row about it.
        targets.extend(logged.target_id.filter(|id| !current.contains(id)));
    }
    matches.targets.extend(targets);
    Ok(matches)
}
