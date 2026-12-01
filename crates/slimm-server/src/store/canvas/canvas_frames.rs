// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The store half of canvas frames (decision 0145): checking where an object may sit and keeping
//! the member rows derived from `props.frame_id`.
//!
//! The props are the source of truth and what clients read. The rows exist so a drop can walk a
//! frame's ancestors and count its subtree by index instead of scanning every object's props.
//! Ancestors are walked through erased frames too, so restoring one can never close a cycle or
//! deepen a chain past the cap.

use std::collections::HashSet;

use crate::canvas_frame::{MAX_FRAME_DEPTH, MAX_FRAME_SUBTREE};
use crate::ids::{CanvasObjectId, ChannelId};

pub(in crate::store) const FRAME_KIND: &str = "frame";

/// Why an object may not sit in the frame it names.
#[derive(Debug)]
pub(in crate::store) enum FrameError {
    /// The frame is not a live object of this channel.
    FrameMissing,
    /// The object named as the frame is not a frame.
    NotAFrame,
    /// A connection follows its ends and is never a member.
    NotMember,
    /// The frame is the object itself or inside it.
    Cycle,
    /// The chain of frames would pass [`MAX_FRAME_DEPTH`].
    TooDeep,
    /// The outermost frame would hold more than [`MAX_FRAME_SUBTREE`] objects.
    TooMany,
    Db(sqlx::Error),
}

impl From<sqlx::Error> for FrameError {
    fn from(err: sqlx::Error) -> Self {
        FrameError::Db(err)
    }
}

type Tx<'a, 'c> = &'a mut sqlx::Transaction<'c, sqlx::Sqlite>;

async fn parent_of(
    tx: Tx<'_, '_>,
    object_id: CanvasObjectId,
) -> Result<Option<CanvasObjectId>, sqlx::Error> {
    sqlx::query_scalar("SELECT frame_id FROM canvas_frame_members WHERE object_id = ?")
        .bind(object_id)
        .fetch_optional(&mut **tx)
        .await
}

/// `frame` and every frame outside it, innermost first, stopping once the chain is past the cap.
async fn chain_from(
    tx: Tx<'_, '_>,
    frame: CanvasObjectId,
) -> Result<Vec<CanvasObjectId>, sqlx::Error> {
    let mut chain = vec![frame];
    while chain.len() <= MAX_FRAME_DEPTH {
        let Some(parent) = parent_of(tx, chain[chain.len() - 1]).await? else {
            break;
        };
        if chain.contains(&parent) {
            break;
        }
        chain.push(parent);
    }
    Ok(chain)
}

/// The live children of the frames in `level`, with whether each is a frame itself.
async fn children_of(
    tx: Tx<'_, '_>,
    level: &[CanvasObjectId],
) -> Result<Vec<(CanvasObjectId, bool)>, sqlx::Error> {
    let mut found = Vec::new();
    for frame in level {
        let rows: Vec<(CanvasObjectId, String)> = sqlx::query_as(
            "SELECT m.object_id, o.kind FROM canvas_frame_members m
             JOIN canvas_objects o ON o.id = m.object_id
             WHERE m.frame_id = ? AND o.deleted_at IS NULL",
        )
        .bind(frame)
        .fetch_all(&mut **tx)
        .await?;
        found.extend(rows.into_iter().map(|(id, kind)| (id, kind == FRAME_KIND)));
    }
    Ok(found)
}

/// Every live object below `root`, and how many levels of frames it spans (zero when `root`
/// holds no frame).
async fn descend(
    tx: Tx<'_, '_>,
    root: CanvasObjectId,
) -> Result<(HashSet<CanvasObjectId>, usize), sqlx::Error> {
    let mut seen = HashSet::new();
    let mut level = vec![root];
    let mut frame_levels = 0;
    while !level.is_empty() && seen.len() <= MAX_FRAME_SUBTREE {
        let mut next = Vec::new();
        for (id, is_frame) in children_of(tx, &level).await? {
            if seen.insert(id) && is_frame {
                next.push(id);
            }
        }
        if !next.is_empty() {
            frame_levels += 1;
        }
        level = next;
    }
    Ok((seen, frame_levels))
}

/// Puts `object_id` in `frame`, or takes it out of every frame when `frame` is `None`.
pub(in crate::store) async fn set_membership(
    tx: Tx<'_, '_>,
    channel_id: ChannelId,
    object: (CanvasObjectId, &str),
    frame: Option<CanvasObjectId>,
) -> Result<(), FrameError> {
    let (object_id, kind) = object;
    let Some(frame) = frame else {
        sqlx::query("DELETE FROM canvas_frame_members WHERE object_id = ?")
            .bind(object_id)
            .execute(&mut **tx)
            .await?;
        return Ok(());
    };
    if kind == "edge" {
        return Err(FrameError::NotMember);
    }
    if frame == object_id {
        return Err(FrameError::Cycle);
    }
    let frame_kind: Option<String> = sqlx::query_scalar(
        "SELECT kind FROM canvas_objects WHERE id = ? AND channel_id = ? AND deleted_at IS NULL",
    )
    .bind(frame)
    .bind(channel_id)
    .fetch_optional(&mut **tx)
    .await?;
    match frame_kind.as_deref() {
        None => return Err(FrameError::FrameMissing),
        Some(FRAME_KIND) => {}
        Some(_) => return Err(FrameError::NotAFrame),
    }
    let chain = chain_from(tx, frame).await?;
    if chain.contains(&object_id) {
        return Err(FrameError::Cycle);
    }
    let own_levels = if kind == FRAME_KIND {
        1 + descend(tx, object_id).await?.1
    } else {
        0
    };
    if chain.len() + own_levels > MAX_FRAME_DEPTH {
        return Err(FrameError::TooDeep);
    }
    check_room(tx, object_id, kind, &chain).await?;
    sqlx::query(
        "INSERT INTO canvas_frame_members (object_id, frame_id) VALUES (?, ?)
         ON CONFLICT (object_id) DO UPDATE SET frame_id = excluded.frame_id",
    )
    .bind(object_id)
    .bind(frame)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

/// Refuses a move that would leave the outermost frame holding more than [`MAX_FRAME_SUBTREE`].
async fn check_room(
    tx: Tx<'_, '_>,
    object_id: CanvasObjectId,
    kind: &str,
    chain: &[CanvasObjectId],
) -> Result<(), FrameError> {
    let root = chain[chain.len() - 1];
    let (held, _) = descend(tx, root).await?;
    if held.contains(&object_id) {
        return Ok(());
    }
    let added = if kind == FRAME_KIND {
        1 + descend(tx, object_id).await?.0.len()
    } else {
        1
    };
    if held.len() + added > MAX_FRAME_SUBTREE {
        return Err(FrameError::TooMany);
    }
    Ok(())
}

/// What a refused membership answers with.
pub(in crate::store) fn refusal(err: &FrameError) -> &'static str {
    match err {
        FrameError::NotAFrame => "props.frame_id must name a frame",
        FrameError::NotMember => "a connection cannot sit in a frame",
        FrameError::Cycle => "a frame cannot sit inside itself",
        FrameError::TooDeep => "frames nest at most 8 deep",
        FrameError::TooMany => "a frame holds at most 199 objects, nested ones included",
        FrameError::FrameMissing | FrameError::Db(_) => "props.frame_id must name a frame",
    }
}
