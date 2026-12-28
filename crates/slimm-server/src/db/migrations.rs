// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The schema's migrations, embedded deflated: as plain text their SQL and its comments are 366 kB.

use std::borrow::Cow;

use sqlx::migrate::{Migration, MigrationType, Migrator};
use sqlx::{AssertSqlSafe, SqlSafeStr as _};

use crate::packed::packed_text;

/// Version, description, whether it runs outside a transaction, and its length in the stream.
const TABLE: &[(i64, &str, bool, usize)] = include!(concat!(env!("OUT_DIR"), "/migrations.rs"));

/// What `sqlx::migrate!("./migrations")` would hold, checksums included.
pub(super) fn migrator() -> Migrator {
    let all = packed_text!("migrations.sql");
    let mut rest = all.as_str();
    let migrations = TABLE
        .iter()
        .map(|&(version, description, no_tx, length)| {
            let (sql, after) = rest.split_at(length);
            rest = after;
            Migration::new(
                version,
                Cow::Borrowed(description),
                MigrationType::Simple,
                AssertSqlSafe(sql.to_owned()).into_sql_str(),
                no_tx,
            )
        })
        .collect();
    Migrator::with_migrations(migrations)
}

#[cfg(test)]
mod tests {
    #[test]
    fn packed_migrations_are_what_sqlx_reads_from_the_folder() {
        let read = sqlx::migrate!("./migrations");
        let packed = super::migrator();
        assert_eq!(packed.migrations.len(), read.migrations.len());
        for (ours, theirs) in packed.iter().zip(read.iter()) {
            assert_eq!(ours.version, theirs.version);
            assert_eq!(ours.description, theirs.description, "{}", ours.version);
            assert_eq!(
                ours.migration_type, theirs.migration_type,
                "{}",
                ours.version
            );
            assert_eq!(ours.no_tx, theirs.no_tx, "{}", ours.version);
            assert_eq!(ours.sql.as_str(), theirs.sql.as_str(), "{}", ours.version);
            assert_eq!(ours.checksum, theirs.checksum, "{}", ours.version);
        }
    }
}
