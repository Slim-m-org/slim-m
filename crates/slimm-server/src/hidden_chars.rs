// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one classifier for characters that change what a reader sees without
//! changing what the text does (trojan source, CVE-2021-42574).

use std::borrow::Cow;

/// True for a character that changes or hides what a reader sees: a control,
/// a text-direction mark, or one that draws nothing at all. `pub(crate)` so
/// names, status lines, presence, labels, code runs and module manifests all
/// refuse the same set: there were three lists, and they disagreed.
///
/// The blank ones are here because a label made only of U+3164 or U+2800
/// passed the direction-only list and rendered as an empty button. U+FE0F is
/// deliberately absent: it is what makes a heart an emoji. Together with
/// [`is_variation_selector`] this covers every Default_Ignorable_Code_Point.
pub(crate) fn is_hidden_char(c: char) -> bool {
    c.is_control()
        || matches!(c,
            '\u{00AD}'                 // soft hyphen
            | '\u{034F}'               // combining grapheme joiner
            | '\u{061C}'               // Arabic letter mark
            | '\u{115F}'..='\u{1160}'  // hangul choseong and jungseong fillers
            | '\u{17B4}'..='\u{17B5}'  // khmer inherent vowels, drawn as nothing
            | '\u{180E}'               // mongolian vowel separator
            | '\u{200B}'..='\u{200F}'  // zero-width space and joiners, LRM, RLM
            | '\u{2028}'..='\u{2029}'  // line and paragraph separators
            | '\u{202A}'..='\u{202E}'  // bidi embeddings and overrides
            | '\u{2060}'..='\u{206F}'  // word joiner, invisible operators, bidi isolates
            | '\u{2800}'               // braille blank
            | '\u{3164}'               // hangul filler
            | '\u{FEFF}'               // zero-width no-break space / BOM
            | '\u{FFA0}'               // halfwidth hangul filler
            | '\u{FFF0}'..='\u{FFFC}'  // reserved specials, interlinear annotation, object replacement
            | '\u{1BCA0}'..='\u{1BCA3}' // shorthand format controls
            | '\u{1D173}'..='\u{1D17A}' // musical symbol formatting
            | '\u{E0000}'..='\u{E00FF}' // tag characters and reserved ignorables
            | '\u{E01F0}'..='\u{E0FFF}' // reserved ignorables
        )
}

/// A variation selector draws nothing alone. Kept out of [`is_hidden_char`]
/// because names legitimately use them; a label of only these reads as blank.
pub(crate) fn is_variation_selector(c: char) -> bool {
    matches!(c,
        '\u{180B}'..='\u{180D}'
        | '\u{180F}'
        | '\u{FE00}'..='\u{FE0F}'
        | '\u{E0100}'..='\u{E01EF}')
}

/// What a part of an embed that draws nothing is stored as.
pub(crate) const SPACER: &str = "\u{200B}";

/// True when `text` draws nothing at all: only whitespace, hidden characters and variation selectors.
pub(crate) fn draws_nothing(text: &str) -> bool {
    text.chars()
        .all(|c| c.is_whitespace() || is_hidden_char(c) || is_variation_selector(c))
}

/// A hidden character in multi-line prose, where line breaks and tabs are ordinary text.
pub(crate) fn is_hidden_in_prose(c: char) -> bool {
    !matches!(c, '\t' | '\n' | '\r') && is_hidden_char(c)
}

/// A character a message would strip: a control other than a line break or tab, or a bidi override.
pub(crate) fn is_reading_rewrite_in_prose(c: char) -> bool {
    (c.is_control() && !matches!(c, '\t' | '\n' | '\r')) || matches!(c, '\u{202D}' | '\u{202E}')
}

/// What a member would read `name` as: compatibility-folded (fullwidth and look-alike
/// forms), without ignorable characters, case-folded, and without a leading `@`.
pub(crate) fn fold_name(name: &str) -> String {
    use unicode_normalization::UnicodeNormalization;
    let folded: String = name
        .nfkc()
        .filter(|c| !is_hidden_char(*c) && !is_variation_selector(*c))
        .collect();
    folded.trim_start_matches('@').trim().to_lowercase()
}

