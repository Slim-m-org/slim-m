// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What lies at home against what the second place has, file by file.

use std::collections::BTreeMap;

use crate::rules::{Rule, holds};
use crate::{AtRest, DbFile, FileAtHome, FilePlan, Mark, Open, Position, Run, Standing, Trust};

/// Two logs that cannot both be true.
pub struct Contradiction;

/// The state of a place that this run may go on after. A trial's end counts only for its own
/// version, and only if the files at home are exactly that.
pub fn usable<'a>(standing: &'a Standing, open: &Open) -> &'a Standing {
    let own = standing.before_trial.is_some()
        && standing.version.as_ref() == Some(&open.version)
        && same(open, standing);
    if own { standing } else { standing.counting() }
}

fn same(open: &Open, standing: &Standing) -> bool {
    let Some(files) = &open.files else {
        return false;
    };
    let is = |(file, home): (&DbFile, &FileAtHome)| {
        home.trust == Trust::Whole && standing.files.get(file) == Some(&home.mark)
    };
    files.len() == standing.files.len() && files.iter().all(is)
}

pub fn any_has(open: &Open, trust: Trust) -> bool {
    let files = open.files.as_ref();
    files.is_some_and(|files| files.values().any(|home| home.trust == trust))
}

/// Whether a file goes out whole that somebody may have written to since.
pub fn touched_goes_whole(open: &Open, plans: &BTreeMap<DbFile, FilePlan>) -> bool {
    plans.iter().any(|(file, plan)| {
        let home = open.files.as_ref().and_then(|files| files.get(file));
        let touched = home.is_some_and(|home| home.trust == Trust::Touched);
        touched && *plan == FilePlan::SendWhole
    })
}

/// A database that must be here is not, and this state does not know it either.
pub fn lacks_one(open: &Open, there: Option<&Standing>) -> bool {
    let known = |file: &DbFile| {
        there.is_some_and(|it| it.files.contains_key(file) || it.gone.contains_key(file))
    };
    !open.missing.iter().all(known)
}

/// Whether a fetch from a state before `last` could take something away. A whole folder of that run
/// has everything any writer was told is safe, so there a fetch only adds, or renews what was touched. A database
/// that is neither there nor named as missing was never told to be safe.
pub fn takes_away(open: &Open, plans: &BTreeMap<DbFile, FilePlan>, last: Position) -> bool {
    let older = open.level < last.run || open.files.is_none();
    let home = |file: &DbFile| open.files.as_ref()?.get(file);
    plans.iter().any(|(file, plan)| {
        let sure = home(file).filter(|home| !older && home.trust != Trust::Unproven);
        match plan {
            FilePlan::Fetch { mark } => match home(file) {
                Some(home) => sure.is_none() && home.mark != *mark,
                None => older || open.missing.contains(file),
            },
            FilePlan::Remove => sure.is_none(),
            _ => false,
        }
    })
}

/// What lies at home, as far as a comparison needs it.
pub struct Here<'a> {
    pub level: Run,
    pub files: Option<&'a BTreeMap<DbFile, FileAtHome>>,
    pub gone: &'a BTreeMap<DbFile, Position>,
}

/// `there` is of the last level run here or of a later one.
pub fn compare(
    here: &Here<'_>,
    there: &Standing,
) -> Result<BTreeMap<DbFile, FilePlan>, Contradiction> {
    let none = BTreeMap::new();
    let home = here.files.unwrap_or(&none);
    let later_run = holds(Rule::LevelRun, there.at.run > here.level);
    let mut plans = BTreeMap::new();
    for (file, home) in home {
        let fetch = |mark: &Mark| FilePlan::Fetch { mark: mark.clone() };
        let trust = if holds(Rule::Untrusted, home.trust != Trust::Whole) {
            home.trust
        } else {
            Trust::Whole
        };
        let plan = match (there.files.get(file), trust) {
            (Some(mark), Trust::Whole) if home.mark == *mark => FilePlan::Keep,
            (Some(mark), Trust::Touched) if home.mark == *mark => fetch(mark),
            (Some(mark), _) if later_run || trust == Trust::Unproven => fetch(mark),
            (Some(mark), Trust::Whole) => file_plan(home, mark, there)?,
            // What is under the log may have changed, so the log alone would not do.
            (Some(mark), _) => match file_plan(home, mark, there)? {
                FilePlan::SendFrom { .. } => FilePlan::SendWhole,
                plan => plan,
            },
            (None, trust) if later_run || trust == Trust::Unproven => FilePlan::Remove,
            (None, _) if holds(Rule::GoneStays, was_deleted(file, home, there)) => FilePlan::Remove,
            (None, _) => FilePlan::SendWhole,
        };
        plans.insert(file.clone(), plan);
    }
    for (file, mark) in &there.files {
        let noted = here.gone.get(file).is_some_and(|gone| *gone > there.at);
        let missing = holds(Rule::GoneIsNoted, !noted || file.is_main());
        let plan = if later_run || missing || here.files.is_none() {
            FilePlan::Fetch { mark: mark.clone() }
        } else {
            FilePlan::SendGone
        };
        plans.entry(file.clone()).or_insert(plan);
    }
    Ok(plans)
}

/// This is what an older folder still has, and not a database that was made again since.
fn was_deleted(file: &DbFile, home: &FileAtHome, there: &Standing) -> bool {
    let gone = there.gone.get(file);
    gone.is_some_and(|gone| home.follows_at.is_none_or(|at| at < *gone))
}

/// Whether this state has everything that lies there; only then nothing would be sent from there.
pub fn has_all_of(there: &Standing, rest: &AtRest) -> bool {
    let here = Here {
        // Of another epoch: the number says nothing about which one is later.
        level: if there.at.epoch > rest.epoch {
            0
        } else {
            rest.level
        },
        files: Some(&rest.files),
        gone: &rest.gone,
    };
    if there.at.in_run() < (rest.epoch, rest.level) {
        return false;
    }
    let fetched = |plan: &FilePlan| {
        matches!(
            plan,
            FilePlan::Keep | FilePlan::Fetch { .. } | FilePlan::Remove
        )
    };
    compare(&here, there).is_ok_and(|plans| plans.values().all(fetched))
}

fn file_plan(
    home: &FileAtHome,
    there: &Mark,
    standing: &Standing,
) -> Result<FilePlan, Contradiction> {
    let send_from = FilePlan::SendFrom {
        mark: there.clone(),
    };
    let fetch = FilePlan::Fetch {
        mark: there.clone(),
    };
    if home.mark.log == there.log {
        return match home.mark.end.cmp(&there.end) {
            std::cmp::Ordering::Greater => Ok(send_from),
            std::cmp::Ordering::Less => Ok(fetch),
            std::cmp::Ordering::Equal => Err(Contradiction),
        };
    }
    if home.log_follows.as_ref() == Some(there) {
        return Ok(send_from);
    }
    let there_is_later = home.follows_at.is_some_and(|at| at <= standing.at);
    Ok(if holds(Rule::LogOrder, there_is_later) {
        fetch
    } else {
        FilePlan::SendWhole
    })
}
