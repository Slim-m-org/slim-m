// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One shared copy of each module's page, so a crowd of readers costs one load, not one each.

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex, PoisonError};

use axum::body::Bytes;
use tokio::sync::OnceCell;

/// Pages held at once; a deployment installs few web apps.
const MAX_PAGES: usize = 16;
/// Bytes held at once, so sixteen full-size pages stay bounded.
const MAX_BYTES: usize = 48 * 1024 * 1024;

type Key = (String, String);
type Cell = Arc<OnceCell<Bytes>>;

#[derive(Default)]
struct Inner {
    cells: HashMap<Key, Cell>,
    order: VecDeque<Key>,
    sizes: HashMap<Key, usize>,
}

/// The pages being served, keyed by module and sha256.
#[derive(Default)]
pub(crate) struct PageCache {
    inner: Mutex<Inner>,
}

impl PageCache {
    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The cached page, loading it with `load` for the first caller while the rest wait for that one load.
    pub(crate) async fn get<E>(
        &self,
        module_id: &str,
        sha256: &str,
        load: impl std::future::Future<Output = Result<Option<Vec<u8>>, E>>,
    ) -> Result<Option<Bytes>, E> {
        let key = (module_id.to_owned(), sha256.to_owned());
        let cell = self.cell(&key);
        let page = cell
            .get_or_try_init(|| async {
                match load.await {
                    Ok(Some(bytes)) => Ok(Bytes::from(bytes)),
                    Ok(None) => Err(None),
                    Err(err) => Err(Some(err)),
                }
            })
            .await;
        match page {
            Ok(bytes) => {
                self.account(&key, bytes.len());
                Ok(Some(bytes.clone()))
            }
            Err(failed) => {
                self.drop_key(&key);
                failed.map_or(Ok(None), Err)
            }
        }
    }

    /// Drops every page of `module_id`: it was installed again, turned off or removed.
    pub(crate) fn forget(&self, module_id: &str) {
        let mut inner = self.lock();
        inner.cells.retain(|k, _| k.0 != module_id);
        inner.sizes.retain(|k, _| k.0 != module_id);
        inner.order.retain(|k| k.0 != module_id);
    }

    fn cell(&self, key: &Key) -> Cell {
        let mut inner = self.lock();
        if let Some(cell) = inner.cells.get(key) {
            return Arc::clone(cell);
        }
        let cell = Cell::default();
        inner.cells.insert(key.clone(), Arc::clone(&cell));
        inner.order.push_back(key.clone());
        while inner.order.len() > MAX_PAGES {
            Self::evict_oldest(&mut inner, key);
        }
        cell
    }

    fn account(&self, key: &Key, bytes: usize) {
        let mut inner = self.lock();
        if !inner.cells.contains_key(key) {
            return;
        }
        inner.sizes.insert(key.clone(), bytes);
        while inner.sizes.values().sum::<usize>() > MAX_BYTES && inner.order.len() > 1 {
            Self::evict_oldest(&mut inner, key);
        }
    }

    fn evict_oldest(inner: &mut Inner, keep: &Key) {
        let Some(at) = inner.order.iter().position(|k| k != keep) else {
            return;
        };
        if let Some(old) = inner.order.remove(at) {
            inner.cells.remove(&old);
            inner.sizes.remove(&old);
        }
    }

    fn drop_key(&self, key: &Key) {
        let mut inner = self.lock();
        inner.cells.remove(key);
        inner.sizes.remove(key);
        inner.order.retain(|k| k != key);
    }

    #[cfg(test)]
    fn held(&self) -> usize {
        self.lock().cells.len()
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;

    async fn page(cache: &PageCache, loads: &AtomicUsize, module: &str, body: &[u8]) -> Bytes {
        cache
            .get::<()>(module, "sha", async {
                loads.fetch_add(1, Ordering::SeqCst);
                tokio::task::yield_now().await;
                Ok(Some(body.to_vec()))
            })
            .await
            .unwrap()
            .unwrap()
    }

    #[tokio::test]
    async fn concurrent_first_reads_share_one_load_and_one_copy() {
        let cache = PageCache::default();
        let loads = AtomicUsize::new(0);
        let (a, b, c) = tokio::join!(
            page(&cache, &loads, "m", b"<p>"),
            page(&cache, &loads, "m", b"<p>"),
            page(&cache, &loads, "m", b"<p>"),
        );
        assert_eq!(loads.load(Ordering::SeqCst), 1);
        assert_eq!(a.as_ptr(), b.as_ptr());
        assert_eq!(b.as_ptr(), c.as_ptr());
        page(&cache, &loads, "m", b"<p>").await;
        assert_eq!(loads.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn forgetting_a_module_loads_it_again_and_a_missing_page_is_not_kept() {
        let cache = PageCache::default();
        let loads = AtomicUsize::new(0);
        page(&cache, &loads, "m", b"x").await;
        cache.forget("m");
        assert_eq!(cache.held(), 0);
        page(&cache, &loads, "m", b"x").await;
        assert_eq!(loads.load(Ordering::SeqCst), 2);
        let none = cache.get::<()>("n", "sha", async { Ok(None) }).await;
        assert_eq!(none, Ok(None));
        assert_eq!(cache.held(), 1);
    }

    #[tokio::test]
    async fn the_cache_is_bounded() {
        let cache = PageCache::default();
        let loads = AtomicUsize::new(0);
        for i in 0..MAX_PAGES + 8 {
            page(&cache, &loads, &format!("m{i}"), b"x").await;
        }
        assert_eq!(cache.held(), MAX_PAGES);
        let big = vec![0u8; MAX_BYTES / 2 + 1];
        for i in 0..3 {
            let _ = cache
                .get::<()>(&format!("big{i}"), "sha", async { Ok(Some(big.clone())) })
                .await;
        }
        assert!(cache.held() <= MAX_PAGES);
        assert!(cache.lock().sizes.values().sum::<usize>() <= MAX_BYTES);
    }
}
