// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one check or pass over the stored files, which goes on after a restart from its row.

use futures_util::TryStreamExt;
use sqlx::AssertSqlSafe;

use super::{PICTURE_STEP, SKIPPED_AT, SmallerFile, VIDEO_STEP, forget_original, set_smaller};
use crate::store::Store;

/// Which files a check or a pass is about.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize, sqlx::Type)]
#[serde(rename_all = "snake_case")]
#[sqlx(rename_all = "snake_case")]
pub enum Scope {
    All,
    /// Those a copied server brought and nobody here uploaded; `mark_copied_files` finds them.
    Copied,
}

impl Scope {
    fn sql(self) -> &'static str {
        match self {
            Self::All => "1",
            Self::Copied => {
                "a.is_copied = 1
                 AND NOT EXISTS (SELECT 1 FROM attachment_uploaders u WHERE u.sha256 = a.sha256)"
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, sqlx::Type)]
#[serde(rename_all = "snake_case")]
#[sqlx(rename_all = "snake_case")]
pub enum PassState {
    Checking,
    /// Somebody stopped the check before it had an answer.
    Stopped,
    Checked,
    Running,
    Paused,
    Done,
}

#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct PassRow {
    pub state: PassState,
    pub scope: Scope,
    /// The kind of file it is at, and those it is about.
    pub step: i64,
    pub kinds: i64,
    /// Only videos of a copied server whose files were to be optimized.
    pub only_new: bool,
    pub turn: i64,
    pub found: Option<String>,
    pub position: Vec<u8>,
    pub total: i64,
    pub looked: i64,
    pub made: i64,
    pub bytes_before: i64,
    pub bytes_after: i64,
}

/// How many files of a kind there are, and their bytes.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Amount {
    pub files: i64,
    pub bytes: i64,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct Amounts {
    pub(crate) pictures: Amount,
    pub(crate) videos: Amount,
    pub(crate) sounds: Amount,
    pub(crate) others: Amount,
    pub(crate) originals: Amount,
}

/// A file the pass has not looked at.
#[derive(Debug, Clone, sqlx::FromRow)]
pub(crate) struct WaitingFile {
    pub(crate) sha256: Vec<u8>,
    pub(crate) size: i64,
    pub(crate) original_size: i64,
    /// No step has seen it, so it is more than a file whose kept original goes.
    pub(crate) is_unseen: bool,
}

/// What became of one file.
#[derive(Debug, Clone, Default)]
pub(crate) struct Outcome {
    pub(crate) small: Option<SmallerFile>,
    /// It was looked at, so the next pass leaves it out.
    pub(crate) is_seen: bool,
    /// The original kept beside it goes.
    pub(crate) drops_original: bool,
}

/// What `step` has not looked at yet.
fn unseen(step: i64) -> String {
    match step {
        VIDEO_STEP => format!(
            "a.content_type LIKE 'video/%' AND a.looked_at < 2 AND a.full_size = 0 AND NOT EXISTS
             (SELECT 1 FROM smaller_tries t WHERE t.sha256 = a.sha256 AND t.tries >= {SKIPPED_AT})"
        ),
        _ => "a.content_type LIKE 'image/%' AND a.looked_at < 1".to_owned(),
    }
}

/// Of the copied files, those a copy left to be made smaller by themselves.
const NEW_VIDEOS: &str = "a.looked_at = 1";

impl PassRow {
    /// The files of its step that are still to be looked at.
    fn waiting(&self) -> String {
        let (unseen, scope) = (unseen(self.step), self.scope.sql());
        match self.step {
            VIDEO_STEP if self.only_new => format!("{unseen} AND {NEW_VIDEOS} AND {scope}"),
            VIDEO_STEP => format!("{unseen} AND {scope}"),
            _ => format!("({unseen} OR a.original_size > 0) AND {scope}"),
        }
    }
}

impl Store {
    pub async fn smaller_pass(&self) -> anyhow::Result<Option<PassRow>> {
        Ok(sqlx::query_as("SELECT * FROM make_smaller WHERE id = 1")
            .fetch_optional(&self.pool)
            .await?)
    }

