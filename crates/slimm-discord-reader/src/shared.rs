// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What every reader of one bot in this process has in common. Discord counts a
//! bot's requests together, and answers a command once, however many lines hear it.

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, LazyLock, Mutex, Weak};

use sha2::{Digest, Sha256};

use crate::consent::Consents;
use crate::fair::Fair;
use crate::limits::Buckets;
use crate::reader::Token;

const REMEMBERED: usize = 256;

pub struct Shared {
    pub buckets: Buckets,
    pub fair: Fair,
    pub consents: Consents,
    /// Commands and presses some line has taken already.
    taken: Mutex<VecDeque<u64>>,
}

type Bot = [u8; 32];
static BOTS: LazyLock<Mutex<HashMap<Bot, Weak<Shared>>>> = LazyLock::new(Mutex::default);

impl Shared {
    pub fn of(api: &str, token: &Token, per_second: u32) -> Arc<Self> {
        let bot: Bot = Sha256::digest(format!("{api}\n{}", token.bare())).into();
        let mut bots = BOTS.lock().expect("nothing panics under this lock");
        bots.retain(|_, shared| shared.strong_count() > 0);
        if let Some(shared) = bots.get(&bot).and_then(Weak::upgrade) {
            return shared;
        }
        let shared = Arc::new(Self {
            buckets: Buckets::default(),
            fair: Fair::new(per_second),
            consents: Consents::default(),
            taken: Mutex::default(),
        });
        bots.insert(bot, Arc::downgrade(&shared));
        shared
    }

    /// Whether this is the first line to hear of an interaction.
    pub fn takes(&self, interaction: u64) -> bool {
        let mut taken = self.taken.lock().expect("nothing panics under this lock");
        if taken.contains(&interaction) {
            return false;
        }
        taken.push_back(interaction);
        if taken.len() > REMEMBERED {
            taken.pop_front();
        }
        true
    }
}
