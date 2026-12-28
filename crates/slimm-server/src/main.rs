// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! slim-m home server binary. All logic lives in the `slimm_server` library;
//! this only picks which entry point an invocation asked for.

use std::io::Write;

/// musl's own allocator cost the shipped image about three times glibc's CPU
/// per delivered message; see docs/dependencies.md for the measurement.
#[global_allocator]
static ALLOCATOR: tikv_jemallocator::Jemalloc = tikv_jemallocator::Jemalloc;

/// Hands a burst's freed pages back to the system within about a second
/// instead of jemalloc's default ten. Few arenas and small thread caches keep an
/// idle server small on a machine with many cores; see docs/dependencies.md.
#[unsafe(export_name = "_rjem_malloc_conf")]
pub static MALLOC_CONF: &[u8; 113] =
    b"background_thread:true,narenas:2,tcache_max:4096,lg_tcache_nslots_mul:-1,\
      dirty_decay_ms:1000,muzzy_decay_ms:1000\0";

const USAGE: &str = "usage: slimm-server [--healthcheck | import-emoji <directory> | clear-totp <username> | \
     export-data-key | check-data-key --db <path> --key-file <path> [--media-dir <path>] | \
     open-damaged <file> [--key-file <path>] | unseal-database | export-database <file> | \
     change-data-key --new-key-file <path> [--leave-unreadable] | portal-links <YYYY-MM-DD>]";

fn main() -> anyhow::Result<()> {
    // First, so no secret is in memory yet; the PDF worker takes this path too.
    if let Err(error) = slimm_server::crash_dumps::refuse_unless_asked() {
        let _ = writeln!(std::io::stderr(), "could not turn crash dumps off: {error}");
    }
    // Before any runtime exists: the PDF worker lives under a tight address-space limit.
    if std::env::args().nth(1).as_deref() == Some(slimm_server::PDF_WORKER_ARG) {
        return slimm_server::run_pdf_worker();
    }
    tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?
        .block_on(serve())
}

async fn serve() -> anyhow::Result<()> {
    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        // No arguments is the server itself, which is how the container image
        // runs it: the Dockerfile sets an ENTRYPOINT and no CMD.
        None => slimm_server::run().await,
        // `--healthcheck` is how the distroless container image checks liveness.
        Some("--healthcheck") => slimm_server::healthcheck().await,
        Some("import-emoji") => match args.next() {
            Some(dir) => slimm_server::import_emoji(std::path::Path::new(&dir)).await,
            None => anyhow::bail!("import-emoji needs a directory\n{USAGE}"),
        },
        Some("clear-totp") => match args.next() {
            Some(username) => slimm_server::clear_totp(&username).await,
            None => anyhow::bail!("clear-totp needs a username\n{USAGE}"),
        },
        Some("export-data-key") => slimm_server::export_data_key().await,
        Some("check-data-key") => {
            let (db, key_file, media_dir) = check_data_key_flags(args)?;
            slimm_server::check_data_key(slimm_server::KeyCheck {
                db: &db,
                key_file: &key_file,
                media_dir: media_dir.as_deref(),
            })
            .await
        }
        Some("open-damaged") => {
            let (file, key_file) = open_damaged_args(args)?;
            slimm_server::open_damaged(&file, key_file.as_deref()).await
        }
        Some("unseal-database") => slimm_server::unseal_database().await,
        Some("export-database") => match args.next() {
            Some(target) => slimm_server::export_database(&target).await,
            None => anyhow::bail!("export-database needs the file to write\n{USAGE}"),
        },
        Some("change-data-key") => match (args.next().as_deref(), args.next(), args.next()) {
            (Some("--new-key-file"), Some(file), None) => {
                slimm_server::change_data_key(&file, false).await
            }
            (Some("--new-key-file"), Some(file), Some(flag)) if flag == "--leave-unreadable" => {
                slimm_server::change_data_key(&file, true).await
            }
            _ => anyhow::bail!("change-data-key needs --new-key-file\n{USAGE}"),
        },
        Some("portal-links") => match args.next() {
            Some(day) => slimm_server::portal_links(&day).await,
            None => anyhow::bail!("portal-links needs a day\n{USAGE}"),
        },
        // Refused rather than ignored: an unrecognised argument silently
        // starting a server is how a typo becomes a no-op nobody notices.
        Some(other) => anyhow::bail!("unknown argument {other:?}\n{USAGE}"),
    }
}

fn check_data_key_flags(
    mut args: impl Iterator<Item = String>,
) -> anyhow::Result<(String, String, Option<String>)> {
    let (mut db, mut key_file, mut media_dir) = (None, None, None);
    while let Some(flag) = args.next() {
        let slot = match flag.as_str() {
            "--db" => &mut db,
            "--key-file" => &mut key_file,
            "--media-dir" => &mut media_dir,
            other => anyhow::bail!("unknown flag {other:?}\n{USAGE}"),
        };
        *slot = args.next();
    }
    match (db, key_file) {
        (Some(db), Some(key_file)) => Ok((db, key_file, media_dir)),
        _ => anyhow::bail!("check-data-key needs --db and --key-file\n{USAGE}"),
    }
}

fn open_damaged_args(
    mut args: impl Iterator<Item = String>,
) -> anyhow::Result<(String, Option<String>)> {
    let (mut file, mut key_file) = (None, None);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--key-file" => key_file = args.next(),
            other if other.starts_with("--") => anyhow::bail!("unknown flag {other:?}\n{USAGE}"),
            _ if file.is_none() => file = Some(arg),
            _ => anyhow::bail!("open-damaged takes one file\n{USAGE}"),
        }
    }
    match file {
        Some(file) => Ok((file, key_file)),
        None => anyhow::bail!("open-damaged needs the file to open\n{USAGE}"),
    }
}
