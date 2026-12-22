// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Cuts what a slash command printed to what one message may hold, so a long answer is posted
//! short instead of refused whole.

use super::messages::MESSAGE_MAX_CHARS;
use super::module_mentions::Expanded;
use crate::code_fences::cuts_a_block;

const CLOSE_FENCE: &str = "\n```";
const NOTE: &str = "\n(the rest was left out)";

/// `output` as it is when it fits, else its start and a note, never a name or a code block in half.
///
/// A scene comes back whole for the caller to refuse, since half of its JSON draws nothing.
pub(super) fn fit(output: Expanded) -> Expanded {
    let Expanded { text, mut written } = output;
    let room = MESSAGE_MAX_CHARS - NOTE.len() - CLOSE_FENCE.len();
    let too_long = text.chars().nth(MESSAGE_MAX_CHARS).is_some();
    let Some((end, _)) = text.char_indices().nth(room).filter(|_| too_long) else {
        return Expanded { text, written };
    };
    if is_scene(&text) {
        return Expanded { text, written };
    }
    let mut at = break_before(&text[..end]);
    if let Some((name, _)) = written.iter().find(|(r, _)| r.start < at && at < r.end) {
        at = name.start;
    }
    let mut kept = text[..at].trim_end().to_owned();
    written.retain(|(name, _)| name.end <= kept.len());
    if cuts_a_block(&text, kept.len()) {
        kept.push_str(CLOSE_FENCE);
    }
    kept.push_str(NOTE);
    Expanded {
        text: kept,
        written,
    }
}

/// Where to end `head`: its last line end, else its last space, when that keeps at least half.
fn break_before(head: &str) -> usize {
    let near = |at: &usize| *at >= head.len() / 2;
    head.rfind('\n')
        .filter(near)
        .or_else(|| head.rfind(char::is_whitespace).filter(near))
        .unwrap_or_else(|| before_split_name(head))
}

/// The end of `head`, or the `@` of a name it ends in: half a username can be somebody else's.
fn before_split_name(head: &str) -> usize {
    let is_name = |c: char| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '-');
    let before = head.trim_end_matches(is_name);
    match before.strip_suffix('@') {
        Some(prose) => prose.len(),
        None => head.len(),
    }
}

/// Whether the client reads `text` as a scene rather than prose.
fn is_scene(text: &str) -> bool {
    text.trim_start().starts_with('{')
        && serde_json::from_str::<serde_json::Value>(text).is_ok_and(|v| v.get("$slim").is_some())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::UserId;

    fn plain(text: &str) -> Expanded {
        Expanded {
            text: text.to_owned(),
            written: Vec::new(),
        }
    }

    fn cut(text: &str) -> String {
        let out = fit(plain(text)).text;
        assert!(out.chars().count() <= MESSAGE_MAX_CHARS, "{}", out.len());
        out
    }

    #[test]
    fn text_that_fits_is_left_alone_to_the_last_character() {
        let text = "é".repeat(MESSAGE_MAX_CHARS);
        assert_eq!(fit(plain(&text)).text, text);
        assert!(cut(&format!("{text}é")).ends_with(NOTE));
    }

    #[test]
    fn a_long_answer_ends_on_a_whole_line() {
        let text = "0123456789\n".repeat(1000);
        let out = cut(&text);
        let kept = out.strip_suffix(NOTE).unwrap();
        assert!(kept.lines().all(|line| line == "0123456789"));
        assert!(kept.len() > MESSAGE_MAX_CHARS - 60);
    }

    #[test]
    fn one_line_ends_on_a_word_and_one_word_is_cut_where_it_must_be() {
        let words = cut(&"word ".repeat(2000));
        assert!(words.strip_suffix(NOTE).unwrap().ends_with("word"));
        let run = cut(&"é".repeat(9000));
        let kept = run.strip_suffix(NOTE).unwrap().chars().count();
        assert_eq!(kept, MESSAGE_MAX_CHARS - NOTE.len() - CLOSE_FENCE.len());
    }

    #[test]
    fn a_cut_code_block_is_closed_and_a_finished_one_is_not() {
        let block = format!("```\n{}```", "row\n".repeat(2000));
        assert!(cut(&block).ends_with(&format!("row{CLOSE_FENCE}{NOTE}")));
        let after = format!("```\nrow\n```\n{}", "line\n".repeat(2000));
        assert_eq!(cut(&after).matches("```").count(), 2);
        let never_closed = format!("```\n{}", "row\n".repeat(2000));
        assert_eq!(cut(&never_closed).matches("```").count(), 1);
    }

    #[test]
    fn a_username_is_kept_whole_or_not_at_all() {
        let room = MESSAGE_MAX_CHARS - NOTE.len() - CLOSE_FENCE.len();
        let text = format!("{}@alice{}", "=".repeat(room - 4), "=".repeat(1000));
        assert!(!cut(&text).contains('@'));
    }

    #[test]
    fn only_members_whose_name_was_kept_whole_stay_named() {
        let (ada, bo) = (UserId::generate(), UserId::generate());
        let room = MESSAGE_MAX_CHARS - NOTE.len() - CLOSE_FENCE.len();
        let text = format!("@ada{}Bo Li{}", "=".repeat(room - 7), "=".repeat(1000));
        let at = text.find("Bo Li").unwrap();
        let out = fit(Expanded {
            text,
            written: vec![(0..4, ada), (at..at + 5, bo)],
        });
        assert_eq!(out.named(), [ada]);
        assert!(!out.text.contains("Bo"), "no half name either");
    }

    #[test]
    fn a_scene_is_never_cut() {
        let scene = format!(r#"{{"$slim":"scene/1","body":"{}"}}"#, "x".repeat(5000));
        assert_eq!(fit(plain(&scene)).text, scene);
        let json = format!(r#"{{"body":"{}"}}"#, "x".repeat(5000));
        assert!(cut(&json).ends_with(NOTE));
    }
}
