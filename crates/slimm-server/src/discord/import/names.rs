// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finding copied people by name. Somebody who types asks once a letter, so the names are kept
//! for a moment instead of being read each time.

use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::sync::Mutex;

use super::Imports;
use crate::ids::UserId;
use crate::store::Store;

const GOOD_FOR: Duration = Duration::from_secs(30);

struct Name {
    id: UserId,
    is_bot: bool,
    /// Both in lower case, which SQLite can only do for a to z.
    display_name: Box<str>,
    username: Box<str>,
}

type Kept = Option<(Instant, Arc<Vec<Name>>)>;

/// Read by one at a time; everybody who asks meanwhile gets the same.
#[derive(Default, Clone)]
pub(super) struct Names(Arc<Mutex<Kept>>);

impl Names {
    async fn get(&self, store: &Store) -> anyhow::Result<Arc<Vec<Name>>> {
        let mut kept = self.0.lock().await;
        if let Some((read_at, names)) = kept.as_ref()
            && read_at.elapsed() < GOOD_FOR
        {
            return Ok(names.clone());
        }
        let people = store.findable_imported_people().await?;
        let mut names: Vec<Name> = people
            .into_iter()
            .map(|person| Name {
                id: person.id,
                is_bot: person.is_bot,
                display_name: person.display_name.to_lowercase().into(),
                username: person.username.to_lowercase().into(),
            })
            .collect();
        names.sort_by(|a, b| (&a.display_name, a.id.0).cmp(&(&b.display_name, b.id.0)));
        let names = Arc::new(names);
        *kept = Some((Instant::now(), names.clone()));
        let place = self.clone();
        tokio::spawn(async move {
            tokio::time::sleep(GOOD_FOR).await;
            place.0.lock().await.take();
        });
        Ok(names)
    }
}

impl Imports {
    /// Whoever is called like `text`, wrote something and has no account here; names that begin
    /// with it come first. Nobody while the names are hidden: a match would tell one.
    pub(crate) async fn find_people(
        &self,
        store: &Store,
        text: &str,
        people_only: bool,
        limit: usize,
    ) -> anyhow::Result<Vec<UserId>> {
        if !store.imported_names_shown().await? {
            return Ok(Vec::new());
        }
        let names = self.0.names.get(store).await?;
        let text = text.to_lowercase();
        let (mut found, mut inside) = (Vec::new(), Vec::new());
        for name in names.iter().filter(|name| !(people_only && name.is_bot)) {
            if found.len() == limit {
                break;
            }
            let both = [&name.display_name, &name.username];
            if both.iter().any(|name| name.starts_with(&text)) {
                found.push(name.id);
            } else if inside.len() < limit && both.iter().any(|name| name.contains(&text)) {
                inside.push(name.id);
            }
        }
        found.extend(inside);
        found.truncate(limit);
        store.still_findable(&found).await
    }
}