/// `text` without accents or case, so that `bjorn` finds `Bj\u{f6}rn`, as the app's search does.
pub(crate) fn fold_accents(text: &str) -> String {
    use unicode_normalization::UnicodeNormalization;
    use unicode_normalization::char::is_combining_mark;
    text.nfkd()
        .filter(|c| !is_combining_mark(*c))
        .flat_map(char::to_lowercase)
        .fold(String::with_capacity(text.len()), |mut out, c| {
            match c {
                '\u{f8}' => out.push('o'),
                '\u{142}' => out.push('l'),
                '\u{111}' => out.push('d'),
                '\u{e6}' => out.push_str("ae"),
                '\u{153}' => out.push_str("oe"),
                '\u{df}' => out.push_str("ss"),
                c => out.push(c),
            }
            out
        })
}

/// A control other than a line break or tab, or a bidi override. These rewrite how the
/// text around them reads (a spoofed `.exe`, a terminal escape), and nothing a person
/// types needs them; embeddings and isolates stay, since mixed-direction text relies on them.
fn rewrites_reading(c: char) -> bool {
    (c.is_control() && c != '\n' && c != '\t') || matches!(c, '\u{202D}' | '\u{202E}')
}

/// `text` without [`rewrites_reading`] characters; `\r\n` and a lone `\r` become `\n`.
pub(crate) fn strip_reading_rewrites(text: &str) -> Cow<'_, str> {
    if !text.chars().any(rewrites_reading) {
        return Cow::Borrowed(text);
    }
    let lines = text.replace("\r\n", "\n").replace('\r', "\n");
    Cow::Owned(lines.chars().filter(|c| !rewrites_reading(*c)).collect())
}

pub(crate) const ZWJ: char = '\u{200D}';
/// The combining grapheme joiner: draws nothing, but stacked diacritics carry it between marks.
const CGJ: char = '\u{034F}';
pub(crate) const TAG_FLAG_BASE: char = '\u{1F3F4}';
pub(crate) const TAG_END: char = '\u{E007F}';

pub(crate) fn is_tag_letter(c: char) -> bool {
    matches!(c, '\u{E0020}'..='\u{E007E}')
}

pub(crate) fn is_pictographic(c: char) -> bool {
    matches!(c,
        '\u{00A9}' | '\u{00AE}' | '\u{203C}' | '\u{2049}' | '\u{2122}' | '\u{2139}'
        | '\u{2190}'..='\u{21FF}'
        | '\u{2300}'..='\u{23FF}'
        | '\u{24C2}'
        | '\u{25A0}'..='\u{27BF}'
        | '\u{2900}'..='\u{297F}'
        | '\u{2B00}'..='\u{2BFF}'
        | '\u{3030}' | '\u{303D}' | '\u{3297}' | '\u{3299}'
        | '\u{1F000}'..='\u{1FAFF}')
}

/// `text` as one line without hidden characters, joined emoji kept whole: for text from
/// elsewhere that would be refused as a heading or a label.
pub(crate) fn one_line(text: &str) -> String {
    let mut line = String::with_capacity(text.len());
    let mut rest = text.chars().peekable();
    while let Some(c) = rest.next() {
        let joins = c == ZWJ
            && line.ends_with(|before| is_pictographic(before) || before == '\u{FE0F}')
            && rest.peek().is_some_and(|after| is_pictographic(*after));
        match c {
            '\n' | '\r' | '\t' => line.push(' '),
            _ if joins || !is_hidden_char(c) => line.push(c),
            _ => {}
        }
    }
    line
}

/// A name that another service gave, as it may be stored and shown.
pub(crate) fn name_from_elsewhere(name: &str, most_chars: usize) -> String {
    one_line(name).trim().chars().take(most_chars).collect()
}