    /// Begins a check, unless something runs. Its turn.
    pub(crate) async fn begin_smaller_check(&self, scope: Scope) -> anyhow::Result<Option<i64>> {
        self.begin_smaller(PassState::Checking, scope, 0).await
    }

    /// Begins a pass over the videos that a copied server brought to be optimized, if there are
    /// any and nothing runs or is paused. Its turn.
    pub(crate) async fn begin_new_videos(&self) -> anyhow::Result<Option<i64>> {
        let new = format!("{} AND {NEW_VIDEOS}", unseen(VIDEO_STEP));
        if self.count_files(&new).await? == 0 {
            return Ok(None);
        }
        self.mark_copied_files().await?;
        let new = format!("{new} AND {}", Scope::Copied.sql());
        match self.count_files(&new).await? {
            0 => Ok(None),
            new => {
                let running = PassState::Running;
                self.begin_smaller(running, Scope::Copied, new).await
            }
        }
    }

    async fn begin_smaller(
        &self,
        state: PassState,
        scope: Scope,
        new_videos: i64,
    ) -> anyhow::Result<Option<i64>> {
        let step = if new_videos > 0 {
            VIDEO_STEP
        } else {
            PICTURE_STEP
        };
        Ok(sqlx::query_scalar(
            "INSERT INTO make_smaller (id, state, scope, turn, step, kinds, only_new, total,
                                       position, looked, made, bytes_before, bytes_after)
             VALUES (1, ?1, ?2, 1, ?3, ?3, ?4 > 0, ?4, x'', 0, 0, 0, 0)
             ON CONFLICT (id) DO UPDATE SET
                 state = excluded.state, scope = excluded.scope, turn = turn + 1,
                 step = excluded.step, kinds = excluded.kinds, only_new = excluded.only_new,
                 total = excluded.total, found = NULL, position = x'', looked = 0, made = 0,
                 bytes_before = 0, bytes_after = 0
             WHERE state NOT IN ('checking', 'running')
               AND NOT (excluded.only_new AND state = 'paused')
             RETURNING turn",
        )
        .bind(state)
        .bind(scope)
        .bind(step)
        .bind(new_videos)
        .fetch_optional(&self.writer)
        .await?)
    }

    pub(crate) async fn note_smaller_check(
        &self,
        turn: i64,
        tried: i64,
        total: i64,
    ) -> anyhow::Result<bool> {
        let noted = sqlx::query(
            "UPDATE make_smaller SET looked = ?, total = ? WHERE turn = ? AND state = 'checking'",
        )
        .bind(tried)
        .bind(total)
        .bind(turn)
        .execute(&self.writer)
        .await?;
        Ok(noted.rows_affected() == 1)
    }

    pub(crate) async fn end_smaller_check(&self, turn: i64, found: &str) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE make_smaller SET state = 'checked', found = ?
              WHERE turn = ? AND state = 'checking'",
        )
        .bind(found)
        .bind(turn)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Begins the pass that was checked as `turn` with these `kinds`, or goes on with it after a
    /// pause as it was begun. Its new turn.
    pub(crate) async fn begin_smaller_pass(
        &self,
        turn: i64,
        kinds: i64,
    ) -> anyhow::Result<Option<i64>> {
        let Some(mut pass) = self.smaller_pass().await?.filter(|it| it.turn == turn) else {
            return Ok(None);
        };
        match pass.state {
            PassState::Paused => {}
            PassState::Checked => {
                (pass.kinds, pass.total) = (kinds, 0);
                for step in [VIDEO_STEP, PICTURE_STEP]
                    .into_iter()
                    .filter(|it| kinds & it > 0)
                {
                    pass.step = step;
                    pass.total += self.count_files(&pass.waiting()).await?;
                }
            }
            _ => return Ok(None),
        }
        Ok(sqlx::query_scalar(
            "UPDATE make_smaller SET turn = turn + 1, total = ?, step = ?, kinds = ?,
                    position = CASE state WHEN 'paused' THEN position ELSE x'' END,
                    looked = CASE state WHEN 'paused' THEN looked ELSE 0 END,
                    state = 'running'
              WHERE turn = ? AND state IN ('checked', 'paused') RETURNING turn",
        )
        .bind(pass.total)
        .bind(pass.step)
        .bind(pass.kinds)
        .bind(pass.turn)
        .fetch_optional(&self.writer)
        .await?)
    }

    /// Pauses a running pass, or ends a check without an answer; whether there was one.
    pub(crate) async fn pause_smaller_pass(&self) -> anyhow::Result<bool> {
        let paused = sqlx::query(
            "UPDATE make_smaller
                SET state = CASE state WHEN 'running' THEN 'paused' ELSE 'stopped' END
              WHERE state IN ('running', 'checking')",
        )
        .execute(&self.writer)
        .await?;
        Ok(paused.rows_affected() == 1)
    }

    /// Whether whoever works for `turn` may still finish what it is at.
    pub(crate) async fn is_smaller_turn(&self, turn: i64) -> anyhow::Result<bool> {
        let now = self.smaller_pass().await?;
        Ok(now.is_some_and(|it| it.turn == turn))
    }

    /// The same for a check as well.
    pub(crate) async fn is_smaller_turn_at_work(&self, turn: i64) -> anyhow::Result<bool> {
        let now = self.smaller_pass().await?.filter(|it| it.turn == turn);
        Ok(now.is_some_and(|it| matches!(it.state, PassState::Checking | PassState::Running)))
    }

    /// Every file of its step was looked at. Whether another step comes.
    pub(crate) async fn end_smaller_step(&self, turn: i64) -> anyhow::Result<bool> {
        let state: Option<PassState> = sqlx::query_scalar(
            "UPDATE make_smaller
                SET state = CASE WHEN step < kinds AND step = 1 THEN 'running' ELSE 'done' END,
                    step = MAX(step, kinds & 2), position = x''
              WHERE turn = ? AND state = 'running' RETURNING state",
        )
        .bind(turn)
        .fetch_optional(&self.writer)
        .await?;
        Ok(state == Some(PassState::Running))
    }

    async fn count_files(&self, which: &str) -> anyhow::Result<i64> {
        let sql = format!("SELECT COUNT(*) FROM attachments a WHERE {which}");
        let count = sqlx::query_scalar(AssertSqlSafe(sql));
        Ok(count.fetch_one(&self.pool).await?)
    }

    pub(crate) async fn next_waiting_file(
        &self,
        pass: &PassRow,
    ) -> anyhow::Result<Option<WaitingFile>> {
        let sql = format!(
            "SELECT a.sha256, a.size, a.original_size, {} AS is_unseen FROM attachments a
              WHERE a.sha256 > ? AND {} ORDER BY a.sha256 LIMIT 1",
            unseen(pass.step),
            pass.waiting()
        );
        let next = sqlx::query_as(AssertSqlSafe(sql)).bind(&pass.position);
        Ok(next.fetch_optional(&self.pool).await?)
    }

    /// Writes down what became of a file together with where the pass is, in one step. Whether
    /// the smaller file is the attachment now; `None` when another turn began, which has the file.
    pub(crate) async fn settle_waiting_file(
        &self,
        turn: i64,
        file: &WaitingFile,
        outcome: &Outcome,
    ) -> anyhow::Result<Option<bool>> {
        let mut tx = self.begin_write().await?;
        let moved =
            sqlx::query("UPDATE make_smaller SET position = ?, looked = looked + 1 WHERE turn = ?")
                .bind(&file.sha256)
                .bind(turn)
                .execute(&mut *tx)
                .await?;
        if moved.rows_affected() == 0 {
            return Ok(None);
        }
        let is_smaller = match &outcome.small {
            Some(small) => set_smaller(&mut tx, &file.sha256, small).await?,
            None => false,
        };
        if outcome.is_seen {
            sqlx::query(
                "UPDATE attachments
                    SET looked_at = MAX(looked_at, (SELECT step FROM make_smaller))
                  WHERE sha256 = ?",
            )
            .bind(&file.sha256)
            .execute(&mut *tx)
            .await?;
        }
        let mut dropped = 0;
        if outcome.drops_original || is_smaller {
            forget_original(&mut tx, &file.sha256).await?;
            dropped = file.original_size;
        }
        let now = match &outcome.small {
            Some(small) if is_smaller => small.size,
            _ => file.size,
        };
        let is_changed = is_smaller || dropped > 0;
        let (before, after) = match is_changed {
            true => (file.size + dropped, now),
            false => (0, 0),
        };
        sqlx::query(
            "UPDATE make_smaller SET made = made + ?, bytes_before = bytes_before + ?,
                    bytes_after = bytes_after + ?
              WHERE turn = ?",
        )
        .bind(is_changed)
        .bind(before)
        .bind(after)
        .bind(turn)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(Some(is_smaller))
    }

    pub(crate) async fn stored_amounts(&self, scope: Scope) -> anyhow::Result<Amounts> {
        let sql = format!(
            "SELECT CASE WHEN a.content_type LIKE 'image/%' THEN 'pictures'
                         WHEN a.content_type LIKE 'video/%' THEN 'videos'
                         WHEN a.content_type LIKE 'audio/%' THEN 'sounds'
                         ELSE 'others' END AS kind,
                    COUNT(*), SUM(a.size), SUM(a.original_size > 0), SUM(a.original_size)
               FROM attachments a WHERE {} GROUP BY kind",
            scope.sql()
        );
        let rows: Vec<(String, i64, i64, i64, i64)> = sqlx::query_as(AssertSqlSafe(sql))
            .fetch_all(&self.pool)
            .await?;
        let mut amounts = Amounts::default();
        for (kind, files, bytes, kept, kept_bytes) in rows {
            amounts.originals.files += kept;
            amounts.originals.bytes += kept_bytes;
            let amount = Amount { files, bytes };
            match kind.as_str() {
                "pictures" => amounts.pictures = amount,
                "videos" => amounts.videos = amount,
                "sounds" => amounts.sounds = amount,
                _ => amounts.others = amount,
            }
        }
        Ok(amounts)
    }

    /// How many files `step` has not seen, and their bytes.
    pub(crate) async fn unseen_files(&self, step: i64, scope: Scope) -> anyhow::Result<Amount> {
        let sql = format!(
            "SELECT COUNT(*), COALESCE(SUM(a.size), 0) FROM attachments a WHERE {} AND {}",
            unseen(step),
            scope.sql()
        );
        let (files, bytes) = sqlx::query_as(AssertSqlSafe(sql))
            .fetch_one(&self.pool)
            .await?;
        Ok(Amount { files, bytes })
    }

    /// Those of them in which the sorted `points` lie when all are laid end to end, each with how
    /// many points it has. Without points all of them, once.
    pub(crate) async fn unseen_files_at(
        &self,
        step: i64,
        scope: Scope,
        points: &[i64],
    ) -> anyhow::Result<Vec<(Vec<u8>, i64, u32)>> {
        let sql = format!(
            "SELECT a.sha256, a.size FROM attachments a WHERE {} AND {} ORDER BY a.sha256",
            unseen(step),
            scope.sql()
        );
        let is_all = points.is_empty();
        let mut rows = sqlx::query_as::<_, (Vec<u8>, i64)>(AssertSqlSafe(sql)).fetch(&self.pool);
        let mut points = points.iter().copied().peekable();
        let (mut end, mut picked) = (0, Vec::new());
        while let Some((sha256, size)) = rows.try_next().await? {
            end += size;
            let mut hits = u32::from(is_all);
            while points.next_if(|point| *point < end).is_some() {
                hits += 1;
            }
            if hits > 0 {
                picked.push((sha256, size, hits));
            }
            if !is_all && points.peek().is_none() {
                break;
            }
        }
        Ok(picked)
    }

    /// Whether a copy runs, and whether an export does; both read or write many files.
    pub(crate) async fn runs_copy_or_export(&self) -> anyhow::Result<(bool, bool)> {
        Ok(sqlx::query_as(
            "SELECT EXISTS (SELECT 1 FROM discord_imports WHERE state = 'running'),
                    EXISTS (SELECT 1 FROM data_exports WHERE status IN ('queued', 'running'))",
        )
        .fetch_one(&self.pool)
        .await?)
    }
}
