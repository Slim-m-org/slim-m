// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The deployment-wide storage ceiling, `SLIMM_MAX_TOTAL_ATTACHMENT_BYTES`.
//!
//! Checked before the bytes are written, never after, so a refusal leaves
//! nothing on disk to reclaim. The stored total alone is stale the moment two
//! uploads overlap, so the check also counts open resumable sessions (their
//! declared size) and [`media::Reservation`]s held across the gap between the
//! final check and the row. Checks that reserve run under the media admission
//! gate, so the last bytes go to exactly one caller.
//!
//! Not a per-account quota: that needs a policy answer nobody has asked for.
//! There is no default ceiling, since a guess would either refuse legitimate
//! uploads on a large volume or do nothing on a small one. What every
//! deployment gets instead is a free-space floor on the media volume, so
//! uploads stop before the disk fills and SQLite can still write.

use uuid::Uuid;

use super::AppState;
use super::error::ApiError;
use crate::media;
use crate::store::now_ms;

/// Bytes about to count against the ceiling, and how many of them are not on the volume yet.
///
/// The free-space floor is measured on the volume, so a file already received there is in the
/// free figure and must not be charged to it a second time.
#[derive(Clone, Copy)]
pub(crate) struct Incoming {
    stored: i64,
    unwritten: i64,
}

impl Incoming {
    /// `bytes` that still have to be written.
    pub(crate) fn unwritten(bytes: i64) -> Self {
        Self {
            stored: bytes,
            unwritten: bytes,
        }
    }

    /// `bytes` already received into a file on the media volume.
    pub(crate) fn on_volume(bytes: i64) -> Self {
        Self {
            stored: bytes,
            unwritten: 0,
        }
    }

    /// `stored` bytes that count, of which only `unwritten` are still to be written.
    pub(super) fn partly_written(stored: i64, unwritten: i64) -> Self {
        Self { stored, unwritten }
    }
}

/// Refuses `incoming` bytes that would pass the ceiling, counting pending claims.
///
/// `exclude` is a resumable session whose own declared size is the thing being
/// stored, so it is not charged twice.
pub(super) async fn ensure_room(
    state: &AppState,
    incoming: Incoming,
    exclude: Option<Uuid>,
) -> Result<(), ApiError> {
    let ceiling = state.media.max_total_attachment_bytes();
    ensure_room_below(state, ceiling, incoming, exclude).await
}

async fn ensure_room_below(
    state: &AppState,
    ceiling: Option<u64>,
    incoming: Incoming,
    exclude: Option<Uuid>,
) -> Result<(), ApiError> {
    if ceiling.is_none() && !state.media.has_free_floor() {
        return Ok(());
    }
    // Claims first: one released after its row lands is then seen in the total, never in neither.
    let pending = state
        .media
        .pending_bytes(exclude, now_ms())
        .await
        .map_err(|err| {
            tracing::error!(error = %err, "could not total pending uploads");
            ApiError::Internal
        })?;
    let unwritten = incoming.unwritten.max(0) as u64;
    let incoming = incoming.stored.max(0) as u64;
    if state.media.below_free_floor(unwritten, pending.unwritten) {
        return Err(ApiError::InsufficientStorage);
    }
    let Some(ceiling) = ceiling else {
        return Ok(());
    };
    let held = state.store.total_attachment_bytes().await?.max(0) as u64;
    let total = held
        .saturating_add(pending.declared)
        .saturating_add(incoming);
    if total > ceiling {
        return Err(ApiError::InsufficientStorage);
    }
    Ok(())
}

/// A check with no claim; for callers that store right away.
pub(super) async fn room_for(state: &AppState, incoming: i64) -> Result<(), ApiError> {
    ensure_room(state, Incoming::unwritten(incoming), None).await
}

/// Checks and claims `incoming` bytes, held until the guard drops.
pub(crate) async fn reserve_room(
    state: &AppState,
    incoming: Incoming,
    exclude: Option<Uuid>,
) -> Result<media::Reservation, ApiError> {
    let ceiling = state.media.max_total_attachment_bytes();
    reserve_room_below(state, ceiling, incoming, exclude).await
}

/// [`reserve_room`] with a ceiling of the caller's, no higher than the deployment's.
pub(crate) async fn reserve_room_below(
    state: &AppState,
    ceiling: Option<u64>,
    incoming: Incoming,
    exclude: Option<Uuid>,
) -> Result<media::Reservation, ApiError> {
    if ceiling.is_none() && !state.media.has_free_floor() {
        return Ok(media::Reservation::none());
    }
    let _gate = state.media.admission_gate().await;
    ensure_room_below(state, ceiling, incoming, exclude).await?;
    Ok(state.media.reserve(
        incoming.stored.max(0) as u64,
        incoming.unwritten.max(0) as u64,
    ))
}

#[cfg(test)]
mod tests {
    use super::Incoming;

    #[test]
    fn a_file_already_on_the_volume_counts_to_the_ceiling_and_not_to_the_floor() {
        let incoming = Incoming::on_volume(5);
        assert_eq!((incoming.stored, incoming.unwritten), (5, 0));
    }

    #[test]
    fn bytes_still_to_be_written_count_to_both() {
        let incoming = Incoming::unwritten(5);
        assert_eq!((incoming.stored, incoming.unwritten), (5, 5));
    }

    #[test]
    fn a_partly_written_upload_counts_each_figure_on_its_own() {
        let incoming = Incoming::partly_written(9, 4);
        assert_eq!((incoming.stored, incoming.unwritten), (9, 4));
    }
}
