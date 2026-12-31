// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The [`Store`] handle: what every feature module of the store reads and writes through.

use std::sync::Arc;

use sqlx::SqlitePool;

use super::{
    KeyOrigin, canvas_op_clock, deployment_identity, discord, discord_link, loose_writes, messages,
    modules, names_of_others, pool_access,
};
use crate::alarm::Alarms;

/// The persistence layer over one embedded SQLite database.
#[derive(Clone)]
pub struct Store {
    /// For reading only: SQLite refuses a write on these connections.
    pub(super) pool: SqlitePool,
    /// The one connection for everything that writes, first come first served; see [`pool_access`].
    pub(super) writer: SqlitePool,
    pub(super) folder: SqlitePool,
    pub(super) loosened: loose_writes::Loosened,
    pub(super) judging: pool_access::Judging,
    /// Backs [`canvas_op_clock::Store::now_ms_unique`]. `Arc`-shared so every
    /// clone of one `Store` sees the same clock, and fresh on every new
    /// `Store` - which is what makes it fresh on every process restart too,
    /// since a restart constructs a brand new one rather than reusing state
    /// that outlived the process. See that method's own doc for why a fresh,
    /// unseeded clock is the exact gap the seeding step closes.
    pub(super) canvas_op_clock: Arc<canvas_op_clock::CanvasOpClock>,
    /// Seals the secrets read back later (two-factor). A bare [`Store::new`] holds a throwaway
    /// key, so a process that should keep them must call [`Store::with_data_key`].
    pub(super) data_key: Arc<crate::data_key::DataKey>,
    /// Where that key came from; absent on a store that never loaded one.
    pub(super) key_origin: Option<Arc<KeyOrigin>>,
    /// Where module data files live; see [`Store::modules_dir`].
    pub(super) modules_dir: Option<Arc<std::path::PathBuf>>,
    pub(super) encrypted_modules: bool,
    /// Modules whose data file could not be used at the start, for the alert about them.
    pub(super) modules_off: Arc<Vec<String>>,
    /// Where profile pictures live; only the start gate reads it, to try the key on a sealed one.
    pub(super) avatars_dir: Option<Arc<std::path::PathBuf>>,
    /// Bumped by every change to what modules are installed or hooked; see [`Store::module_epoch`].
    pub(super) module_epoch: Arc<std::sync::atomic::AtomicU64>,
    /// Bumped after every commit that links an attachment to a message; see [`Store::attachment_link_epoch`].
    pub(super) attachment_link_epoch: Arc<std::sync::atomic::AtomicU64>,
    pub(super) derived_keys: Arc<deployment_identity::DerivedKeys>,
    /// See [`modules::module_senders`].
    pub(super) module_senders: Arc<modules::module_senders::ModuleSenders>,
    pub(super) discord_numbers: Arc<discord::ids::Numbers>,
    pub(super) taken_names: Arc<names_of_others::TakenNames>,
    pub(super) discord_commands: Arc<discord::commands::CommandList>,
    pub(super) seen_bot_marks: Arc<messages::SeenBotMarks>,
    pub(super) seen_discord_link: Arc<discord_link::SeenLink>,
    /// Rung by the writes that give a sleeping sweep something to do.
    pub(crate) alarms: Alarms,
}

impl Store {
    /// A store on the database `pool` is open on, with connections of its own made as that pool
    /// makes them.
    pub fn new(pool: SqlitePool) -> Self {
        let pools = pool_access::split(&pool);
        Self {
            pool: pools.readers,
            writer: pools.writer,
            folder: pools.folder,
            loosened: pools.loosened,
            judging: pool_access::Judging::default(),
            canvas_op_clock: Arc::default(),
            data_key: Arc::new(crate::data_key::DataKey::ephemeral()),
            key_origin: None,
            modules_dir: None,
            encrypted_modules: false,
            modules_off: Arc::default(),
            avatars_dir: None,
            module_epoch: Arc::default(),
            attachment_link_epoch: Arc::default(),
            derived_keys: Arc::default(),
            module_senders: Arc::default(),
            discord_numbers: Arc::default(),
            taken_names: Arc::default(),
            discord_commands: Arc::default(),
            seen_bot_marks: Arc::default(),
            seen_discord_link: Arc::default(),
            alarms: Alarms::default(),
        }
    }

    /// The same store sealing secrets with `key`.
    pub fn with_data_key(mut self, key: crate::data_key::DataKey) -> Self {
        self.data_key = Arc::new(key);
        self
    }

    /// The subkeys that seal blobs at rest, derived from the data key.
    pub fn blob_keys(&self) -> crate::media::sealed_blob::BlobKeys {
        crate::media::sealed_blob::BlobKeys::derive(&self.data_key)
    }
}
