<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0157 - The server's database can be encrypted at rest

Status: accepted
Date: 2026-12-24

## Context

Whoever gets hold of a disk or a backup should not be able to read messages from it.
The sealed transport plan asks for the same as phase 3b.
A server may be started on demand, for each visit anew, so a key may not cost time at a start, and an encrypted server may not need a machine of its own.

## Decision

- The engine is SQLite3 Multiple Ciphers with ChaCha20-Poly1305 on every page, the one decision 0042 chose for the app.
  It is compiled in place of stock SQLite, the same version of it, for encrypted and plain databases alike.
  `vendor/libsqlite3-sys` is that swap: the bindings of the crate it replaces, and a build script.
- `SLIMM_DATABASE_SEALING=on` starts a new database encrypted and converts a plain one at the next start.
  It is off by default, and off never decrypts anything.
- The file says what it is, by its first bytes, and never a setting.
  A missing or wrong key stops the start; nothing falls back to a plain or an empty database.
- Each database has its own key: 32 bytes derived from the data key, one for `slimm.db` and one per module.
  They are random already, so the engine's password stretching is skipped.
- The data key must be kept outside the data volume before a database is encrypted, or the lock would come with its key.
  It comes from a file only the server can read or from an inherited descriptor, never from the environment.
  The server wipes its own text copies of it; the keys themselves stay in its memory while it runs.
- A program that starts the server on demand can hand the key over at every start.
- A database whose commits go to a second place starts encrypted; it is not converted while it has one.
- The key enters SQLite through its C interface, since sqlx logs statements.
- A rewrite (converting, going back, changing the key) builds a new file, checks it, and renames it over the old one.
- Changing the key seals the uploaded files again as well.
  The database remembers the key before, sealed with the new one, until no file needs it, so a change that was cut short stays readable and goes on at the next start.
- The copy made before an update (decision 0158) is encrypted under the same key.
  Turning encryption on deletes the copies anybody could read, at every start until none is left, and changing the key deletes all of them.
  Rewriting them was not worth it: the uploaded files are sealed anew with the key, so an older database would not fit them, and it would need room and time for each copy.
- The backup container still holds no key.
  It asks the running server for an encrypted snapshot and a small plain file of facts about media files.

## Considered

Measured in the shipped musl build, 200,000 messages, median of three rounds on a busy machine, milliseconds.

| | plain SQLite | ChaCha20 (chosen) | SQLCipher |
| --- | --- | --- | --- |
| Read 50 messages, p50 / p95 | 0.17 / 0.28 | 0.29 / 0.46 | 1.13 / 1.30 |
| Write a message, p50 / p95 | 0.11 / 0.29 | 0.22 / 0.47 | 0.89 / 1.55 |
| Search a common word, p50 / p95 | 0.12 / 0.50 | 0.13 / 0.78 | 0.25 / 0.95 |
| Open the database, p50 / p99 | 0.41 / 0.80 | 0.51 / 1.52 | 0.71 / 1.39 |
| Build an index that sorts on disk | 194 | 427 | 1050 |

The whole server, from its start to its first good `/healthz`, 30 runs each on a busy machine with a 22 MB database: 104 ms warm and 168 ms cold encrypted, against 90 and 130 before (medians), the slowest of all 226 ms.
An idle server takes 0.9 MB more memory, and the binary is 0.3 MB larger.

- SQLCipher is AES-CBC with an HMAC, three to four times the processor time here, and leaves temporary files plain.
- A file system layer of our own would be cryptography of our own, and nothing needed it.
- Encrypting the whole volume does not separate several servers on one machine.

## Consequences

- A changed or moved page does not open; an older copy of one put back in its place does, because nothing outside the file says which is the newest.
- The server may not open a database file with anything but SQLite while SQLite has it open: closing it again drops SQLite's locks, on plain databases too.
  `database_files_source_gate` counts every place that opens a file by hand.
- One damaged module database turns that module off and nothing else; what no key opens is named, and left only when the operator says so.
- Litestream reads the database with an SQLite of its own and cannot replicate an encrypted one; its container refuses to start.
  The 24 hours of replication the plan asked for are an open criterion.
- `sqlite3` cannot open an encrypted database; `slimm-server export-database` writes a plain copy.
- A lost data key now loses every message and not only the sealed secrets.
- Destroying every copy of the data key makes a Space and all its backups unreadable for good.
- The advisory check does not see the vendored crate; `docs/dependencies.md` says what to watch instead.
