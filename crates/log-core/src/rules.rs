// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The rules by name. Without the feature `broken-rules` each one always holds and this costs nothing.

#[cfg(all(feature = "broken-rules", not(debug_assertions)))]
compile_error!("`broken-rules` is only for the simulator in `sim/` and must never be in a release");

macro_rules! rules {
    ($($(#[$doc:meta])* $name:ident,)*) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
        #[repr(u8)]
        pub enum Rule { $($(#[$doc])* $name,)* }

        impl Rule {
            pub const ALL: &[Self] = &[$(Self::$name),*];
        }
    };
}

rules! {
    /// An answer to a machine that is gone does not count for the next one in the same process.
    OwnAnswers,
    /// Who was asked to close an epoch counts it as closed at once, also while the note is being saved,
    /// so no second machine of that epoch begins.
    ClosedAtOnce,
    /// A run of the epoch in which this host took over last brought only what lies here, also if it
    /// was never level.
    OwnEpoch,
    /// Whoever gives out leases with older notes asks every host for its highest lease before it decides anything.
    CollectFirst,
    /// Until it knows that a host is lost, one that does not answer blocks the Spaces it may hold.
    SilentBlocks,
    /// Whoever answered a later control obeys the one before no more, and closes nothing for it.
    OldTermRefused,
    /// The term is the upper half of an epoch and of a change, so no two that give out leases give the same one.
    TermInEpoch,
    /// A host that lost the notes of its supervisor or its copier counts as lost, with all it has.
    NotesAreLife,
    /// A run never begins before something that was confirmed, or that the taking over found: an
    /// answer older than that is asked for again.
    NotBehind,
    /// What a new run left out is not confirmed by a late answer.
    LeftOut,
    /// A home that closes says everything that was confirmed, also what a run brought with its start.
    ClosedAtAll,
    /// A record exists only once its last part came.
    WholeRecords,
    /// A record that does not follow the head is refused.
    NoHoles,
    /// A run counts only once its `start` and everything before that is there.
    WholeRun,
    /// A Space serves nobody before its start is safe.
    NothingBeforeLevel,
    /// Files that cannot be trusted are fetched and never sent.
    Untrusted,
    /// They are fetched only when the store and every copy that counts have answered.
    FetchFromWhole,
    /// An older last run at the second place means that it missed something.
    LevelRun,
    /// A database that is missing at home was deleted only if a note says so.
    GoneIsNoted,
    /// A new database is named in the level note before the first writer is told that something in it
    /// is confirmed, and a named one that is not there is looked for everywhere.
    NewIsNamed,
    /// What was deleted at the second place does not come back out of an older folder.
    GoneStays,
    /// Which of two logs is the later one is decided by position.
    LogOrder,
    /// A note outside the Space's folder says whether the copies that count or the store have
    /// everything that was confirmed. The other side does not confirm alone before the note changed,
    /// and a copier that began anew asks the side that is named.
    WhoHasAll,
    /// An old home that does not know what was confirmed says what lies on its disk.
    OldHomeTells,
    /// What control compares with is the last commit of a run that began. Notes and openings may be passed over.
    FloorIsChange,
    /// A copy that does not say what it has is asked again.
    AskedAgain,
    /// Every copy that counts must have answered.
    AllCopies,
    /// Answers for another membership are thrown away.
    Membership,
    /// The home, which knows what was confirmed, judges whether a copy has everything.
    HasAll,
    /// The own `closed` mark is read after a put and before confirming.
    ReadMark,
    /// "Stored" from a copy confirms nothing by itself.
    StoredOnlyFrees,
    /// The word of another store is worth nothing.
    StoreNumber,
    /// What a store says counts only while its `ready` is there: one that was emptied has lost its marks too.
    StoreReady,
    /// A chain in the store needs its beginning.
    Beginning,
    /// Without a beginning in the store and without a copy the Space starts anew with a base.
    Rebase,
    /// The same for a Space that sleeps.
    RebaseAsleep,
    /// A sleeping Space that lies nowhere but at home is woken, so that it goes to a second place again.
    WakeAlone,
    /// A copy that says it has nothing has nothing, whatever it said before.
    NothingIsNothing,
    /// A copy that closed an epoch answers `fenced`.
    Fenced,
    /// A segment never gets a name that was used before, whatever the time of day says.
    SegmentNames,
    /// A host that takes over drops its copy's machine first, so that no late write is answered.
    DropCopyFirst,
    /// It ends its own old process first too.
    EndOwnSpace,
    /// The last level run is noted outside the folder as well.
    LevelOutside,
    /// A cut-off fetch is undone before the second files are put back.
    UndoFetchFirst,
    /// After a trial that was not proven the second files are put back.
    SecondFiles,
    /// After a failed sync no database is trusted as it is.
    TouchedAfterFailure,
    /// A copy answers only for what is forced to disk.
    SyncBeforeSafe,
    /// A copy that cannot say all that is safe there says nothing, and is asked again.
    SaysAllOrWaits,
    /// A copy writes only settled records into its databases.
    SettledOnly,
    /// A copy never goes back below what was ordered into its databases, whether that step ended or not.
    NotBelowOrdered,
    /// An `Apply` that was cut off is finished before anything in this copy is read.
    ApplyFinished,
    /// "Closed here" is saved before anything is read.
    CloseFirst,
    /// Every home that may still run is closed.
    CloseAllHomes,
    /// "Closed" says up to which epoch, and an older word does not count for a later one.
    ClosedEpoch,
    /// A home is closed, and what it wrote is read, in every store in which it may still confirm.
    AllStores,
    /// Control asks all that may take over what they have now, and chooses the one with most.
    AskFirst,
    /// Whoever takes over with less than control heard of has not found everything.
    Floor,
    /// The mark of a lost host is in the store before the segments are listed.
    MarkBeforeRead,
    /// What lies before a whole state is deleted only if that state is on the chain.
    CleanOnChain,
    /// The segments of everybody who may have written are read.
    AllWriters,
    /// A trial begins only when the second place has exactly what was there before it.
    TrialAfterAll,
    /// What an unproven trial wrote does not count.
    TrialGoesBack,
    /// The process ends when SQLite gives back its write lock without showing the commit that was handed over.
    ShownIsHandedOver,
    /// What is confirmed enters a run only once its `start` is safe.
    ConfirmedAfterStart,
    /// Of the epochs before, a home counts only what leads to the record it took over at.
    LateRuns,
    /// A former home that takes over keeps its own files if no later run counts.
    OwnDiskCounts,
    /// Files that nobody vouches for do not count against what an old home has of their run.
    OlderFilesShow,
}

#[cfg(not(feature = "broken-rules"))]
#[inline]
pub(crate) fn holds(_: Rule, hit: bool) -> bool {
    hit
}

#[cfg(feature = "broken-rules")]
pub(crate) use broken::holds;

#[cfg(feature = "broken-rules")]
pub mod broken {
    use std::cell::{Cell, RefCell};

    use super::Rule;

    const COUNT: usize = Rule::ALL.len();

    thread_local! {
        static OUT: Cell<Option<Rule>> = Cell::new(named_outside());
        static USED: RefCell<[u64; COUNT]> = const { RefCell::new([0; COUNT]) };
    }

    /// `WITHOUT_RULE=Fenced cargo test --features broken-rules` shows whether a test holds that rule.
    fn named_outside() -> Option<Rule> {
        let name = std::env::var("WITHOUT_RULE").ok()?;
        let named = Rule::ALL.iter().find(|rule| format!("{rule:?}") == name);
        Some(*named.expect("a rule by its name"))
    }

    /// From now on this thread runs without the rule.
    pub fn take_out(rule: Option<Rule>) {
        OUT.set(rule);
    }

    /// All rules hold until the one that is returned here is taken out again.
    pub fn pause() -> Option<Rule> {
        OUT.replace(None)
    }

    /// How often each rule changed what happened, since the last call.
    pub fn used() -> Vec<(Rule, u64)> {
        let counts = USED.replace([0; COUNT]);
        Rule::ALL.iter().copied().zip(counts).collect()
    }

    /// `hit`: the rule would change what happens here. Public for the rules that the program around keeps.
    pub fn holds(rule: Rule, hit: bool) -> bool {
        if hit {
            USED.with_borrow_mut(|used| used[rule as usize] += 1);
        }
        hit && OUT.get() != Some(rule)
    }
}
