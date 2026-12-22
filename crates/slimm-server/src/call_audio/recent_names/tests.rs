// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;

fn names(of: &[&str]) -> Vec<String> {
    of.iter().map(|n| (*n).to_owned()).collect()
}

#[test]
fn a_name_seen_just_before_the_line_still_counts_and_an_older_one_does_not() {
    let (channel, alex) = (ChannelId::generate(), UserId::generate());
    let mut recent = RecentNames::default();
    recent.note(channel, alex, &names(&["Alex"]), 10_000);
    recent.note(channel, alex, &names(&["Alexander"]), 20_000);

    let seen = recent.near(channel, 17_000);
    assert_eq!(seen[0].names, names(&["Alexander"]));
    let seen = recent.near(channel, 15_000);
    assert_eq!(seen[0].names, names(&["Alex", "Alexander"]));
    assert!(recent.near(channel, 40_000).is_empty());
}

#[test]
fn people_are_kept_per_channel_and_forgotten_after_thirty_seconds() {
    let (one, two, alex) = (
        ChannelId::generate(),
        ChannelId::generate(),
        UserId::generate(),
    );
    let mut recent = RecentNames::default();
    recent.note(one, alex, &names(&["Alex"]), 1_000);
    assert!(recent.near(two, 1_000).is_empty());
    recent.forget(30_999);
    assert_eq!(recent.near(one, 1_000).len(), 1);
    recent.forget(31_000);
    assert!(recent.near(one, 1_000).is_empty());
}
