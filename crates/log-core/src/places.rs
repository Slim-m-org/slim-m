// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which hosts hold a Space, held it before, and how far each of them is.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::{DbFile, Epoch, FileAtHome, HostId, Mark, Position, Run, ServerVersion, SpaceId};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OldHome {
    pub host: HostId,
    /// Its mark is `<store>/closed/<host>/<generation>`.
    pub generation: u64,
    /// The whole host was declared lost: it is closed by the mark in the store and not asked.
    pub lost: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Writer {
    pub host: HostId,
    pub generation: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CopyPlace {
    pub host: HostId,
    /// The `change` of the lease that put it in. A host that comes back gets a new one, and answers for another number are thrown away.
    pub since: u64,
    /// Whether its answer is required. Set only after it said `level`.
    pub counts: bool,
}

/// The lease the copier of the home acts on, and how far its copies are.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Obeys {
    pub epoch: Epoch,
    pub change: u64,
    /// The last confirmed commit, never inside a trial, and never what a run brought before its `start`.
    /// Missing until this copier saw one confirmed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub head: Option<Position>,
    pub copies: Vec<CopyObeys>,
    /// The store of this lease has everything that was ever confirmed.
    #[serde(default)]
    pub store_has_all: bool,
    /// The same by the word of a copy too. It says when a Space that sleeps is safe without any host;
    /// no copy may be taken away for it. False also while nobody knows it, as after a restart.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub is_stored: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CopyObeys {
    pub host: HostId,
    pub since: u64,
    pub counts: bool,
    /// Has everything that was ever confirmed. Judged by the home, never by the copy: false after a
    /// restart of the copier until every counting copy has answered and the home's marks equal the highest head.
    pub has_all: bool,
}

/// How far somebody holds a Space. `head` and `files` are those of the last run that counts.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Head {
    pub space: SpaceId,
    pub since: u64,
    pub head: Position,
    pub highest_run: Run,
    pub files: BTreeMap<DbFile, Mark>,
    /// What was deleted since the last `start`, each with its `gone` record.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub gone: BTreeMap<DbFile, Position>,
    /// The newest one that is completely in the store. With it control shortens `writers` in the lease.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub snapshot: Option<Position>,
    /// The head of a trial that no normal start has gone on after.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trial: Option<TrialHead>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrialHead {
    pub head: Position,
    pub version: ServerVersion,
    pub files: BTreeMap<DbFile, Mark>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub gone: BTreeMap<DbFile, Position>,
}

/// What of a lease the log needs to know.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Orders {
    pub epoch: Epoch,
    pub change: u64,
    pub stores: Stores,
    pub copies: Vec<CopyPlace>,
}

/// The stores of a lease, by number.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Stores {
    /// The one that confirms.
    pub now: u64,
    /// Those in which a home that has not heard of `now` may still confirm. Control strikes one out
    /// when the home obeys a lease with `now` and somebody else than the home has everything
    /// without it, or when it is gone for good.
    pub before: Vec<u64>,
}

impl Stores {
    pub fn all(&self) -> impl Iterator<Item = u64> {
        std::iter::once(self.now).chain(self.before.iter().copied())
    }
}

/// What lies on the disk of an old home that began anew and does not know what was confirmed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AtRest {
    /// The last level run, and its epoch.
    pub epoch: Epoch,
    pub level: Run,
    /// As the next normal start would find and report them in [`crate::Open`].
    pub files: BTreeMap<DbFile, FileAtHome>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub gone: BTreeMap<DbFile, Position>,
}

/// What a host needs to know of the lease that makes it the home.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TakeOrders {
    pub epoch: Epoch,
    pub stores: Stores,
    pub from: Vec<OldHome>,
    /// The highest [`Obeys::head`] that control ever heard for this Space. Whoever takes over with
    /// less has not found everything.
    pub head: Option<Position>,
    /// A person has seen that something is missing and wants the best that there is.
    pub takes_less: bool,
}
