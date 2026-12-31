// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The object rows a canvas op reads and flips, in batches inside the op's own transaction.

use sqlx::QueryBuilder;

use crate::ids::{CanvasObjectId, ChannelId, UserId};
use crate::store::canvas::canvas_edges::{hull_of, set_hull};

/// How many objects one `UPDATE ... IN (...)` names at a time, the
/// `ORPHAN_SWEEP_BATCH`/`CANVAS_OP_SWEEP_BATCH` figure. A restore of a large
/// `clear` can carry up to `MAX_OBJECTS_PER_CHANNEL` (20,000) dead objects;
/// batching keeps the single write-lock hold under a few dozen statements
/// rather than one per object, which measured at roughly half a second held
/// against the deployment's one writer for a full channel's worth.
const RESTORE_UNDELETE_BATCH: usize = 500;

pub(super) struct ObjectAuth {
    pub(super) kind: String,
    pub(super) author_id: Option<UserId>,
    pub(super) is_dead: bool,
    pub(super) bounds: (f64, f64, f64, f64),
    /// The exact moment this object was last soft-deleted, or `None` if
    /// live. Distinct from [`Self::is_dead`], which only asks *whether*: a
    /// `remove` restore has to ask *because of which removal*, or it can
    /// restore an object into a state a *different*, later removal put it
    /// in - see `apply_restore`'s own doc.
    pub(super) deleted_at: Option<i64>,
}

