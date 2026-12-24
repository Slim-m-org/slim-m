// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `<t:seconds:style>`, a time each reader sees on their own clock. It is kept as Discord writes
//! it, and written out only where nobody could draw it.

use super::{code_end, escaped};

const STYLES: &str = "tTdDfFsSR";
const DEFAULT: char = 'f';
/// The furthest a JavaScript date goes, before and after 1970.
const FURTHEST: u64 = 8_640_000_000_000;
const DIGITS_MAX: usize = 17;

/// The seconds and the style in what stands between `<` and `>`, or `None` when it is no time.
pub(super) fn read(inside: &str) -> Option<(i64, char)> {
    let rest = inside.strip_prefix("t:")?;
    let (seconds, style) = match rest.split_once(':') {
        Some((seconds, style)) => (seconds, style.parse().ok()?),
        None => (rest, DEFAULT),
    };
    let digits = seconds.strip_prefix('-').unwrap_or(seconds);
    let is_number = (1..=DIGITS_MAX).contains(&digits.len())
        && digits.bytes().all(|digit| digit.is_ascii_digit());
    let seconds: i64 = is_number.then(|| seconds.parse().ok()).flatten()?;
    let is_time = STYLES.contains(style) && seconds.unsigned_abs() <= FURTHEST;
    is_time.then_some((seconds, style))
}

/// How long the time is that `rest` begins with.
pub(super) fn length(rest: &str) -> Option<usize> {
    let end = rest.find('>')?;
    read(rest[..end].strip_prefix('<')?).map(|_| end + 1)
}

/// `text` for a place that shows plain text only, such as a lock screen: every time outside code
/// is written out, in UTC.
pub fn with_written_times(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let (mut copied, mut at) = (0, 0);
    while let Some(step) = text[at..].find(['<', '`']) {
        at += step;
        if let Some(end) = code_end(text, at) {
            at = end;
            continue;
        }
        match length(&text[at..]).filter(|_| !escaped(text, at)) {
            Some(length) => {
                let time = read(&text[at + 1..at + length - 1]);
                out.push_str(&text[copied..at]);
                out.extend(time.map(|(seconds, style)| written(seconds, style)));
                at += length;
                copied = at;
            }
            None => at += 1,
        }
    }
    out.push_str(&text[copied..]);
    out
}

fn written(seconds: i64, style: char) -> String {
    let iso = crate::time::iso(seconds * 1000);
    let (date, time) = iso.split_once('T').unwrap_or_default();
    let (minutes, whole) = (&time[..5], &time[..8]);
    match style {
        'd' | 'D' => date.to_owned(),
        't' => format!("{minutes} UTC"),
        'T' => format!("{whole} UTC"),
        'S' => format!("{date} {whole} UTC"),
        _ => format!("{date} {minutes} UTC"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_time_is_written_out_where_only_plain_text_is_shown() {
        for (sent, plain) in [
            ("<t:1462015105>", "2016-04-30 11:18 UTC"),
            ("<t:1462015105:R>", "2016-04-30 11:18 UTC"),
            ("<t:1462015105:D>", "2016-04-30"),
            ("<t:1462015105:t>", "11:18 UTC"),
            ("<t:1462015105:T>", "11:18:25 UTC"),
            ("<t:1462015105:S>", "2016-04-30 11:18:25 UTC"),
            ("<t:-1:T>", "23:59:59 UTC"),
            ("a <t:0:d>, b <t:0:d>.", "a 1970-01-01, b 1970-01-01."),
            ("<<t:0:d>>", "<1970-01-01>"),
        ] {
            assert_eq!(with_written_times(sent), plain, "{sent}");
        }
        for seconds in [FURTHEST as i64, -(FURTHEST as i64)] {
            let sent = format!("<t:{seconds}>");
            assert!(with_written_times(&sent).ends_with("00:00 UTC"), "{sent}");
        }
    }

    #[test]
    fn what_is_no_time_stays() {
        for text in [
            "<t:>",
            "<t:x>",
            "<t:+5>",
            "<t: 5>",
            "<t:5.5>",
            "<t:5:>",
            "<t:5:x>",
            "<t:5:RR>",
            "<t:5:\u{e9}>",
            "<t:5",
            "<T:5>",
            "<t:8640000000001>",
            "<t:99999999999999999:R>",
            "<t:000000000000000005>",
            "<t:--5>",
            "`<t:5>`",
            "```\n<t:5>\n```",
            "\\<t:5>",
        ] {
            assert_eq!(with_written_times(text), text);
        }
    }
}
