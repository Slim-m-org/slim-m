// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use crate::call_audio::commands::Act;

fn named(username: &str, display: &str, nickname: Option<&str>) -> Named {
    Named {
        id: UserId::generate(),
        nickname: nickname.map(str::to_owned),
        display_name: display.to_owned(),
        username: username.to_owned(),
    }
}

fn order(name: &str) -> Order {
    Order {
        act: Act::Eject,
        name: name.to_owned(),
    }
}

fn offer(order: &Order, people: &[Named], recent: &[Seen]) -> SpokenConfirm {
    confirm(
        UserId::generate(),
        ChannelId::generate(),
        order,
        people,
        recent,
    )
}

#[test]
fn a_nickname_is_what_is_shown_and_what_can_be_said() {
    let people = [named("sam", "Samuel", Some("Big Sam"))];
    let offered = offer(&order("big sam"), &people, &[]);
    assert_eq!(offered.candidates[0].display_name, "Big Sam");
    assert_eq!(offered.candidates[0].username, "sam");
    assert_eq!(offered.candidates[0].was, None);
}

#[test]
fn an_old_name_that_matched_is_reported_when_no_current_one_does() {
    let people = [named("two", "Zed", None)];
    let recent = [Seen {
        user_id: people[0].id,
        names: vec!["Alex".to_owned(), "Zed".to_owned()],
    }];
    let offered = offer(&order("alex"), &people, &recent);
    assert_eq!(offered.candidates.len(), 1);
    assert_eq!(offered.candidates[0].display_name, "Zed");
    assert_eq!(offered.candidates[0].was.as_deref(), Some("Alex"));
}

#[test]
fn nobody_matching_is_an_offer_with_no_candidates() {
    let people = [named("sam", "Sam", None)];
    let offered = offer(&order("zachary"), &people, &[]);
    assert!(offered.candidates.is_empty());
    assert!(!offered.more);
    assert_eq!(offered.heard, "zachary");
}

#[test]
fn the_length_of_a_timeout_is_carried() {
    let timed = Order {
        act: Act::TimeOut { seconds: 600 },
        name: "sam".to_owned(),
    };
    let offered = offer(&timed, &[], &[]);
    assert_eq!(offered.act, SpokenAct::TimeOut { seconds: 600 });
}