/// Recomputes the hull of each revived edge, since its ends may have moved while it was erased.
pub(super) async fn refresh_revived_hulls(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    revived: &[CanvasObjectId],
) -> Result<(), sqlx::Error> {
    for chunk in revived.chunks(RESTORE_UNDELETE_BATCH) {
        let mut builder = QueryBuilder::new(
            "SELECT o.id AS id, p.props AS props FROM canvas_objects o
             JOIN canvas_object_props p ON p.object_id = o.id
             WHERE o.kind = 'edge' AND o.id IN (",
        );
        let mut separated = builder.separated(", ");
        for id in chunk {
            separated.push_bind(*id);
        }
        builder.push(")");
        for row in builder.build().fetch_all(&mut **tx).await? {
            use sqlx::Row;
            let id: CanvasObjectId = row.try_get("id")?;
            let props: String = row.try_get("props")?;
            let Ok(props) = serde_json::from_str::<serde_json::Value>(&props) else {
                continue;
            };
            if let Some(hull) = hull_of(tx, &props).await? {
                set_hull(tx, id, hull).await?;
            }
        }
    }
    Ok(())
}

/// [`undelete_batch`]'s mirror for `remove`: soft-deletes every id in
/// `live`, chunked the same way, returning the set of ids actually flipped.
/// The `deleted_at IS NULL` guard keeps a concurrent state change from
/// double-stamping, exactly as the per-row form it replaces did.
pub(super) async fn delete_batch(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    channel_id: ChannelId,
    live: &[CanvasObjectId],
    now: i64,
) -> Result<std::collections::HashSet<CanvasObjectId>, sqlx::Error> {
    let mut flipped = std::collections::HashSet::with_capacity(live.len());
    for chunk in live.chunks(RESTORE_UNDELETE_BATCH) {
        let mut builder = QueryBuilder::new("UPDATE canvas_objects SET deleted_at = ");
        builder.push_bind(now);
        builder.push(" WHERE channel_id = ");
        builder.push_bind(channel_id);
        builder.push(" AND deleted_at IS NULL AND id IN (");
        let mut separated = builder.separated(", ");
        for id in chunk {
            separated.push_bind(*id);
        }
        builder.push(") RETURNING id");
        let rows = builder.build().fetch_all(&mut **tx).await?;
        for row in rows {
            use sqlx::Row;
            flipped.insert(row.try_get::<CanvasObjectId, _>("id")?);
        }
    }
    Ok(flipped)
}

/// Un-deletes every id in `dead`, `RESTORE_UNDELETE_BATCH` at a time rather
/// than one round trip per object: each id already comes from
/// `restore_candidates`, which only ever names an object already proven dead
/// inside this same write transaction, so there is nothing left to
/// authorize here - only the row count actually flipped is worth reporting
/// back, which `RETURNING id` gives for free per batch.
pub(super) async fn undelete_batch(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    channel_id: ChannelId,
    dead: &[CanvasObjectId],
) -> Result<Vec<CanvasObjectId>, sqlx::Error> {
    let mut touched = Vec::with_capacity(dead.len());
    for chunk in dead.chunks(RESTORE_UNDELETE_BATCH) {
        let mut builder =
            QueryBuilder::new("UPDATE canvas_objects SET deleted_at = NULL WHERE channel_id = ");
        builder.push_bind(channel_id);
        builder.push(" AND deleted_at IS NOT NULL AND id IN (");
        let mut separated = builder.separated(", ");
        for id in chunk {
            separated.push_bind(*id);
        }
        builder.push(") RETURNING id");
        let rows: Vec<CanvasObjectId> = builder.build_query_scalar().fetch_all(&mut **tx).await?;
        touched.extend(rows);
    }
    Ok(touched)
}

/// One `IN (...)` read for a whole batch's worth of [`fetch_object_for_op`]
/// answers, keyed by id: `apply_remove` and `apply_restore` used to run the
/// single-row form once per object inside the deployment's exclusive write
/// transaction, up to the batch ceiling of sequential round trips per op
/// (the 2026-08-11 review's M7). Chunked like [`undelete_batch`], its own
/// precedent for the shape.
pub(super) async fn fetch_objects_for_op(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    channel_id: ChannelId,
    ids: &[CanvasObjectId],
) -> Result<std::collections::HashMap<CanvasObjectId, ObjectAuth>, sqlx::Error> {
    let mut found = std::collections::HashMap::with_capacity(ids.len());
    for chunk in ids.chunks(RESTORE_UNDELETE_BATCH) {
        let mut builder = QueryBuilder::new(
            "SELECT id, kind, author_id, deleted_at, x, y, w, h FROM canvas_objects WHERE channel_id = ",
        );
        builder.push_bind(channel_id);
        builder.push(" AND id IN (");
        let mut separated = builder.separated(", ");
        for id in chunk {
            separated.push_bind(*id);
        }
        builder.push(")");
        let rows = builder.build().fetch_all(&mut **tx).await?;
        for row in rows {
            use sqlx::Row;
            let id: CanvasObjectId = row.try_get("id")?;
            let kind: String = row.try_get("kind")?;
            let author_id: Option<UserId> = row.try_get("author_id")?;
            let deleted_at: Option<i64> = row.try_get("deleted_at")?;
            let bounds = (
                row.try_get("x")?,
                row.try_get("y")?,
                row.try_get("w")?,
                row.try_get("h")?,
            );
            found.insert(
                id,
                ObjectAuth {
                    kind,
                    author_id,
                    is_dead: deleted_at.is_some(),
                    bounds,
                    deleted_at,
                },
            );
        }
    }
    Ok(found)
}

pub(super) async fn fetch_object_for_op(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    channel_id: ChannelId,
    id: CanvasObjectId,
) -> Result<Option<ObjectAuth>, sqlx::Error> {
    let row = sqlx::query!(
        r#"SELECT kind AS "kind!", author_id AS "author_id: UserId", deleted_at AS "deleted_at: i64",
                  x AS "x!: f64", y AS "y!: f64", w AS "w!: f64", h AS "h!: f64"
           FROM canvas_objects WHERE id = ? AND channel_id = ?"#,
        id,
        channel_id
    )
    .fetch_optional(&mut **tx)
    .await?;
    Ok(row.map(|r| ObjectAuth {
        kind: r.kind,
        author_id: r.author_id,
        is_dead: r.deleted_at.is_some(),
        bounds: (r.x, r.y, r.w, r.h),
        deleted_at: r.deleted_at,
    }))
}
