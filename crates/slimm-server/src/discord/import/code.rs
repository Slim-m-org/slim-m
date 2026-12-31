// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The code the owner of the Discord server types. It has a place of its own, because everything
//! else about a copy is locked while that connects, and a code is asked for meanwhile.

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use argon2::password_hash::rand_core::{OsRng, RngCore};
use uuid::Uuid;

/// How long an owner has to type it.
pub(super) const LASTS: Duration = Duration::from_secs(15 * 60);

pub(in crate::discord) fn new_code() -> String {
    const LETTERS: &[u8; 32] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    let mut random = [0u8; 8];
    OsRng.fill_bytes(&mut random);
    let picked = random.map(|byte| LETTERS[usize::from(byte & 31)] as char);
    let (first, second) = picked.split_at(4);
    format!(
        "{}-{}",
        first.iter().collect::<String>(),
        second.iter().collect::<String>()
    )
}

/// The open code, the copy it is for, and until when it counts.
#[derive(Clone, Default)]
pub(super) struct CodePlace(Arc<Mutex<Option<(Uuid, String, Instant)>>>);

impl CodePlace {
    pub fn show(&self, import: Uuid, code: String) {
        *self.0.lock().expect("nothing panics under this lock") =
            Some((import, code, Instant::now() + LASTS));
    }

    /// A later copy may have put its own here already, and that stays.
    pub fn clear(&self, import: Uuid) {
        let mut place = self.0.lock().expect("nothing panics under this lock");
        if place.as_ref().is_some_and(|(id, ..)| *id == import) {
            *place = None;
        }
    }

    /// The code of a copy and for how many seconds it still counts.
    pub fn of(&self, import: Uuid) -> Option<(String, u64)> {
        let place = self.0.lock().expect("nothing panics under this lock");
        let (_, code, until) = place.as_ref().filter(|(id, ..)| *id == import)?;
        let left = until.checked_duration_since(Instant::now())?;
        Some((code.clone(), left.as_secs()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_copy_that_ends_late_leaves_the_code_of_the_next() {
        let (old, new) = (Uuid::now_v7(), Uuid::now_v7());
        let place = CodePlace::default();
        place.show(old, new_code());
        place.show(new, "ABCD-EFGH".to_owned());
        place.clear(old);
        assert_eq!(place.of(new).unwrap().0, "ABCD-EFGH");
        assert_eq!(place.of(old), None);
        place.clear(new);
        assert_eq!(place.of(new), None);
    }
}
