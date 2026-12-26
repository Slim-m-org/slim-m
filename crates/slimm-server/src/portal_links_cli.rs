// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-server portal-links <day>`: which members a sign-in portal vouched for since that day,
//! for whoever runs the server and hears that a portal's key was stolen (docs/portal.md).

use anyhow::Context;
use jiff::Timestamp;
use jiff::civil::Date;
use jiff::tz::TimeZone;

/// Prints one line per proof: when (UTC), the service, the member and the account linked now.
pub async fn portal_links(day: &str) -> anyhow::Result<()> {
    crate::init_tracing_to_stderr();
    let day: Date = day.parse().context("give the day as 2026-12-31")?;
    let since = day.to_zoned(TimeZone::UTC)?.timestamp().as_millisecond();
    let config = crate::config::Config::from_env()?;
    let store = crate::store::Store::new(crate::db::open(&config).await?);
    for proof in store.portal_proofs_since(since).await? {
        let at = Timestamp::from_millisecond(proof.proven_at)?.strftime("%Y-%m-%d %H:%M");
        let now = match (&proof.linked, &proof.external_id) {
            (Some(name), Some(id)) => format!("{name}\t{id}"),
            _ => "not linked".to_owned(),
        };
        println!("{at}\t{}\t{}\t{now}", proof.provider, proof.username);
    }
    Ok(())
}
