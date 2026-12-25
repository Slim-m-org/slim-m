// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the machines of a Space ask for, done.

use std::io::{self, Write};
use std::net::Shutdown;
use std::time::Duration;

use log_core::{
    CopyAct, CopyEvent, Entry, Home, HomeAct, HomeEvent, LogAnswer, OpenReply, SpaceId, Version,
};

use super::{BROKEN, Engine, SINCE, TICK, Word, copy_host, no_store, opening};
use crate::copy::Fault;
use crate::copy::databases::{Databases, file_of};
use crate::copy::disk::Job;
use crate::copy::journal::Full;

impl Engine {
    pub(super) fn home_acts(&mut self, space: &SpaceId, acts: Vec<HomeAct>) -> Vec<Word> {
        let mut words = Vec::new();
        for act in acts {
            let now = self.now();
            let Some(one) = self.spaces.get_mut(space) else {
                break;
            };
            let said = match act {
                HomeAct::ToSpace(reply) => {
                    one.level |= reply == OpenReply::Level;
                    opening(reply)
                }
                HomeAct::Reply(reply) => crate::wire::head(&LogAnswer {
                    v: Version::default(),
                    space: space.clone(),
                    since: 0,
                    reply,
                }),
                HomeAct::AskHead { n, since, .. } => {
                    let acts = one.copy.step(now, CopyEvent::AskHead { since });
                    words.extend(self.copy_acts(space, acts, Some(n)));
                    continue;
                }
                HomeAct::Send { entries, .. } => {
                    words.extend(self.send(space, entries));
                    continue;
                }
                HomeAct::ReadStore { n, .. } => {
                    let confirmed = one.home.as_ref().and_then(Home::confirmed);
                    let lost = one.copy.reach().safe < confirmed;
                    let says = no_store(!one.level || lost);
                    words.push(Word::Home(HomeEvent::Store { n, says }));
                    continue;
                }
                HomeAct::Put { n, .. } => {
                    self.say_later(TICK, space, Word::Home(HomeEvent::Put { n, done: false }));
                    continue;
                }
                HomeAct::ReadMark { n, .. } => {
                    let there = Some(false);
                    words.push(Word::Home(HomeEvent::Mark { n, there }));
                    continue;
                }
                HomeAct::NoteWho { n, store } => {
                    one.lease.store_has_all = store;
                    let lease = one.lease;
                    let databases = Databases::of(&self.folder, space);
                    match databases.and_then(|it| it.save_lease(lease)) {
                        Ok(()) => words.push(Word::Home(HomeEvent::Noted(n))),
                        Err(err) => eprintln!("copy: {space}: who has everything: {err}"),
                    }
                    continue;
                }
                HomeAct::CopyForgot(_) => {
                    eprintln!("copy: {space}: ALARM: the copy says that it has nothing");
                    continue;
                }
                HomeAct::BothOlder { at, known } => {
                    eprintln!(
                        "copy: {space}: ALARM: home and copy are both at {at}, and {known} was known"
                    );
                    continue;
                }
                HomeAct::Drop(at) => {
                    one.bytes.retain(|key, _| *key > at);
                    continue;
                }
                HomeAct::EndSpace => {
                    self.hang_up(space);
                    continue;
                }
                HomeAct::Obeys(_) | HomeAct::Wake => continue,
            };
            if let (Ok(bytes), Some((_, to))) = (said, &one.caller)
                && (&*to).write_all(&bytes).is_err()
            {
                // The reader of this connection notices.
                let _ = to.shutdown(Shutdown::Both);
            }
        }
        words
    }

    /// The line from the home to the copy, with the faults a test asked for.
    fn send(&mut self, space: &SpaceId, entries: Vec<Entry>) -> Vec<Word> {
        let mut words = Vec::new();
        for entry in entries {
            let fault = file_of(&entry.record).and_then(|file| self.faults.get(file));
            let fault = fault.copied().unwrap_or_default();
            let breaks = matches!(fault, Fault::Deaf | Fault::Silent);
            if fault != Fault::Deaf {
                let since = SINCE;
                words.push(Word::Copy(CopyEvent::Record { since, entry }));
            }
            if breaks {
                if let Some(one) = self.spaces.get_mut(space) {
                    one.mute = true;
                }
                words.push(Word::Home(HomeEvent::Down(copy_host())));
                self.say_later(BROKEN, space, Word::LineUp);
                break;
            }
        }
        words
    }

