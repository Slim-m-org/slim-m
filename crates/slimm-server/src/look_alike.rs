// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which names a reader could take for one another.

use unicode_normalization::UnicodeNormalization;

use crate::hidden_chars::{fold_accents, fold_name};

const CYRILLIC: &str = "авекмнорстухіјѕһԁԛԝӏ";
const CYRILLIC_AS: &str = "abekmhopctyxijshdqwl";
const GREEK: &str = "αβεικνορτυχ";
const GREEK_AS: &str = "abeikvoptux";

/// The Latin letter that a lowercase `c` is drawn like, or `c` itself.
pub(crate) fn look_alike(c: char) -> char {
    [(CYRILLIC, CYRILLIC_AS), (GREEK, GREEK_AS)]
        .iter()
        .find_map(|(from, to)| {
            from.chars()
                .position(|f| f == c)
                .and_then(|at| to.chars().nth(at))
        })
        .unwrap_or(c)
}

/// The Latin letter that a Greek capital is drawn like where its small form is not.
fn capital_look_alike(c: char) -> char {
    match c {
        '\u{396}' => 'Z',
        '\u{397}' => 'H',
        '\u{39c}' => 'M',
        '\u{39d}' => 'N',
        '\u{3a5}' => 'Y',
        other => other,
    }
}

/// What is left of `name` without what the eye skips or confuses: two names with the same look
/// pass for each other. A name without letters or digits is compared as it is, and a `|` counts as
/// a letter only within a word, since between words it separates.
pub(crate) fn look(name: &str) -> String {
    let name: String = name.nfkd().map(capital_look_alike).collect();
    let folded = fold_name(&name);
    let letters: String = fold_accents(&folded)
        .split_whitespace()
        .filter(|word| word.contains(char::is_alphanumeric))
        .flat_map(str::chars)
        .filter(|c| c.is_alphanumeric() || *c == '|')
        .map(|c| match look_alike(c) {
            '0' => 'o',
            '1' | 'i' | '|' | '\u{131}' => 'l',
            '\u{251}' => 'a',
            other => other,
        })
        .collect();
    match letters.is_empty() {
        true => folded,
        false => letters,
    }
}

#[cfg(test)]
mod tests {
    use super::{CYRILLIC, CYRILLIC_AS, GREEK, GREEK_AS, look};

    #[test]
    fn the_look_alike_lists_pair_up() {
        assert_eq!(CYRILLIC.chars().count(), CYRILLIC_AS.chars().count());
        assert_eq!(GREEK.chars().count(), GREEK_AS.chars().count());
    }

    #[test]
    fn names_that_pass_for_each_other_look_alike() {
        for name in [
            "nick li",
            "nick-li",
            "N1ck L1",
            "@Nick Li",
            "N\u{ed}ck Li",
            "Ni\u{441}k Li",
            "\u{ff2e}ick Li",
            "\u{39d}ick Li",
            "N\u{131}ck L|",
        ] {
            assert_eq!(look(name), look("Nick Li"), "{name:?}");
        }
        for (one, other) in [
            ("\u{39c}\u{397}\u{396}\u{3a5}", "mhzy"),
            ("\u{251}dmin", "admin"),
            ("Nick | Dev", "nick dev"),
        ] {
            assert_eq!(look(one), look(other), "{one:?}");
        }
        assert_ne!(look("reviewer"), look("Nick Li"));
        assert_ne!(look("Nick Li 2"), look("Nick Li"));
    }

    #[test]
    fn names_without_letters_are_still_told_apart() {
        assert_ne!(look("\u{1f600}"), look("\u{1f680}"));
        assert_eq!(look("\u{1f600}"), look("\u{1f600} "));
    }
}
