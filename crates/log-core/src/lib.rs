// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Keeps every confirmed change of a Space in two places, as state machines without disk, network,
//! clock, thread or chance: events go in, actions come out.
#![forbid(unsafe_code)]

mod chain;
mod clock;
mod copy;
mod files;
mod home;
mod ids;
mod log;
mod numbers;
mod opening;
mod places;
mod rules;
mod space;
mod tail;
mod takeover;
mod version;
mod walk;

pub use chain::{Chain, Heap};
pub use clock::Moment;
pub use copy::{COPY_PUT_EVERY, COPY_WAIT_LIMIT, Copy, CopyAct, CopyDisk, CopyEvent, CopyReach};
pub use files::{DROPS_AT_ONCE, FileAnswer, FileAsk, FileReply, FileSay, Part, Stored};
pub use home::{
    AGAIN_EVERY, Home, HomeAct, HomeEvent, LOST_AFTER, OPEN_PATIENCE, PUT_EVERY, Place,
    SILENT_AFTER, StoreHas, StoreSays, TAIL_LIMIT,
};
pub use ids::{
    BadName, DbFile, Epoch, FileId, Hex16, HostId, Position, Run, ServerVersion, Sha256, SpaceId,
    by_file,
};
pub use log::{LogAnswer, LogFrame, LogReply, Mark, Note, PART_LIMIT, Record};
pub use numbers::Numbers;
pub use opening::{
    CopierToSpace, FileAtHome, FilePlan, Open, OpenAnswer, OpenReply, SpaceToCopier, Trust,
};
pub use places::{
    AtRest, CopyObeys, CopyPlace, Head, Obeys, OldHome, Orders, Stores, TakeOrders, TrialHead,
    Writer,
};
pub use rules::Rule;
#[cfg(feature = "broken-rules")]
pub use rules::broken;
pub use space::{DiskStep, REBASE_AFTER, REFUSE_AFTER, RunStart, Space, SpaceAct, SpaceEvent, Why};
pub use tail::{Begin, Tail};
pub use takeover::{BROKEN_AFTER, OwnFiles, TakeAct, TakeEvent, TakeOver, Taken};
pub use version::Version;
pub use walk::{Entry, Misfit, Parts, Standing, Step, Walk};

/// Milliseconds: a length of time, or on the wire Unix time. The machines never see the latter.
pub type Millis = i64;
