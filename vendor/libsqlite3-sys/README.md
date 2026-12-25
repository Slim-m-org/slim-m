# libsqlite3-sys, with a cipher

This stands in for `libsqlite3-sys` 0.40.0 through `[patch.crates-io]` in the workspace's `Cargo.toml`, so sqlx and everything else links one SQLite that can encrypt its files.
The bindings (`src/`) are that crate's own, unchanged but for the three functions at the end of `src/lib.rs`.
The C source is not here: it comes from the `sqlite3mc-src` crate, which carries the release of [SQLite3 Multiple Ciphers](https://utelle.github.io/SQLite3MultipleCiphers/) byte for byte.
`build.rs` gives it the options the original gives its bundled SQLite.

Why this engine and not another: `docs/decisions/0157-encrypt-server-database.md`.

To update: sqlx names the `libsqlite3-sys` range it accepts.
Take that release's `src/` and `sqlite3/bindgen_bundled_version.rs`, set the version in `Cargo.toml` to it, and pick the `sqlite3mc-src` release that wraps the same SQLite version.
