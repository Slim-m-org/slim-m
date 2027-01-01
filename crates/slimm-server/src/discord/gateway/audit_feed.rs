// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! New lines of the audit logs, read once a second for every session that asked for them.
//!
//! Both logs are written inside other transactions, from many places and also by the server itself,
//! so reading them by row id misses nothing and needs no word from the writers.

use std::sync::Arc;
use std::time::Duration;

use tokio::sync::{Mutex, broadcast};

use crate::discord::view::AuditSight;
use crate::store::{AuditLine, AuditSearch, Edge, LastRows, Store};

const EVERY: Duration = Duration::from_secs(1);
/// Lines read at a time; the rest comes with the next look.
const AT_ONCE: i64 = 500;
/// How far a session may fall behind before it loses lines.
const ROOM: usize = 1024;

#[derive(Clone, Default)]
pub(crate) struct AuditFeed(Arc<Mutex<Option<broadcast::Sender<AuditLine>>>>);

impl AuditFeed {
    /// Everything written from now on. The reading goes on for as long as somebody follows.
    pub(super) async fn follow(
        &self,
        store: &Store,
    ) -> anyhow::Result<broadcast::Receiver<AuditLine>> {
        let mut running = self.0.lock().await;
        if let Some(feed) = &*running {
            return Ok(feed.subscribe());
        }
        let last = store.last_audit_rows().await?;
        let (feed, receiver) = broadcast::channel(ROOM);
        *running = Some(feed);
        let (feed, store) = (self.clone(), Store::clone(store));
        crate::blocking::detached(feed.read(store, last));
        Ok(receiver)
    }

    async fn read(self, store: Store, mut last: LastRows) {
        loop {
            tokio::time::sleep(EVERY).await;
            let feed = {
                let mut running = self.0.lock().await;
                match running.take_if(|feed| feed.receiver_count() == 0) {
                    Some(_) => return,
                    None => running.clone(),
                }
            };
            let Some(feed) = feed else { return };
            match news(&store, &mut last).await {
                Ok(lines) => {
                    for line in lines {
                        let _ = feed.send(line);
                    }
                }
                Err(error) => tracing::warn!(%error, "the audit log could not be read for bots"),
            }
        }
    }
}

/// Row ids start over once the newest rows are cleared away. Without this a log that shrank
/// would be passed over for as long as the other one has more than one look's worth waiting.
fn start_over(last: &mut LastRows, now: LastRows) {
    last.moderation = last.moderation.min(now.moderation);
    last.admin = last.admin.min(now.admin);
}

async fn news(store: &Store, last: &mut LastRows) -> anyhow::Result<Vec<AuditLine>> {
    let now = store.last_audit_rows().await?;
    start_over(last, now);
    if now == *last {
        return Ok(Vec::new());
    }
    let search = AuditSearch {
        edge: Some(Edge::Rows(*last)),
        limit: AT_ONCE,
        ..AuditSight::ALL.search(None)
    };
    let lines = store.audit_lines(&search).await?;
    if lines.len() < usize::try_from(AT_ONCE).unwrap_or(usize::MAX) {
        // Acts Discord has no name for are passed over as well.
        *last = now;
    }
    for line in &lines {
        match line {
            AuditLine::Moderation(line) => last.moderation = last.moderation.max(line.id),
            AuditLine::Admin(line) => last.admin = last.admin.max(line.id),
        }
    }
    Ok(lines)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_log_that_shrank_is_read_from_its_new_end() {
        let rows = |moderation, admin| LastRows { moderation, admin };
        for (now, wanted) in [
            (rows(2, 900), rows(2, 7)),
            (rows(900, 2), rows(5, 2)),
            (rows(900, 900), rows(5, 7)),
        ] {
            let mut last = rows(5, 7);
            start_over(&mut last, now);
            assert_eq!(last, wanted, "{now:?}");
        }
    }
}
