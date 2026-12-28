// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where each module's data file lives (decision 0091, `data.store`).

use std::path::PathBuf;
use std::sync::Arc;

use super::Store;
use crate::db::leftovers::plain_copies;
use crate::module_runtime::ModuleKeys;

impl Store {
    /// The same store keeping module data files in `dir`.
    pub fn with_modules_dir(mut self, dir: PathBuf) -> Self {
        self.modules_dir = Some(Arc::new(dir));
        self
    }

    /// The configured modules directory, or a `modules` directory beside the database file.
    pub fn modules_dir(&self) -> PathBuf {
        if let Some(dir) = &self.modules_dir {
            return dir.as_ref().clone();
        }
        let database = self.pool.connect_options().get_filename().to_path_buf();
        database
            .parent()
            .map_or_else(|| PathBuf::from("modules"), |p| p.join("modules"))
    }

    /// The same store encrypting module data files, which a server does exactly when its main
    /// database is encrypted.
    pub fn with_encrypted_modules(mut self, encrypted: bool) -> Self {
        self.encrypted_modules = encrypted;
        self
    }

    /// The same store knowing which modules' data could not be used at the start.
    pub fn with_modules_off(mut self, ids: Vec<String>) -> Self {
        self.modules_off = Arc::new(ids);
        self
    }

    /// What the operator should know about the database files, by alert subject.
    pub(super) fn database_file_problems(&self) -> Vec<(&'static str, String)> {
        let mut found = Vec::new();
        // One that was deleted or removed with its module since is no problem any more.
        let file = |id: &&String| self.modules_dir().join(format!("{id}.db")).exists();
        let off: Vec<_> = self.modules_off.iter().filter(file).cloned().collect();
        if !off.is_empty() {
            found.push((
                "module_data_unreadable",
                format!(
                    "These modules cannot use their data, because the file is damaged or could not \
                     be encrypted: {}. Everything else runs. The server log says why. Restore the \
                     file from a backup and restart the server, or remove the module with its data.",
                    off.join(", ")
                ),
            ));
        }
        let database = self.pool.connect_options().get_filename().to_path_buf();
        let copies = match self.encrypted_modules {
            true => plain_copies(&database, &self.modules_dir()),
            false => Vec::new(),
        };
        if !copies.is_empty() {
            let names: Vec<_> = copies
                .iter()
                .map(|path| path.display().to_string())
                .collect();
            found.push((
                "plain_copies",
                format!(
                    "The database is encrypted, but anyone with the disk can read these copies \
                     beside it: {}. Delete them once you no longer need them.",
                    names.join(", ")
                ),
            ));
        }
        found
    }

    /// The keys of the module data files, when those are encrypted.
    pub fn module_keys(&self) -> Option<ModuleKeys> {
        self.encrypted_modules
            .then(|| ModuleKeys::new(self.data_key.clone()))
    }
}
