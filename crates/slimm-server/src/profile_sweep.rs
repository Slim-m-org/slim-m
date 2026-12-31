// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Keeping profile picture files and their `profile_files` rows in step, and reclaiming files no
//! row points at any more.
//!
//! A deleted account, or a delete whose unlink failed, leaves its avatar, banner, call tile or
//! linked-account picture behind. Writers hold [`Media::profile_guard`] across the file and its row, so a file
//! checked here under the same guard is either wanted or old enough to be a leak. A crash between
//! a picture's file and its row, or a picture from before the table, leaves a row the backup
//! cannot check against; the reconcile pass, at startup and in every attachment sweep, records
//! each one that proves whole and names the rest for the admin alert.

use std::collections::BTreeSet;
use std::time::{Duration, SystemTime};

use uuid::Uuid;

use crate::ids::UserId;
use crate::media::blob_store::SEALED_SUFFIX;
use crate::media::{Media, PictureRecord};
use crate::store::Store;

/// A temp file older than this belongs to no request still running.
const TEMP_FILE_GRACE: Duration = Duration::from_secs(60 * 60);
/// A file written before its row exists briefly by design.
const ORPHAN_FILE_GRACE: Duration = Duration::from_secs(24 * 60 * 60);

/// What follows `link-` in a Discord picture's file name.
const DISCORD_LINK: &str = "discord-";

enum Kind {
    Avatar,
    Banner,
    CallTile,
    Linked(&'static str),
    /// Of copied posts; the id is its own.
    Post,
}

/// The owner and kind of a per-user picture file name; `None` for the Space's own files.
fn classify(name: &str) -> Option<(UserId, Kind)> {
    let user = |id: &str| Uuid::parse_str(id).ok().map(UserId);
    if let Some(id) = name.strip_prefix("banner-") {
        return user(id).map(|id| (id, Kind::Banner));
    }
    if let Some(id) = name.strip_prefix("call-tile-") {
        return user(id).map(|id| (id, Kind::CallTile));
    }
    if let Some(rest) = name.strip_prefix("link-") {
        let id = rest.strip_prefix(DISCORD_LINK)?;
        return user(id).map(|id| (id, Kind::Linked("discord")));
    }
    if let Some(id) = name.strip_prefix("post-") {
        return user(id).map(|id| (id, Kind::Post));
    }
    user(name).map(|id| (id, Kind::Avatar))
}

async fn is_wanted(store: &Store, user: UserId, kind: &Kind) -> anyhow::Result<bool> {
    Ok(match kind {
        Kind::Avatar => {
            store
                .user_profile(user)
                .await?
                .is_some_and(|profile| profile.avatar_updated_at.is_some())
                || store.is_hidden_imported_picture(user).await?
        }
        Kind::Banner => store
            .user_profile(user)
            .await?
            .is_some_and(|profile| profile.banner_updated_at.is_some()),
        Kind::CallTile => store
            .user_profile(user)
            .await?
            .is_some_and(|profile| profile.call_tile_picture_updated_at.is_some()),
        Kind::Linked(provider) => store.has_linked_avatar(user, provider).await?,
        Kind::Post => store.is_post_picture(user.0).await?,
    })
}

/// Brings each profile picture's `profile_files` row in line with its file so the backup can
/// check it, and names the pictures that cannot be proven whole on [`Media`] for the admin
/// alert; returns how many it recorded.
pub async fn reconcile_profile_files(store: &Store, media: &Media) -> anyhow::Result<usize> {
    let names: BTreeSet<String> = media
        .profile_files()
        .await?
        .into_iter()
        .filter(|(file, _)| !file.starts_with('.'))
        .map(|(file, _)| file.strip_suffix(SEALED_SUFFIX).unwrap_or(&file).to_owned())
        .collect();
    let (mut recorded, mut unproven) = (0, Vec::new());
    for name in names {
        let _guard = media.profile_guard().await;
        let row = store.profile_file_row(&name).await?;
        match media.reconcile_profile_file(&name, row).await {
            Ok(PictureRecord::Recorded) => recorded += 1,
            Ok(PictureRecord::Unproven(file)) => unproven.push(file),
            Ok(PictureRecord::Unchanged) => {}
            Err(err) => {
                tracing::warn!(error = %err, file = %name, "could not record a profile picture")
            }
        }
    }
    if media.set_unproven_profile_files(unproven.clone()) && !unproven.is_empty() {
        tracing::warn!(files = ?unproven, "profile pictures cannot be proven whole, so the backup cannot check them");
    }
    Ok(recorded)
}

/// Takes away the pictures of copied posts that no post names any more.
pub(crate) async fn drop_unused_post_pictures(store: &Store, media: &Media) -> anyhow::Result<()> {
    let _guard = media.profile_guard().await;
    for id in store.forget_unused_post_pictures().await? {
        media.delete_post_picture(id).await?;
    }
    Ok(())
}

/// Removes stale temp files and old profile pictures nothing points at; returns how many went.
/// Brings the pictures' rows in line with their files first.
pub async fn collect_profile_files(
    store: &Store,
    media: &Media,
    now: SystemTime,
) -> anyhow::Result<usize> {
    reconcile_profile_files(store, media).await?;
    drop_unused_post_pictures(store, media).await?;
    let mut removed = 0;
    for (name, modified) in media.profile_files().await? {
        let age = now.duration_since(modified).unwrap_or_default();
        if name.starts_with(".tmp-") {
            if age >= TEMP_FILE_GRACE && media.remove_profile_file(&name).await.is_ok() {
                removed += 1;
            }
            continue;
        }
        let logical = name.strip_suffix(SEALED_SUFFIX).unwrap_or(&name);
        let Some((user, kind)) = classify(logical) else {
            continue;
        };
        if age < ORPHAN_FILE_GRACE {
            continue;
        }
        let _guard = media.profile_guard().await;
        if !is_wanted(store, user, &kind).await? {
            media.remove_profile_file(&name).await?;
            removed += 1;
        }
    }
    Ok(removed)
}
