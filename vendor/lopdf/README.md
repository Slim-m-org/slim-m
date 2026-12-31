# lopdf, with two tables in place of large code

This stands in for `lopdf` 0.42.0 through `[patch.crates-io]` in the workspace's `Cargo.toml`.
It is that crate's own `src/` with two changes, which took about half a megabyte off the server's binary and change no result:

- `src/encodings/glyphnames.rs`: `Glyph::from_name` looks the 4,281 glyph names up in a map that is made on first use.
  The original is one `match` over all of them, which compiles to 444 KB of compares.
- `src/encodings/utf16.rs`: big-endian UTF-16 is decoded by the standard library.
  The original calls `encoding_rs`, which brings the tables of every Chinese, Japanese and Korean encoding with it.

`src/lib.rs` no longer includes the original's README, and the optional features are not in `Cargo.toml`, since the server uses none.
The original's own tests need files that are not in the published crate, so they do not run here.

To update: copy the `src/` and `LICENSE` of the new release over this folder, make the two changes again, and set the version and dependencies in `Cargo.toml` to that release's.
The advisory check only sees crates from the registry, so look at RustSec's page for `lopdf` when a PDF problem comes up.
If a release looks the names up in a table itself, this folder can go.
