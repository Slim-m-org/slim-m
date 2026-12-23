// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Hides what an audit row says about a channel or category its reader cannot see.
//!
//! The log is read with MANAGE_SERVER, which does not reveal a private channel (decision 0011), so a
//! row about one keeps its action and target and loses the name, fields and overwrite parameters.

use std::collections::{HashMap, HashSet};

use serde_json::{Map, Value};

use super::AdminChangeDto;
use crate::http::AppState;
use crate::http::category_sight::CategorySight;
use crate::http::error::ApiError;
use crate::ids::{ChannelCategoryId, ChannelId, UserId};
use crate::permissions::Permissions;

enum Subject {
    Channel(ChannelId),
    Category(ChannelCategoryId),
    Unparseable,
}

fn subject_of(action: &str, target: Option<&str>) -> Option<Subject> {
    let parse = |target: Option<&str>| target.and_then(|id| id.parse().ok());
    if action.starts_with("channel.") {
        Some(parse(target).map_or(Subject::Unparseable, |id| Subject::Channel(ChannelId(id))))
    } else if action.starts_with("category.") {
        Some(parse(target).map_or(Subject::Unparseable, |id| {
            Subject::Category(ChannelCategoryId(id))
        }))
    } else {
        None
    }
}

/// What one reader may see, remembered so a long scan asks once per channel.
pub(super) struct Sight {
    reader: UserId,
    everything: bool,
    channels: HashMap<ChannelId, bool>,
    categories: Option<HashSet<ChannelCategoryId>>,
}

impl Sight {
    pub(super) async fn of(state: &AppState, reader: UserId) -> Result<Self, ApiError> {
        let base = state.store.base_permissions(reader).await?;
        Ok(Self {
            reader,
            everything: base.contains(Permissions::ADMINISTRATOR),
            channels: HashMap::new(),
            categories: None,
        })
    }

    /// Whether the row is about a channel or category this reader cannot see.
    pub(super) async fn hides(
        &mut self,
        state: &AppState,
        action: &str,
        target: Option<&str>,
    ) -> Result<bool, ApiError> {
        if self.everything {
            return Ok(false);
        }
        Ok(match subject_of(action, target) {
            None => false,
            Some(Subject::Unparseable) => true,
            Some(Subject::Channel(id)) => match self.channels.get(&id) {
                Some(&hidden) => hidden,
                None => {
                    let hidden = !state
                        .store
                        .viewed_channel_before_delete(self.reader, id)
                        .await?;
                    self.channels.insert(id, hidden);
                    hidden
                }
            },
            Some(Subject::Category(id)) => {
                if self.categories.is_none() {
                    self.categories = Some(CategorySight::of(state, self.reader).await?.listed);
                }
                !self.categories.as_ref().is_some_and(|c| c.contains(&id))
            }
        })
    }

    /// Replaces a hidden row's detail.
    pub(super) fn redact(&self, entry: &mut AdminChangeDto) {
        let mut detail = Map::new();
        detail.insert("redacted".into(), Value::Bool(true));
        entry.detail = Value::Object(detail);
    }
}
