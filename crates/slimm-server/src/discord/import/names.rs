// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finding copied people by name. Somebody who types asks once a letter, so the names are kept
//! for a moment instead of being read each time.

use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::sync::Mutex;

use super::Imports;
use crate::arrange::Arrange as _;
use crate::hidden_chars::fold_accents;
use crate::ids::UserId;
use crate::store::Store;

const GOOD_FOR: Duration = Duration::from_secs(30);

struct Name {
    id: UserId,
    /// Nobody can claim it: a bot, or somebody banned.
    is_out: bool,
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
                is_out: person.is_bot || person.is_banned,
                display_name: fold_accents(&person.display_name).into(),
                username: fold_accents(&person.username).into(),
            })
            .collect();
        names.arrange_by(|a, b| (&a.display_name, a.id.0).cmp(&(&b.display_name, b.id.0)));
        let names = Arc::new(names);
        *kept = Some((Instant::now(), names.clone()));
        let place = self.clone();
        crate::blocking::detached(async move {
            tokio::time::sleep(GOOD_FOR).await;
            place.0.lock().await.take();
        });
        Ok(names)
    }
}

/// What somebody typed, and how many they want.
pub(crate) struct Search<'a> {
    pub text: &'a str,
    pub people_only: bool,
    pub limit: usize,
}

impl Imports {
    /// Whoever is called like that, wrote something and has no account here; names that begin
    /// with it come first. Like the member list it does not ask who reads which channel, but
    /// whoever can view none is told nobody. Nor is anybody while the names are hidden: a match
    /// would tell one.
    pub(crate) async fn find_people(
        &self,
        store: &Store,
        viewer: UserId,
        wanted: Search<'_>,
    ) -> anyhow::Result<Vec<UserId>> {
        if !store.imported_names_shown().await? || store.visible_channels(viewer).await?.is_empty()
        {
            return Ok(Vec::new());
        }
        let limit = wanted.limit;
        let names = self.0.names.get(store).await?;
        let text = fold_accents(wanted.text);
        let (mut found, mut inside) = (Vec::new(), Vec::new());
        for name in names
            .iter()
            .filter(|name| !(wanted.people_only && name.is_out))
        {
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
