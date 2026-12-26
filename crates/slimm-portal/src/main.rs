// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-portal` serves, `slimm-portal new-key` prints a signing key, `--healthcheck` asks a running one.

use std::net::{Ipv4Addr, SocketAddr};

use anyhow::{Context, bail};
use slimm_portal::config::Config;
use slimm_portal::{Portal, keys, router};
use tokio::signal::unix::{SignalKind, signal};

const PORT: u16 = 8090;

fn port() -> anyhow::Result<u16> {
    match std::env::var("PORTAL_PORT") {
        Ok(port) if !port.is_empty() => port.parse().context("PORTAL_PORT is not a port"),
        _ => Ok(PORT),
    }
}

async fn healthcheck() -> anyhow::Result<()> {
    let at = format!("http://127.0.0.1:{}/healthz", port()?);
    reqwest::get(at).await?.error_for_status()?;
    Ok(())
}

async fn serve() -> anyhow::Result<()> {
    tracing_subscriber::fmt().json().init();
    let portal = Portal::new(Config::from_env()?)?;
    let writes = portal.clone();
    tokio::spawn(async move { writes.write_numbers().await });
    let at = (Ipv4Addr::UNSPECIFIED, port()?);
    let listener = tokio::net::TcpListener::bind(at).await?;
    let mut stop = signal(SignalKind::terminate())?;
    let app = router(portal.clone()).into_make_service_with_connect_info::<SocketAddr>();
    tracing::info!("ready");
    axum::serve(listener, app)
        .with_graceful_shutdown(async move {
            stop.recv().await;
        })
        .await?;
    portal.write_last_numbers();
    Ok(())
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    match std::env::args().nth(1).as_deref() {
        None => serve().await,
        Some("new-key") => {
            println!("{}", keys::new_key());
            Ok(())
        }
        Some("--healthcheck") => healthcheck().await,
        Some("--version") => {
            println!("slimm-portal {}", env!("CARGO_PKG_VERSION"));
            Ok(())
        }
        Some(_) => bail!("usage: slimm-portal [new-key | --healthcheck | --version]"),
    }
}
