// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The IANA time zones by name. `build.rs` embeds them deflated, a quarter of the size `jiff`
//! embeds them in, and a zone somebody asked for stays read.

use std::collections::BTreeMap;
use std::sync::{LazyLock, Mutex, PoisonError};

use jiff::tz::TimeZone;

use crate::packed::{packed, packed_text};

struct Zone {
    /// As the database spells it.
    name: String,
    start: usize,
    end: usize,
    read: Option<TimeZone>,
}

/// Every zone under its name in lower case.
static ZONES: LazyLock<Mutex<BTreeMap<String, Zone>>> = LazyLock::new(|| {
    let lines = packed_text!("time_zones.txt");
    let zones = lines.lines().filter_map(|line| {
        let mut parts = line.split(' ');
        let zone = Zone {
            name: parts.next()?.to_owned(),
            start: parts.next()?.parse().ok()?,
            end: parts.next()?.parse().ok()?,
            read: None,
        };
        Some((zone.name.to_ascii_lowercase(), zone))
    });
    Mutex::new(crate::arrange::map_of(zones))
});

/// The zone called `name`, in any case, as `TimeZone::get` finds it. `None` when there is none.
pub fn time_zone(name: &str) -> Option<TimeZone> {
    let name = name.to_ascii_lowercase();
    match name.as_str() {
        "utc" => return Some(TimeZone::UTC),
        "etc/unknown" => return Some(TimeZone::unknown()),
        _ => {}
    }
    let mut zones = ZONES.lock().unwrap_or_else(PoisonError::into_inner);
    let zone = zones.get_mut(&name)?;
    if zone.read.is_none() {
        let all = packed!("time_zones.bin");
        zone.read = TimeZone::tzif(&zone.name, &all[zone.start..zone.end]).ok();
    }
    zone.read.clone()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_zone_is_the_one_in_the_database() {
        let mut seen = 0;
        for name in jiff_tzdb::available().filter(|name| *name != "UTC") {
            let (name, rules) = jiff_tzdb::get(name).unwrap();
            let theirs = TimeZone::tzif(name, rules).unwrap();
            assert_eq!(time_zone(name), Some(theirs), "{name}");
            seen += 1;
        }
        assert!(seen > 500, "only {seen} zones");
    }

    #[test]
    fn a_name_is_found_in_any_case_and_keeps_its_spelling() {
        let zone = time_zone("europe/BERLIN").unwrap();
        assert_eq!(zone.iana_name(), Some("Europe/Berlin"));
    }

    #[test]
    fn the_two_names_jiff_knows_by_itself_stay() {
        assert_eq!(time_zone("utc"), Some(TimeZone::UTC));
        assert!(time_zone("Etc/Unknown").unwrap().is_unknown());
    }

    #[test]
    fn a_made_up_name_is_no_zone() {
        for name in [
            "",
            "Europe/Atlantis",
            "../etc/passwd",
            "UTC+3",
            "Europe/Berlin ",
        ] {
            assert!(time_zone(name).is_none(), "{name:?}");
        }
    }
}
