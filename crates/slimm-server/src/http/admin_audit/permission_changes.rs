// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a permission write changed, handed from its handler to the log as a response extension.
//! Only ids and permission bits: no names, so a deleted account's stays gone.

use axum::Extension;
use serde::Serialize;
use uuid::Uuid;

use crate::permissions::Permissions;
use crate::store::{ChannelOverwrite, OverwriteBatchEntry};

/// How many changed targets one row keeps, so the detail stays under its size limit.
const MAX_CHANGES: usize = 36;

/// One target's allow and deny bits before and after a write.
#[derive(Clone, Serialize)]
pub struct Change {
    kind: String,
    id: String,
    was: [i64; 2],
    now: [i64; 2],
}

/// The targets whose overwrite a write really changed.
#[derive(Clone, Default)]
pub struct PermissionChanges {
    pub(super) changes: Vec<Change>,
    pub(super) omitted: usize,
}

type Pair = (Permissions, Permissions);

const NOTHING: Pair = (Permissions::NONE, Permissions::NONE);

impl PermissionChanges {
    /// Adds one target's change; a write that left its bits as they were adds nothing.
    pub(crate) fn add(&mut self, kind: &str, id: Uuid, was: Option<Pair>, now: Pair) {
        let was = was.unwrap_or(NOTHING);
        if was == now {
            return;
        }
        if self.changes.len() >= MAX_CHANGES {
            self.omitted += 1;
            return;
        }
        self.changes.push(Change {
            kind: kind.to_owned(),
            id: id.to_string(),
            was: [was.0.bits(), was.1.bits()],
            now: [now.0.bits(), now.1.bits()],
        });
    }

    /// Every difference between two reads of one channel's or category's overwrites.
    pub(crate) fn between(before: &[ChannelOverwrite], after: &[ChannelOverwrite]) -> Self {
        let find = |list: &[ChannelOverwrite], o: &ChannelOverwrite| {
            list.iter()
                .find(|p| p.target_type == o.target_type && p.target_id == o.target_id)
                .map(|p| (p.allow, p.deny))
        };
        let mut out = Self::default();
        for o in after {
            out.add(
                &o.target_type,
                o.target_id,
                find(before, o),
                (o.allow, o.deny),
            );
        }
        for o in before {
            if find(after, o).is_none() {
                out.add(
                    &o.target_type,
                    o.target_id,
                    Some((o.allow, o.deny)),
                    NOTHING,
                );
            }
        }
        out
    }

    /// The changes a batch makes, from each entry's earlier pair.
    pub(crate) fn of_batch(entries: &[OverwriteBatchEntry], was: &[Pair]) -> Self {
        let mut out = Self::default();
        for (entry, was) in entries.iter().zip(was) {
            out.add(
                entry.target_type,
                entry.target_id,
                Some(*was),
                (entry.allow, entry.deny),
            );
        }
        out
    }

    /// The response part a handler returns to have these written with its row.
    pub(crate) fn recorded(self) -> Extension<Self> {
        Extension(self)
    }
}
