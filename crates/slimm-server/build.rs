// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deflates the larger texts the server embeds, which `src/packed.rs` inflates on first use.
//!
//! The migrations are packed as one stream with a table beside it, read the way
//! `sqlx::migrate!` reads the folder; `db/migrations.rs` holds the two equal.

use std::collections::HashMap;
use std::env;
use std::fmt::Write as _;
use std::fs;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::Command;

use flate2::{Compression, write::ZlibEncoder};

const EMBEDDED: [&str; 5] = [
    "src/canvas_render/fonts/IBMPlexSans-Regular.ttf",
    "src/emoji/builtin_names.txt",
    "src/http/picker_shortcodes.txt",
    "src/http/picker_vs16_forms.txt",
    "src/identity_wordlist.txt",
];

fn main() {
    fold_equal_functions();
    let out = PathBuf::from(env::var_os("OUT_DIR").expect("cargo sets OUT_DIR"));
    println!("cargo:rerun-if-changed=build.rs");
    for path in EMBEDDED {
        println!("cargo:rerun-if-changed={path}");
        let name = Path::new(path).file_name().expect("a file name");
        let bytes = fs::read(path).unwrap_or_else(|error| panic!("read {path}: {error}"));
        pack(&out.join(name).with_added_extension("z"), &bytes);
    }
    pack_migrations(&out);
    pack_time_zones(&out);
}

/// Has the linker keep one copy of functions that compiled to the same bytes, in Linux release builds.
///
/// GNU ld cannot, so this names the `lld` that rustup's toolchains bring.
fn fold_equal_functions() {
    let var = |name| env::var(name).unwrap_or_default();
    if var("PROFILE") != "release" || var("CARGO_CFG_TARGET_OS") != "linux" {
        return;
    }
    let asked = Command::new(var("RUSTC"))
        .args(["--print", "sysroot"])
        .output();
    let sysroot = String::from_utf8(asked.expect("run rustc").stdout).expect("a path in UTF-8");
    let tools = Path::new(sysroot.trim())
        .join("lib/rustlib")
        .join(var("HOST"));
    let lld = tools.join("bin/gcc-ld");
    if !lld.is_dir() {
        println!("cargo:warning=no lld in this Rust toolchain, so the program is 0.3 MB larger");
        return;
    }
    for arg in [
        &format!("-B{}", lld.display()),
        "-fuse-ld=lld",
        "-Wl,--icf=all",
    ] {
        println!("cargo:rustc-link-arg-bins={arg}");
    }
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

/// The IANA time zones as `src/time_zones.rs` reads them: the rules one after the other, each kept
/// once, and lines of a zone's name with where its rules start and end.
fn pack_time_zones(out: &Path) {
    let mut lines = String::new();
    let mut all = Vec::new();
    let mut placed = HashMap::new();
    for name in jiff_tzdb::available() {
        let (name, rules) = jiff_tzdb::get(name).expect("a zone the crate lists");
        let start = *placed.entry(rules).or_insert_with(|| {
            all.extend_from_slice(rules);
            all.len() - rules.len()
        });
        writeln!(lines, "{name} {start} {}", start + rules.len()).expect("write into memory");
    }
    pack(&out.join("time_zones.txt.z"), lines.as_bytes());
    pack(&out.join("time_zones.bin.z"), &all);
}