/// `text` for a terminal: whatever would steer it, or hide, is written out.
pub(crate) fn written_out(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match is_hidden_char(c) {
            true => out.extend(c.escape_unicode()),
            false => out.push(c),
        }
    }
    out
}

/// [`one_line`] for a control's label, where not even a joined emoji may hide anything.
pub(crate) fn plain_label(text: &str) -> String {
    let line = one_line(text);
    let plain: String = line.chars().filter(|c| !is_hidden_char(*c)).collect();
    plain.trim().to_owned()
}

/// True when `text` holds a hidden character that is not part of an emoji
/// sequence or a mark run. A zero width joiner is allowed only between two emoji,
/// tag characters only as the subdivision flag `U+1F3F4 tags... U+E007F`, and
/// [`CGJ`] only after a character that is neither whitespace nor hidden (a mark
/// counts) or after another [`CGJ`] there, so stacked marks pass and a bare one fails.
pub(crate) fn hides_text_outside_emoji(text: &str) -> bool {
    let chars: Vec<char> = text.chars().collect();
    let mut i = 0;
    let mut after_drawn = false;
    while i < chars.len() {
        let c = chars[i];
        let continues_a_cluster = c == CGJ && after_drawn;
        after_drawn = continues_a_cluster || !(c.is_whitespace() || is_hidden_char(c));
        if c == ZWJ {
            let after_emoji =
                i > 0 && (is_pictographic(chars[i - 1]) || chars[i - 1] == '\u{FE0F}');
            let before_emoji = chars.get(i + 1).is_some_and(|n| is_pictographic(*n));
            if !(after_emoji && before_emoji) {
                return true;
            }
        } else if c == TAG_FLAG_BASE {
            let tags = chars[i + 1..]
                .iter()
                .take_while(|t| is_tag_letter(**t))
                .count();
            let closed = chars.get(i + 1 + tags) == Some(&TAG_END);
            if tags > 0 && closed {
                i += tags + 2;
                continue;
            }
        } else if is_hidden_char(c) && !continues_a_cluster {
            return true;
        }
        i += 1;
    }
    false
}

#[cfg(test)]
mod tests {
    use super::{
        draws_nothing, fold_name, hides_text_outside_emoji, is_hidden_char, is_pictographic,
        is_variation_selector, name_from_elsewhere, one_line, strip_reading_rewrites, written_out,
    };

    #[test]
    fn only_invisible_text_draws_nothing() {
        for blank in [
            "",
            " \n",
            "\u{200B}",
            "\u{2800}\u{FE0F}",
            "\u{3164}\u{00A0}",
        ] {
            assert!(draws_nothing(blank), "{blank:?}");
        }
        for drawn in [
            "a",
            "\u{200B}a",
            "\u{2764}\u{FE0F}",
            "\u{1F468}\u{200D}\u{1F469}",
        ] {
            assert!(!draws_nothing(drawn), "{drawn:?}");
        }
    }

    #[test]
    fn foreign_text_becomes_one_plain_line() {
        assert_eq!(one_line("a\nb\u{200B}c\u{202E}"), "a bc");
        let joined = "\u{1F9D1}\u{200D}\u{1F4BB}";
        assert_eq!(one_line(joined), joined);
        assert!(!hides_text_outside_emoji(&one_line("x\u{200D}y")));
    }

    #[test]
    fn controls_and_overrides_are_stripped_and_line_breaks_kept() {
        assert_eq!(strip_reading_rewrites("a\r\nb\tc\nd"), "a\nb\tc\nd");
        assert_eq!(
            strip_reading_rewrites("x\u{0}\u{1B}\u{85}\u{202D}\u{202E}y"),
            "xy"
        );
        assert_eq!(
            strip_reading_rewrites("\u{200E}keep\u{200F}"),
            "\u{200E}keep\u{200F}"
        );
    }

