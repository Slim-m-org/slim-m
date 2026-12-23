// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reads one page of the filtered log. What the reader may see is worked out first, so a name they
//! may not see is dropped before any text is compared with it.

use std::collections::{HashMap, HashSet};

use unicode_normalization::UnicodeNormalization;
use unicode_normalization::char::is_combining_mark;

use super::AdminChangeDto;
use super::filters::LogQuery;
use super::redaction::Sight;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::ids::UserId;
use crate::store::{AdminAuditLoggedName, AdminAuditMatch, AdminAuditNamed, AdminAuditPerson};

/// Lower case without accents, so "Zoe" finds "Zoé".
fn fold(text: &str) -> String {
    text.nfkd()
        .filter(|c| !is_combining_mark(*c))
        .flat_map(char::to_lowercase)
        .collect()
}

/// Searches one person may have running at once.
const SEARCHES_AT_ONCE: usize = 2;

pub(super) async fn page(
    state: &AppState,
    reader: UserId,
    query: LogQuery,
) -> Result<Vec<AdminChangeDto>, ApiError> {
    let searching = query.text.is_some() || query.target.is_some();
    let _slot = searching
        .then(|| {
            state
                .limiter
                .open_stream(&format!("audit-search:{reader}"), SEARCHES_AT_ONCE)
                .ok_or(ApiError::RateLimited {
                    retry_after_seconds: 1,
                })
        })
        .transpose()?;
    let sight = Sight::of(state, reader).await?;
    let text = match &query.text {
        Some(text) => Some(AdminAuditMatch {
            actions: query.text_actions,
            ..matching(&names(state).await?, &sight, &fold(text))
        }),
        None => None,
    };
    let rows = state
        .store
        .admin_changes_matching(
            &query.filter,
            query.target.as_deref(),
            text.as_ref(),
            sight.rights.as_ref(),
            query.limit,
        )
        .await?;
    let mut page: Vec<AdminChangeDto> = rows.into_iter().map(AdminChangeDto::from).collect();
    for change in &mut page {
        sight.apply(change);
    }
    name_roles(state, &mut page).await?;
    Ok(page)
}

/// The ids of the roles `change` mentions, read after it was redacted for this reader.
fn role_ids(change: &AdminChangeDto) -> Vec<&str> {
    let detail = &change.detail;
    let mut ids: Vec<&str> = detail["params"]["role_id"].as_str().into_iter().collect();
    if change.action.starts_with("role.") {
        ids.extend(change.target_id.as_deref());
    }
    if detail["params"]["kind"] == "role" {
        ids.extend(detail["params"]["id"].as_str());
    }
    let overwrites = detail["overwrites"].as_array().into_iter().flatten();
    ids.extend(
        overwrites
            .filter(|o| o["kind"] == "role")
            .filter_map(|o| o["id"].as_str()),
    );
    ids
}

async fn name_roles(state: &AppState, page: &mut [AdminChangeDto]) -> Result<(), ApiError> {
    if page.iter().all(|change| role_ids(change).is_empty()) {
        return Ok(());
    }
    let roles: HashMap<String, String> = state
        .store
        .list_roles()
        .await?
        .into_iter()
        .map(|role| (role.id.to_string(), role.name))
        .collect();
    for change in page {
        let named = role_ids(change)
            .into_iter()
            .filter_map(|id| roles.get_key_value(id))
            .map(|(id, name)| (id.clone(), name.clone()))
            .collect();
        change.role_names = named;
    }
    Ok(())
}

/// Every name a search text could be compared with.
struct Names {
    people: Vec<AdminAuditPerson>,
    current: Vec<AdminAuditNamed>,
    modules: Vec<String>,
    logged: Vec<AdminAuditLoggedName>,
}

async fn names(state: &AppState) -> Result<Names, ApiError> {
    Ok(Names {
        people: state.store.admin_audit_people().await?,
        current: state.store.admin_audit_current_names().await?,
        modules: state.store.admin_audit_module_ids().await?,
        logged: state.store.admin_audit_logged_names().await?,
    })
}

/// The ids `needle` names, from current names and from names older rows recorded.
fn matching(names: &Names, sight: &Sight, needle: &str) -> AdminAuditMatch {
    let hit = |name: &str| fold(name).contains(needle);
    let mut matches = AdminAuditMatch::default();
    for person in &names.people {
        if person.names.iter().any(|n| hit(n)) {
            matches.actors.insert(person.id.clone());
            matches.targets.insert(person.id.clone());
        }
    }
    let mut current = HashSet::new();
    for named in &names.current {
        if named.guarded && sight.hides("channel.update", Some(&named.id)) {
            continue;
        }
        current.insert(named.id.as_str());
        if hit(&named.name) {
            matches.targets.insert(named.id.clone());
        }
    }
    let modules = names.modules.iter().filter(|id| hit(id));
    matches.targets.extend(modules.cloned());
    let seen = names
        .logged
        .iter()
        .filter(|l| !sight.hides(&l.action, l.target_id.as_deref()));
    for logged in seen.filter(|l| hit(&l.name)) {
        matches.names.insert(logged.name.clone());
        // A thing with no current name is shown by its recorded one on every row about it.
        let gone = logged.target_id.as_deref();
        let gone = gone.filter(|id| !current.contains(id));
        matches.targets.extend(gone.map(str::to_owned));
    }
    matches
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::AdminAuditSight;
    use uuid::Uuid;

    #[test]
    fn a_name_the_reader_may_not_see_matches_exactly_what_an_invented_one_does() {
        let [open, shut, gone] = [1, 2, 3].map(|n| Uuid::from_u128(n).to_string());
        let named = |id: &String, name: &str| AdminAuditNamed {
            id: id.clone(),
            name: name.into(),
            guarded: true,
        };
        let logged = |id: &String, name: &str| AdminAuditLoggedName {
            action: "channel.update".into(),
            target_id: Some(id.clone()),
            name: name.into(),
        };
        let names = Names {
            people: Vec::new(),
            current: vec![named(&open, "lobby"), named(&shut, "vault-merger")],
            modules: Vec::new(),
            logged: vec![logged(&shut, "vault-merger"), logged(&gone, "vault-old")],
        };
        let sight = Sight::new(Some(AdminAuditSight {
            visible: vec![open.clone()],
            overrides: Vec::new(),
        }));
        let invented = matching(&names, &sight, "zzqq");
        for hidden in ["vault", "vault-merger", "vault-old"] {
            assert_eq!(matching(&names, &sight, hidden), invented, "{hidden}");
        }
        assert_eq!(invented, AdminAuditMatch::default());
        assert!(matching(&names, &sight, "lobby").targets.contains(&open));
    }
}
