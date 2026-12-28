// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The module host: the one place slim executes module code, under strict
//! resource limits (decision 0021). A module imports nothing unless an admin
//! approved a host capability (decision 0023); the ABI is in
//! docs/internals.md.

mod capabilities;
mod compiled;
mod contracts;
mod data;
mod data_file;
mod data_migrate;
mod data_purge;
mod data_rows;
mod data_schema;
mod data_sql;
mod data_sql_write;
mod data_sqlite;
mod gate;
mod host;
mod kv;
mod limits;
mod log_read;
mod net;
mod post;
mod sliced;

#[doc(hidden)]
pub use crate::net_guard::treat_loopback_as_lan_for_tests;
pub use capabilities::CapabilitySurface;
pub use contracts::{
    ADDON_API, EVENT_CONTRACT, INTERCEPTOR_CONTRACT, PERMISSION_HOOK_CONTRACT, SLOT_CONTRACT,
    check_compatible,
};
pub use data::{DataBackend, DataError, Outcome};
pub use data_file::ModuleKeys;
pub use data_purge::purge_member;
pub use data_schema::{DataSchema, validate as validate_data_schema};
pub use data_sql::{Bind, Shape, Statement};
pub use data_sqlite::{SqliteData, valid_file_id};
pub use gate::RunLane;
pub(crate) use gate::{HOOK_QUEUE_WAIT, hook_share};
pub use host::{ModuleHost, RunError};
pub use kv::{InMemoryKv, KvBackend, KvError, MAX_ENTRIES, MAX_TOTAL_BYTES};
pub use limits::{
    MAX_FETCH_MS, MAX_FUEL, MAX_MEMORY_MB, MAX_RESPONSE_BYTES, MAX_WALL_MS,
    NET_FETCH_WALL_FLOOR_MS, RunLimits,
};
pub use log_read::{LogBackend, LogError, LogPage, MAX_ROWS as MAX_LOG_ROWS, VoiceSessionRow};
pub use net::{
    FetchRefused, FetchRequest, FetchResponse, HttpFetcher, MAX_RESPONSE_BODY_BYTES, NoSecrets,
    SecretSource, host_allowed, parse_with_secrets,
};
pub use post::{MessagePoster, PostRefused};

#[cfg(test)]
mod tests;

#[cfg(test)]
mod tests_fixtures;

#[cfg(test)]
mod tests_host_answer;

#[cfg(test)]
mod tests_limits;

#[cfg(test)]
mod tests_lazy;

#[cfg(test)]
mod tests_shutdown;

#[cfg(test)]
mod tests_stack;