    /// `asked`: the number of the question for a head that these answer.
    pub(super) fn copy_acts(
        &mut self,
        space: &SpaceId,
        acts: Vec<CopyAct>,
        asked: Option<u64>,
    ) -> Vec<Word> {
        let mut words = Vec::new();
        for act in acts {
            let Some(one) = self.spaces.get_mut(space) else {
                break;
            };
            match act {
                CopyAct::Head(head) => {
                    if let Some(n) = asked.filter(|_| !one.mute) {
                        let host = copy_host();
                        let word = Word::Home(HomeEvent::Head { n, host, head });
                        self.say_later(self.away, space, word);
                    }
                }
                CopyAct::Reply(reply) => {
                    if !one.mute {
                        let late = self.lateness();
                        let event = HomeEvent::Reply {
                            host: copy_host(),
                            since: SINCE,
                            reply,
                        };
                        self.say_later(self.away + late, space, Word::Home(event));
                    }
                }
                CopyAct::Write { n, entries } => match self.write(space, entries) {
                    Ok(()) => drop(self.to_sync.send((space.clone(), n))),
                    Err(_) => words.push(Word::Copy(CopyEvent::Failed(n))),
                },
                CopyAct::Apply { n, entries, state } => {
                    let lies = entries
                        .iter()
                        .filter_map(|it| one.lies.get(&it.at).cloned());
                    let _ = self.to_databases.send(Job::Apply {
                        space: space.clone(),
                        n,
                        entries: lies.collect(),
                        state,
                    });
                }
                CopyAct::ReadStore { n, .. } => {
                    let says = no_store(true);
                    words.push(Word::Copy(CopyEvent::Store { n, says }));
                }
                CopyAct::Put { n, .. } | CopyAct::PutState { n, .. } => {
                    let failed = Word::Copy(CopyEvent::Put { n, done: false });
                    self.say_later(TICK, space, failed);
                }
                // Both follow only from what a store has.
                CopyAct::Adopt { n, .. } => words.push(Word::Copy(CopyEvent::Failed(n))),
                CopyAct::Drop(_) => {}
            }
        }
        words
    }

    /// One answer can speak for the records of several files, so the slowest one counts.
    fn lateness(&self) -> Duration {
        let late = self.faults.values().filter_map(|fault| match fault {
            Fault::Late(by) => Some(*by),
            _ => None,
        });
        late.max().unwrap_or_default()
    }

    fn write(&mut self, space: &SpaceId, entries: Vec<Entry>) -> io::Result<()> {
        let fails = |entry: &Entry| {
            let fault = file_of(&entry.record).and_then(|file| self.faults.get(file));
            fault == Some(&Fault::Fails)
        };
        if entries.iter().any(fails) {
            return Err(io::ErrorKind::StorageFull.into());
        }
        let one = self.spaces.get_mut(space).ok_or(io::ErrorKind::NotFound)?;
        let with_bytes = |entry: Entry| {
            let bytes = one.bytes.get(&entry.at).cloned();
            let bytes = bytes.filter(|bytes| bytes.len() as u64 == entry.len);
            let missing = io::Error::other(format!("the bytes of {} are gone", entry.at));
            let bytes = bytes.ok_or(missing)?;
            let sent = crate::wire::now();
            Ok(Full { entry, sent, bytes })
        };
        let records = entries.into_iter().map(with_bytes);
        let records = records.collect::<io::Result<Vec<_>>>()?;
        let lies = self.journal.add(space, records)?;
        one.lies
            .extend(lies.into_iter().map(|it| (it.entry.at, it)));
        Ok(())
    }
}
