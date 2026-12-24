// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Hides what an audit row says about a channel or category its reader cannot see, and whose
//! override changed from a reader who could not read the overrides themselves.
//!
//! The log is read with MANAGE_SERVER, which does not reveal a private channel (decision 0011), so a
//! row about one keeps its action and target and loses the name, fields and overwrite parameters.

use std::collections::HashSet;

use serde_json::{Map, Value};
use uuid::Uuid;

use super::AdminChangeDto;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::ids::UserId;
use crate::store::{AdminAuditSight, OVERRIDE_ACTIONS};

/// What one reader may see; `rights` is `None` for an administrator.
pub(super) struct Sight {
    pub(super) rights: Option<AdminAuditSight>,
    visible: HashSet<String>,
    overrides: HashSet<String>,
}

fn guarded(action: &str) -> bool {
    action.starts_with("channel.") || action.starts_with("category.") || action == "poll.close"
}

/// The channel or category a row is about; a poll's row targets its message.
fn place(entry: &AdminChangeDto) -> Option<&str> {
    match entry.action.as_str() {
        "poll.close" => entry.detail["channel_id"].as_str(),
        _ => entry.target_id.as_deref(),
    }
}

impl Sight {
    pub(super) async fn of(state: &AppState, reader: UserId) -> Result<Self, ApiError> {
        Ok(Self::new(state.store.admin_audit_sight(reader).await?))
    }

    pub(super) fn new(rights: Option<AdminAuditSight>) -> Self {
        let set = |ids: &[String]| ids.iter().cloned().collect();
        Self {
            visible: rights
                .as_ref()
                .map_or_else(HashSet::new, |r| set(&r.visible)),
            overrides: rights
                .as_ref()
                .map_or_else(HashSet::new, |r| set(&r.overrides)),
            rights,
        }
    }

    fn outside(&self, ids: &HashSet<String>, target: Option<&str>) -> bool {
        self.rights.is_some()
            && target
                .and_then(|id| id.parse::<Uuid>().ok())
                .is_none_or(|id| !ids.contains(&id.to_string()))
    }

    /// Whether the row is about a channel or category this reader cannot see.
    pub(super) fn hides(&self, action: &str, target: Option<&str>) -> bool {
        guarded(action) && self.outside(&self.visible, target)
    }

    /// Whether the row's overrides are ones this reader could not read on their own route.
    fn withholds(&self, action: &str, target: Option<&str>) -> bool {
        OVERRIDE_ACTIONS.contains(&action) && self.outside(&self.overrides, target)
    }

    /// Takes out of `entry`'s detail what this reader may not be told.
    pub(super) fn apply(&self, entry: &mut AdminChangeDto) {
        let hidden = self.hides(&entry.action, place(entry));
        let target = entry.target_id.as_deref();
        if hidden {
            let mut detail = Map::new();
            detail.insert("redacted".into(), Value::Bool(true));
            entry.detail = Value::Object(detail);
        } else if self.withholds(&entry.action, target)
            && let Value::Object(detail) = &mut entry.detail
        {
            for key in ["overwrites", "overwrites_omitted", "fields"] {
                detail.remove(key);
            }
            if let Some(Value::Object(params)) = detail.get_mut("params") {
                params.remove("kind");
                params.remove("id");
                if params.is_empty() {
                    detail.remove("params");
                }
            }
            detail.insert("overwrites_withheld".into(), Value::Bool(true));
        }
    }
}
