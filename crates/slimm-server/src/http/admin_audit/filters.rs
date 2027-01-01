// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Parses `GET /space/audit-log`'s query, where `action` and `group` may repeat.

use super::groups::GROUPS;
use super::{PAGE_DEFAULT, PAGE_MAX};
use crate::arrange::Arrange as _;
use crate::http::error::ApiError;
use crate::ids::UserId;
use crate::store::AdminAuditFilter;

/// Longer search text is refused, which bounds what one request compares against every name.
const MAX_QUERY_CHARS: usize = 100;
const MAX_ACTIONS: usize = 100;
const MAX_TARGET_CHARS: usize = 128;

/// One request's paging and filters.
pub(super) struct LogQuery {
    pub(super) limit: i64,
    pub(super) filter: AdminAuditFilter,
    pub(super) target: Option<String>,
    pub(super) text: Option<String>,
    /// Actions `text` finds as well, because the reader's app puts them into words with it.
    pub(super) text_actions: Vec<String>,
}

fn number(value: &str) -> Result<i64, ApiError> {
    value
        .parse()
        .map_err(|_| ApiError::BadRequest("expected a number"))
}

pub(super) fn parse(pairs: &[(String, String)]) -> Result<LogQuery, ApiError> {
    let mut query = LogQuery {
        limit: PAGE_DEFAULT,
        filter: AdminAuditFilter::default(),
        target: None,
        text: None,
        text_actions: Vec::new(),
    };
    let mut actions: Vec<String> = Vec::new();
    let mut narrowed = false;
    for (key, value) in pairs {
        match key.as_str() {
            "before" => query.filter.before = Some(number(value)?),
            "limit" => query.limit = number(value)?.clamp(1, PAGE_MAX),
            "after_time" => query.filter.after_time = Some(number(value)?),
            "before_time" => query.filter.before_time = Some(number(value)?),
            "actor" => {
                query.filter.actor =
                    Some(UserId(value.parse().map_err(|_| {
                        ApiError::BadRequest("actor must be a user id")
                    })?));
            }
            "action" => {
                narrowed = true;
                actions.push(value.clone());
            }
            "text_actions" => query.text_actions = value.split(',').map(str::to_owned).collect(),
            "group" => {
                narrowed = true;
                let (_, members) = GROUPS
                    .iter()
                    .find(|(name, _)| name == value)
                    .ok_or(ApiError::BadRequest("unknown action group"))?;
                actions.extend(members.iter().map(|&a| a.to_owned()));
            }
            "target" if !value.is_empty() => {
                if value.chars().count() > MAX_TARGET_CHARS {
                    return Err(ApiError::BadRequest("target is too long"));
                }
                query.target = Some(value.clone());
            }
            "q" if !value.trim().is_empty() => {
                if value.chars().count() > MAX_QUERY_CHARS {
                    return Err(ApiError::BadRequest("q is too long"));
                }
                query.text = Some(value.trim().to_owned());
            }
            _ => {}
        }
    }
    actions.arrange();
    actions.dedup();
    if actions.len().max(query.text_actions.len()) > MAX_ACTIONS {
        return Err(ApiError::BadRequest("too many actions"));
    }
    query.filter.actions = narrowed.then_some(actions);
    Ok(query)
}
