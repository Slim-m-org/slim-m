// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's ISO 8601 timestamps to and from epoch milliseconds.

const DAY_MS: i64 = 86_400_000;

/// `2016-04-30T11:18:25.796000+00:00`, the form Discord itself writes.
pub fn iso(ms: i64) -> String {
    let (day, rest) = (ms.div_euclid(DAY_MS), ms.rem_euclid(DAY_MS));
    let (year, month, date) = civil(day);
    let (h, m, s) = (rest / 3_600_000, rest / 60_000 % 60, rest / 1000 % 60);
    format!(
        "{year:04}-{month:02}-{date:02}T{h:02}:{m:02}:{s:02}.{:03}000+00:00",
        rest % 1000
    )
}

/// The same through an `Option`.
pub fn iso_opt(ms: Option<i64>) -> Option<String> {
    ms.map(iso)
}

/// Epoch milliseconds of an RFC 3339 date-time; a missing offset reads as UTC, as Discord does.
pub fn parse(text: &str) -> Option<i64> {
    let b = text.as_bytes();
    if b.len() < 10 || b[4] != b'-' || b[7] != b'-' || !text.is_ascii() {
        return None;
    }
    let (year, month, date) = (num(&b[0..4])?, num(&b[5..7])?, num(&b[8..10])?);
    if !(1..=12).contains(&month) {
        return None;
    }
    let days = days_from_civil(year, month, date);
    // A day the month does not have lands in another one.
    if civil(days) != (year, month, date) {
        return None;
    }
    if b.len() == 10 {
        return Some(days * DAY_MS);
    }
    if b.len() < 16 || !matches!(b[10], b'T' | b't' | b' ') || b[13] != b':' {
        return None;
    }
    let (h, m) = (num(&b[11..13])?, num(&b[14..16])?);
    let (seconds, tail) = if b.get(16) == Some(&b':') {
        (num(b.get(17..19)?)?, &b[19..])
    } else {
        (0, &b[16..])
    };
    if h > 23 || m > 59 || seconds > 60 {
        return None;
    }
    let (millis, tail) = fraction(tail)?;
    let clock = (h * 3600 + (m - offset_minutes(tail)?) * 60 + seconds) * 1000 + millis;
    Some(days * DAY_MS + clock)
}

fn num(digits: &[u8]) -> Option<i64> {
    digits.iter().try_fold(0, |sum, b| {
        b.is_ascii_digit().then(|| sum * 10 + i64::from(b - b'0'))
    })
}

fn fraction(tail: &[u8]) -> Option<(i64, &[u8])> {
    let Some(digits) = tail.strip_prefix(b".") else {
        return Some((0, tail));
    };
    let count = digits.iter().take_while(|b| b.is_ascii_digit()).count();
    if count == 0 {
        return None;
    }
    let millis = (0..3).fold(0, |sum, i| {
        sum * 10 + digits[..count].get(i).map_or(0, |b| i64::from(b - b'0'))
    });
    Some((millis, &digits[count..]))
}

fn offset_minutes(tail: &[u8]) -> Option<i64> {
    match tail {
        [] | [b'Z' | b'z'] => Some(0),
        [sign @ (b'+' | b'-'), h1, h2, b':', m1, m2] | [sign @ (b'+' | b'-'), h1, h2, m1, m2] => {
            let (hours, minutes) = (num(&[*h1, *h2])?, num(&[*m1, *m2])?);
            if hours > 23 || minutes > 59 {
                return None;
            }
            let minutes = hours * 60 + minutes;
            Some(if *sign == b'-' { -minutes } else { minutes })
        }
        _ => None,
    }
}

/// Howard Hinnant's day count, which needs no table and no loop.
fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = year.div_euclid(400);
    let of_era = year.rem_euclid(400);
    let of_year = (153 * ((month + 9) % 12) + 2) / 5 + day - 1;
    era * 146_097 + of_era * 365 + of_era / 4 - of_era / 100 + of_year - 719_468
}

fn civil(days: i64) -> (i64, i64, i64) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let of_era = z.rem_euclid(146_097);
    let year = (of_era - of_era / 1460 + of_era / 36_524 - of_era / 146_096) / 365;
    let of_year = of_era - (365 * year + year / 4 - year / 100);
    let shifted = (5 * of_year + 2) / 153;
    let month = if shifted < 10 {
        shifted + 3
    } else {
        shifted - 9
    };
    let day = of_year - (153 * shifted + 2) / 5 + 1;
    (year + era * 400 + i64::from(month <= 2), month, day)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_what_discord_writes() {
        assert_eq!(iso(1_462_015_105_796), "2016-04-30T11:18:25.796000+00:00");
        assert_eq!(iso(0), "1970-01-01T00:00:00.000000+00:00");
        assert_eq!(iso(951_782_400_000), "2000-02-29T00:00:00.000000+00:00");
    }

    #[test]
    fn reads_back_every_day_of_eighty_years() {
        for day in 0..29_200 {
            let ms = day * DAY_MS + 12_345_678;
            assert_eq!(parse(&iso(ms)), Some(ms));
        }
    }

    #[test]
    fn reads_the_forms_libraries_send() {
        let at = Some(1_462_015_105_000);
        for text in [
            "2016-04-30T11:18:25Z",
            "2016-04-30T11:18:25+00:00",
            "2016-04-30T13:18:25.000+02:00",
            "2016-04-30 11:18:25",
        ] {
            assert_eq!(parse(text), at, "{text}");
        }
        assert!(parse("2016-02-29").is_some() && parse("2000-02-29").is_some());
        assert!(parse("2016-04-30T11:18:25+23:59").is_some());
        assert_eq!(parse("2016-04-30"), Some(1_461_974_400_000));
        for bad in [
            "",
            "yesterday",
            "2016-13-01",
            "2016-04-30T25:00:00Z",
            "2016-04-30T11:18:25.",
            "2016-02-31T11:18:25Z",
            "2015-02-29",
            "1900-02-29",
            "2016-04-31",
            "2016-04-00",
            "2016-04-30T11:18:25+24:00",
            "2016-04-30T11:18:25-02:60",
        ] {
            assert_eq!(parse(bad), None, "{bad}");
        }
    }
}