    #[test]
    fn a_lone_carriage_return_is_a_line_break() {
        assert_eq!(strip_reading_rewrites("one\rtwo"), "one\ntwo");
        assert_eq!(strip_reading_rewrites("a\r\rb\r\n\rc"), "a\n\nb\n\nc");
    }

    #[test]
    fn bidi_embeddings_and_isolates_are_kept_for_mixed_direction_text() {
        for kept in [
            "\u{5E9}\u{5DC}\u{5D5}\u{5DD} \u{2068}abc 123\u{2069}",
            "\u{2066}ltr\u{2069} \u{2067}rtl\u{2069}",
            "\u{202A}ltr\u{202C} \u{202B}rtl\u{202C}",
        ] {
            assert_eq!(strip_reading_rewrites(kept), kept, "{kept:?}");
        }
    }

    #[test]
    fn default_ignorable_characters_are_all_classified() {
        for c in [
            '\u{1D173}',
            '\u{1D17A}',
            '\u{1BCA0}',
            '\u{1BCA3}',
            '\u{FFF0}',
            '\u{FFF8}',
            '\u{E0080}',
            '\u{E00FF}',
            '\u{E01F0}',
            '\u{E0FFF}',
        ] {
            assert!(is_hidden_char(c), "{c:?}");
            assert!(draws_nothing(&c.to_string()), "{c:?}");
        }
        assert!(is_variation_selector('\u{180F}'));
        assert!(draws_nothing("\u{FE0F}\u{FE00}"));
    }

    #[test]
    fn folded_names_ignore_width_case_and_invisible_marks() {
        assert_eq!(fold_name("@\u{FF21}dmin\u{FE0F}"), "admin");
        assert_eq!(fold_name("Ad\u{200B}min"), "admin");
        assert_eq!(fold_name("\u{FF45}veryone"), "everyone");
    }

    #[test]
    fn variation_selectors_are_modifiers_not_hidden_characters() {
        for selector in [
            '\u{180B}',
            '\u{180D}',
            '\u{FE00}',
            '\u{FE0E}',
            '\u{FE0F}',
            '\u{E0100}',
            '\u{E01EF}',
        ] {
            assert!(is_variation_selector(selector), "{selector:?}");
            assert!(!is_hidden_char(selector), "{selector:?}");
        }
        for other in ['a', '\u{180E}', '\u{FE10}', '\u{E01F0}', '\u{2764}'] {
            assert!(!is_variation_selector(other), "{other:?}");
        }
    }

    #[test]
    fn hidden_characters_are_told_apart_from_ordinary_text() {
        for hidden in [
            '\u{202E}',
            '\u{200B}',
            '\u{061C}',
            '\u{0}',
            '\u{2066}',
            '\u{2060}',
            '\u{FEFF}',
            '\u{3164}',
            '\u{2800}',
            '\u{2062}',
            '\u{FFA0}',
            '\u{FFFC}',
            '\u{00AD}',
            '\u{034F}',
            '\u{115F}',
            '\u{180E}',
            '\u{206A}',
            '\u{2028}',
            '\u{E0041}',
        ] {
            assert!(is_hidden_char(hidden), "{hidden:?}");
        }
        // U+FE0F and the heart it follows are ordinary text: an emoji must stay typable.
        for plain in [
            'a',
            ' ',
            '\u{e9}',
            '\u{4e2d}',
            '\u{FE0F}',
            '\u{2764}',
            '\u{1F600}',
        ] {
            assert!(!is_hidden_char(plain), "{plain:?}");
        }
    }

    /// The cases `hidden_chars.json` lists under `emoji_sequences`, which the
    /// Dart mirror (`status_hidden_characters_test.dart`) is held to as well.
    #[test]
    fn joiners_and_tags_pass_only_inside_emoji_sequences() {
        let fixture = shared_fixture();
        for ok in strings(&fixture["emoji_sequences"]["allowed"]) {
            assert!(!hides_text_outside_emoji(ok), "{ok:?}");
        }
        for bad in strings(&fixture["emoji_sequences"]["refused"]) {
            assert!(hides_text_outside_emoji(bad), "{bad:?}");
        }
    }

