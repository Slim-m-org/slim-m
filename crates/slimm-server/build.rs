// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deflates the larger texts the server embeds, which `src/packed.rs` inflates on first use.
//!
//! The migrations are packed as one stream with a table beside it, read the way
//! `sqlx::migrate!` reads the folder; `db/migrations.rs` holds the two equal.

use std::env;
use std::fmt::Write as _;
use std::fs;
use std::io::Write as _;
use std::path::{Path, PathBuf};

use flate2::{Compression, write::ZlibEncoder};

const EMBEDDED: [&str; 5] = [
    "src/canvas_render/fonts/IBMPlexSans-Regular.ttf",
    "src/emoji/builtin_names.txt",
    "src/http/picker_shortcodes.txt",
    "src/http/picker_vs16_forms.txt",
    "src/identity_wordlist.txt",
];

fn main() {
    let out = PathBuf::from(env::var_os("OUT_DIR").expect("cargo sets OUT_DIR"));
    println!("cargo:rerun-if-changed=build.rs");
    for path in EMBEDDED {
        println!("cargo:rerun-if-changed={path}");
        let name = Path::new(path).file_name().expect("a file name");
        let bytes = fs::read(path).unwrap_or_else(|error| panic!("read {path}: {error}"));
        pack(&out.join(name).with_added_extension("z"), &bytes);
    }
    pack_migrations(&out);
}

fn pack(to: &Path, bytes: &[u8]) {
    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::best());
    encoder.write_all(bytes).expect("deflate into memory");
    let packed = encoder.finish().expect("deflate into memory");
    fs::write(to, packed).unwrap_or_else(|error| panic!("write {}: {error}", to.display()));
}

fn pack_migrations(out: &Path) {
    println!("cargo:rerun-if-changed=migrations");
    let mut found = Vec::new();
    for entry in fs::read_dir("migrations").expect("read migrations") {
        let path = entry.expect("read migrations").path();
        let name = path.file_name().and_then(|name| name.to_str());
        let Some(name) = name.filter(|name| name.ends_with(".sql")) else {
            continue;
        };
        assert!(
            !name.ends_with(".up.sql") && !name.ends_with(".down.sql"),
            "{name}: reversible migrations are not packed yet"
        );
        let (version, rest) = name
            .split_once('_')
            .unwrap_or_else(|| panic!("{name}: expected <version>_<description>.sql"));
        let version: i64 = version.parse().expect("a numeric migration version");
        let description = rest.trim_end_matches(".sql").replace('_', " ");
        let sql = fs::read_to_string(&path).expect("read a migration");
        found.push((version, description, sql));
    }
    found.sort();

    let mut table = String::from("&[\n");
    let mut all = String::new();
    for (version, description, sql) in found {
        let no_tx = sql.starts_with("-- no-transaction");
        writeln!(
            table,
            "({version}, {description:?}, {no_tx}, {}),",
            sql.len()
        )
        .expect("write into memory");
        all.push_str(&sql);
    }
    table.push_str("]\n");
    fs::write(out.join("migrations.rs"), table).expect("write the migration table");
    pack(&out.join("migrations.sql.z"), all.as_bytes());
}
