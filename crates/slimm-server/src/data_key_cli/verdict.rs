// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What `check-data-key` concludes about a key: what the server's start gate would. The gate never
//! opens a profile picture, so pictures decide only when nothing else sealed could prove the key.

use crate::store::KeyStanding;

/// The sealed profile pictures a database records, and how many of them a key was tried on.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Pictures {
    pub sealed: usize,
    pub opened: usize,
    pub failed: usize,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Verdict {
    /// Nothing in the database is sealed.
    NothingSealed,
    /// A server starts on the key; `unopened` names what it still cannot open.
    Admitted {
        allowed_earlier: bool,
        unopened: Vec<String>,
    },
    /// A server would refuse the key, or it opens none of the pictures that are all there is.
    Refused { unopened: Vec<String> },
    /// Sealed pictures are all there is, and none could be tried.
    Untried,
}

pub fn judge(standing: &KeyStanding, pictures: Pictures) -> Verdict {
    let mut unopened: Vec<String> = standing.unopened.iter().map(|&w| w.to_owned()).collect();
    if pictures.failed > 0 {
        let tried = pictures.opened + pictures.failed;
        unopened.push(format!(
            "profile pictures ({} of {tried} tried)",
            pictures.failed
        ));
    }
    let opens_some = standing.opens_any || pictures.opened > 0;
    let unproven = !opens_some && !standing.allowed_earlier && !unopened.is_empty();
    if !standing.starts_server() || unproven {
        return Verdict::Refused { unopened };
    }
    if unopened.is_empty() && !opens_some {
        return match pictures.sealed {
            0 => Verdict::NothingSealed,
            _ => Verdict::Untried,
        };
    }
    Verdict::Admitted {
        allowed_earlier: standing.allowed_earlier && !unopened.is_empty(),
        unopened,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn standing(unopened: &[&'static str], opens_any: bool, allowed: bool) -> KeyStanding {
        KeyStanding {
            unopened: unopened.to_vec(),
            opens_any,
            allowed_earlier: allowed,
        }
    }

    fn pictures(sealed: usize, opened: usize, failed: usize) -> Pictures {
        Pictures {
            sealed,
            opened,
            failed,
        }
    }

    fn refused(names: &[&str]) -> Verdict {
        Verdict::Refused {
            unopened: names.iter().map(|&n| n.to_owned()).collect(),
        }
    }

    fn admitted(allowed_earlier: bool, names: &[&str]) -> Verdict {
        Verdict::Admitted {
            allowed_earlier,
            unopened: names.iter().map(|&n| n.to_owned()).collect(),
        }
    }

    #[test]
    fn the_rows_the_start_gate_checks_decide_as_the_gate_does() {
        let none = Pictures::default();
        assert_eq!(
            judge(&standing(&[], true, false), none),
            admitted(false, &[])
        );
        let module = &["module secrets"];
        assert_eq!(judge(&standing(module, true, false), none), refused(module));
        assert_eq!(
            judge(&standing(module, false, true), none),
            admitted(true, module)
        );
    }

    #[test]
    fn an_allowance_never_covers_an_identity_the_key_cannot_open() {
        let identity = &["server identity", "module secrets"];
        let verdict = judge(&standing(identity, false, true), Pictures::default());
        assert_eq!(verdict, refused(identity));
    }

    #[test]
    fn pictures_alone_prove_or_disprove_a_key() {
        let rows = standing(&[], false, false);
        assert_eq!(judge(&rows, pictures(0, 0, 0)), Verdict::NothingSealed);
        assert_eq!(judge(&rows, pictures(2, 0, 0)), Verdict::Untried);
        assert_eq!(
            judge(&rows, pictures(2, 0, 1)),
            refused(&["profile pictures (1 of 1 tried)"])
        );
        assert_eq!(judge(&rows, pictures(2, 1, 0)), admitted(false, &[]));
        assert_eq!(
            judge(&rows, pictures(3, 1, 2)),
            admitted(false, &["profile pictures (2 of 3 tried)"])
        );
    }

    #[test]
    fn pictures_a_proven_key_cannot_open_are_named_not_refused() {
        let named = admitted(false, &["profile pictures (1 of 1 tried)"]);
        assert_eq!(judge(&standing(&[], true, false), pictures(1, 0, 1)), named);
        let allowed = admitted(true, &["profile pictures (1 of 1 tried)"]);
        assert_eq!(
            judge(&standing(&[], false, true), pictures(1, 0, 1)),
            allowed
        );
    }
}