    /// A heavy zalgo status stacks marks with U+034F between them; it draws on its base letter.
    #[test]
    fn a_grapheme_joiner_passes_only_after_a_drawn_character() {
        let fixture: serde_json::Value =
            serde_json::from_str(include_str!("../tests/fixtures/hidden_chars.json")).unwrap();
        let cases = &fixture["grapheme_joiner"];
        for ok in cases["allowed"].as_array().unwrap() {
            let ok = ok.as_str().unwrap();
            assert!(!hides_text_outside_emoji(ok), "{ok:?}");
        }
        for bad in cases["refused"].as_array().unwrap() {
            let bad = bad.as_str().unwrap();
            assert!(hides_text_outside_emoji(bad), "{bad:?}");
        }
    }

    /// Every code point, against the ranges `hidden_chars.json` lists. The
    /// Dart test (`code_hidden_characters_test.dart`) sweeps the same file, so
    /// the two classifiers cannot disagree about any character.
    #[test]
    fn the_shared_fixture_lists_exactly_the_hidden_characters() {
        let fixture: serde_json::Value =
            serde_json::from_str(include_str!("../tests/fixtures/hidden_chars.json")).unwrap();
        let hex = |v: &serde_json::Value| u32::from_str_radix(v.as_str().unwrap(), 16).unwrap();
        let ranges: Vec<(u32, u32)> = fixture["hidden"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| (hex(&r["from"]), hex(&r["to"])))
            .collect();
        for code in 0..=0x10FFFFu32 {
            let Some(c) = char::from_u32(code) else {
                continue;
            };
            let listed = ranges
                .iter()
                .any(|(from, to)| (*from..=*to).contains(&code));
            assert_eq!(is_hidden_char(c), listed, "U+{code:04X}");
        }
        for plain in fixture["plain"].as_array().unwrap() {
            assert!(!is_hidden_char(char::from_u32(hex(plain)).unwrap()));
        }
    }

    /// Every code point, against the `pictographic` ranges `hidden_chars.json`
    /// lists: the emoji a joiner may sit between. The Dart mirror sweeps them too.
    #[test]
    fn the_shared_fixture_lists_exactly_the_pictographic_characters() {
        let fixture = shared_fixture();
        let hex = |v: &serde_json::Value| u32::from_str_radix(v.as_str().unwrap(), 16).unwrap();
        let ranges: Vec<(u32, u32)> = fixture["pictographic"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| (hex(&r["from"]), hex(&r["to"])))
            .collect();
        for code in 0..=0x10FFFFu32 {
            let Some(c) = char::from_u32(code) else {
                continue;
            };
            let listed = ranges
                .iter()
                .any(|(from, to)| (*from..=*to).contains(&code));
            assert_eq!(is_pictographic(c), listed, "U+{code:04X}");
        }
    }

    fn shared_fixture() -> serde_json::Value {
        serde_json::from_str(include_str!("../tests/fixtures/hidden_chars.json")).unwrap()
    }

    fn strings(list: &serde_json::Value) -> impl Iterator<Item = &str> {
        list.as_array().unwrap().iter().map(|v| v.as_str().unwrap())
    }

    #[test]
    fn a_name_from_elsewhere_steers_neither_a_page_nor_a_terminal() {
        let name = "an\u{1b}[31mn\r\n\tof\u{202E} Discord";
        assert_eq!(name_from_elsewhere(name, 64), "an[31mn   of Discord");
        assert_eq!(name_from_elsewhere("\u{1b}\u{202E}ann", 2), "an");
        let line = written_out(name);
        assert_eq!(line, "an\\u{1b}[31mn\\u{d}\\u{a}\\u{9}of\\u{202e} Discord");
        assert_eq!(written_out("B\u{fc}\u{4e00}"), "B\u{fc}\u{4e00}");
    }
}
