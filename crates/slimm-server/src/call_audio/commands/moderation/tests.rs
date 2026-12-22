// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use crate::call_audio::commands::{Parsed, WakePhrase, parse};

fn heard(line: &str) -> Parsed {
    parse(line, &WakePhrase::parse("hey space").unwrap())
}

fn said(line: &str) -> Option<(Act, String)> {
    match heard(&format!("hey space {line}")) {
        Parsed::Moderate(order) => Some((order.act, order.name)),
        _ => None,
    }
}

fn timed(minutes: u32, name: &str) -> Option<(Act, String)> {
    Some((
        Act::TimeOut {
            seconds: minutes * 60,
        },
        name.into(),
    ))
}

fn ejected(name: &str) -> Option<(Act, String)> {
    Some((Act::Eject, name.into()))
}

#[test]
fn kick_takes_the_name_and_drops_what_only_finishes_the_sentence() {
    assert_eq!(said("kick Sam"), ejected("sam"));
    assert_eq!(said("kick out Sam."), ejected("sam"));
    assert_eq!(said("kick Sam please"), ejected("sam"));
    assert_eq!(said("kick Sam out now"), ejected("sam"));
    assert_eq!(said("kick Sam from the call"), ejected("sam"));
    assert_eq!(
        said("kick Sam smith from this call please"),
        ejected("sam smith")
    );
    assert_eq!(said("please kick aida"), ejected("aida"));
}

#[test]
fn kick_from_the_space_or_server_keeps_those_words_in_the_name() {
    assert_eq!(
        said("kick sam from the space"),
        ejected("sam from the space")
    );
    assert_eq!(
        said("kick sam from the server"),
        ejected("sam from the server")
    );
}

#[test]
fn timeout_reads_both_spellings_and_a_length() {
    assert_eq!(said("timeout Sam"), timed(5, "sam"));
    assert_eq!(said("time out Sam"), timed(5, "sam"));
    assert_eq!(said("Time-out Sam please"), timed(5, "sam"));
    assert_eq!(said("timeout sam for four minutes"), timed(4, "sam"));
    assert_eq!(said("timeout sam for 10 minutes"), timed(10, "sam"));
    assert_eq!(
        said("timeout sam for twenty five minutes"),
        timed(25, "sam")
    );
    assert_eq!(said("timeout sam for 3 mins now"), timed(3, "sam"));
    assert_eq!(said("timeout sam for a minute"), timed(1, "sam"));
    assert_eq!(said("timeout sam for 7"), timed(7, "sam"));
    assert_eq!(said("timeout sam 12 minutes"), timed(12, "sam"));
    assert_eq!(
        said("timeout sam smith five minutes"),
        timed(5, "sam smith")
    );
    assert_eq!(said("timeout big dave an hour"), timed(60, "big dave"));
}

#[test]
fn timeout_hours_and_half_hours() {
    assert_eq!(said("timeout sam for an hour"), timed(60, "sam"));
    assert_eq!(said("timeout sam for two hours"), timed(60, "sam"));
    assert_eq!(said("timeout sam for an hour and a half"), timed(60, "sam"));
    assert_eq!(said("timeout sam for half an hour"), timed(30, "sam"));
    assert_eq!(said("timeout sam for half hour"), timed(30, "sam"));
    assert_eq!(said("timeout sam half an hour"), timed(30, "sam"));
}

#[test]
fn a_length_is_clamped_and_one_that_cannot_be_read_is_five_minutes() {
    assert_eq!(said("timeout sam for 0 minutes"), timed(1, "sam"));
    assert_eq!(said("timeout sam for 90 minutes"), timed(60, "sam"));
    assert_eq!(
        said("timeout sam for 99999999999 minutes"),
        timed(60, "sam")
    );
    assert_eq!(said("timeout sam for two days"), timed(5, "sam"));
    assert_eq!(said("timeout sam for a week"), timed(5, "sam"));
    assert_eq!(said("timeout sam for ever"), timed(5, "sam"));
    assert_eq!(said("timeout sam"), timed(5, "sam"));
}

#[test]
fn a_four_heard_as_for_is_still_four_minutes() {
    assert_eq!(said("timeout sam for minutes"), timed(4, "sam"));
    assert_eq!(said("timeout sam for four minutes"), timed(4, "sam"));
}

#[test]
fn a_name_has_to_be_there_and_be_a_name() {
    assert_eq!(said("kick"), None);
    assert_eq!(said("kick please"), None);
    assert_eq!(said("kick out"), None);
    assert_eq!(said("timeout"), None);
    assert_eq!(said("timeout for five minutes"), None);
    assert_eq!(said("kick one two three four five six seven"), None);
    assert_eq!(said("timeout one two three four five six seven"), None);
    assert_eq!(said("kick off the meeting"), None);
}

#[test]
fn a_long_name_is_cut_to_64_characters() {
    let name = "abcdefghijklmnopqrstuvwxyz".repeat(3);
    let (_, kept) = said(&format!("kick {name}")).unwrap();
    assert_eq!(kept.chars().count(), 64);
}

#[test]
fn other_commands_are_not_taken_for_orders() {
    assert_eq!(said("mark that"), None);
    assert_eq!(said("pause stream"), None);
    assert_eq!(said("kicks sam"), None);
    assert_eq!(said("you can kick sam"), None);
}

#[test]
fn nothing_is_an_order_without_the_phrase() {
    for line in [
        "kick sam",
        "timeout sam for five minutes",
        "time out for lunch",
        "kick off the meeting",
    ] {
        assert_eq!(heard(line), Parsed::None, "{line}");
    }
}

#[test]
fn a_phrase_holding_kick_still_parses() {
    assert!(WakePhrase::parse("kick back").is_ok());
}
