//! Compiles SQLite3 Multiple Ciphers with the options libsqlite3-sys 0.40.0 gives its bundled SQLite.

use std::env;

const OPTIONS: &[&str] = &[
    "SQLITE_CORE",
    "SQLITE_DEFAULT_FOREIGN_KEYS=1",
    "SQLITE_ENABLE_API_ARMOR",
    "SQLITE_ENABLE_COLUMN_METADATA",
    "SQLITE_ENABLE_DBSTAT_VTAB",
    "SQLITE_ENABLE_FTS3",
    "SQLITE_ENABLE_FTS3_PARENTHESIS",
    "SQLITE_ENABLE_FTS5",
    "SQLITE_ENABLE_JSON1",
    "SQLITE_ENABLE_LOAD_EXTENSION=1",
    "SQLITE_ENABLE_RTREE",
    "SQLITE_ENABLE_STAT4",
    "SQLITE_SOUNDEX",
    "SQLITE_THREADSAFE=1",
    "SQLITE_USE_URI",
    "HAVE_USLEEP=1",
    "HAVE_ISNAN",
    "HAVE_LOCALTIME_R",
    "_POSIX_THREAD_SAFE_FUNCTIONS",
    // Sorting goes to disk as in plain SQLite, not to memory: those files are encrypted here.
    "SQLITE_TEMP_STORE=1",
    "SQLITE3MC_ENCRYPT_TEMP_FILES=1",
    // ChaCha20-Poly1305 is the cipher used. AES-256-CBC stays compiled in: 2.8.0 does not compile without any AES.
    "CODEC_TYPE=CODEC_TYPE_CHACHA20",
    "HAVE_CIPHER_AES_128_CBC=0",
    "HAVE_CIPHER_SQLCIPHER=0",
    "HAVE_CIPHER_RC4=0",
    "HAVE_CIPHER_ASCON128=0",
    "HAVE_CIPHER_AEGIS=0",
    "HAVE_CIPHER_AES256GCM=0",
];

fn main() {
    let dir = sqlite3mc_src::source_dir();
    let mut build = cc::Build::new();
    build
        .file(dir.join(sqlite3mc_src::SOURCE_FILE))
        .warnings(false);
    for option in OPTIONS {
        build.flag(format!("-D{option}"));
    }
    if cfg!(feature = "unlock_notify") {
        build.flag("-DSQLITE_ENABLE_UNLOCK_NOTIFY");
    }
    println!("cargo:rerun-if-env-changed=LIBSQLITE3_FLAGS");
    for flag in env::var("LIBSQLITE3_FLAGS")
        .unwrap_or_default()
        .split_whitespace()
    {
        assert!(
            flag.starts_with("-D") || flag.starts_with("-U"),
            "LIBSQLITE3_FLAGS takes -D and -U only, not {flag}"
        );
        build.flag(flag);
    }
    build.compile("sqlite3");
    println!("cargo:include={}", dir.display());
}
