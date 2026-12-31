# tracing, without its `log` records

This stands in for `tracing` 0.1.44 through `[patch.crates-io]` in the workspace's `Cargo.toml`.
It is that crate's own `src/` with one change, which took about 430 KB off the server's binary.

With the `log` feature, which `sqlx` and `axum` ask for, every `tracing` macro also carries code that makes a record for the `log` crate.
That code runs only while no `tracing` subscriber has ever been set.
The server sets its subscriber before it logs anything, and no logger for `log` exists before that, so the records never had a reader.

The change: `feature = "log"` in `src/` reads `feature = "log-records"`, which `Cargo.toml` does not declare.
The other direction is untouched: what crates write through `log` still reaches the server's log through `tracing-subscriber`.

To update: copy the `src/` and `LICENSE` of the new release over this folder, run `sed -i 's/feature = "log"/feature = "log-records"/g' src/*.rs`, and set the version and dependencies in `Cargo.toml` to that release's.
The advisory check only sees crates from the registry, so look at RustSec's page for `tracing` when a logging problem comes up.
