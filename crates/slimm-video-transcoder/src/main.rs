// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-video-transcoder` serves, `healthy` asks a running one, and `cage` is how it starts ffmpeg.

use std::io::{Read, Write};
use std::net::TcpStream;
use std::time::Duration;

use anyhow::{Context, bail, ensure};
use slimm_video_transcoder::config::Config;
use slimm_video_transcoder::{api, cage};
use tokio::signal::unix::{SignalKind, signal};

/// Asks the transcoder on this machine whether it answers.
fn healthy() -> anyhow::Result<()> {
    let port = Config::from_env()?.addr.port();
    let mut to = TcpStream::connect(("127.0.0.1", port))?;
    to.set_read_timeout(Some(Duration::from_secs(2)))?;
    to.write_all(b"GET /healthz HTTP/1.0\r\n\r\n")?;
    let mut answer = [0; 12];
    to.read_exact(&mut answer)?;
    ensure!(answer.ends_with(b" 204"), "it does not answer well");
    Ok(())
}

#[tokio::main]
async fn serve() -> anyhow::Result<()> {
    let filter = tracing_subscriber::EnvFilter::try_from_default_env();
    tracing_subscriber::fmt()
        .with_env_filter(filter.unwrap_or_else(|_| "info".into()))
        .init();
    let config = Config::from_env()?;
    cage::hide_from_children();
    let listener = tokio::net::TcpListener::bind(config.addr)
        .await
        .with_context(|| format!("cannot listen on {}", config.addr))?;
    let app = api::router(config).await?;
    let (mut term, mut int) = (
        signal(SignalKind::terminate())?,
        signal(SignalKind::interrupt())?,
    );
    tracing::info!(version = env!("CARGO_PKG_VERSION"), "ready");
    // A video can take hours, so nobody waits for it: the server sends it again.
    tokio::select! {
        done = axum::serve(listener, app) => done?,
        _ = term.recv() => {}
        _ = int.recv() => {}
    }
    Ok(())
}

fn main() -> anyhow::Result<()> {
    let mut args = std::env::args_os().skip(1);
    let Some(what) = args.next() else {
        return serve();
    };
    match what.to_str() {
        Some("healthy") => healthy(),
        Some(cage::WORD) => cage::enter(args),
        _ => bail!("usage: slimm-video-transcoder [healthy]"),
    }
}
