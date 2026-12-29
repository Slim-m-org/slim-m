// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! News about an account goes through `http::joining`, which keeps it from the members while the
//! account waits to be let in. Published anywhere else, it would name somebody nobody let in yet.

use std::collections::BTreeSet;
use std::path::Path;

use crate::support::{code_only, function_around, rust_files_under};

/// Where such an event is looked at and never made.
const READERS: [&str; 7] = [
    "hub/event",
    "hub/member_news.rs",
    "hub/moderation_seq.rs",
    "http/ws/",
    "discord/gateway/",
    "http/module_events/",
    "http/presence/heartbeat.rs",
];
/// The one file that publishes it.
const TELLER: &str = "http/joining.rs";

/// `Event::X` in `code`, each with its place.
fn variants(code: &str) -> impl Iterator<Item = (usize, &str)> {
    code.match_indices("Event::").map(|(at, word)| {
        let name = &code[at + word.len()..];
        let end = name.find(|c: char| !c.is_alphanumeric());
        (at, &name[..end.unwrap_or(name.len())])
    })
}

/// The variants `news_about` answers an account for, read from its first arms.
fn news(src: &Path) -> BTreeSet<String> {
    let source = std::fs::read_to_string(src.join("hub/member_news.rs")).unwrap();
    let code = code_only(&source);
    let start = code.find("fn news_about").expect("news_about moved");
    let end = code[start..].find("Event::Stamped").expect("its last arm") + start;
    let found = variants(&code[start..end]);
    found.map(|(_, name)| name.to_owned()).collect()
}

/// The places in `code` that make or publish one of `news` themselves.
fn strays(code: &str, news: &BTreeSet<String>, is_reader: bool) -> Vec<String> {
    let mut strays = Vec::new();
    for (at, name) in variants(code) {
        if !news.contains(name) {
            continue;
        }
        let before: String = code[..at].split_whitespace().collect();
        let is_published = before.ends_with("publish(")
            || before.ends_with("publish_keeping_permissions(")
            || before.ends_with("publish(crate::hub::");
        // An event kept under a name first is caught by where it is made.
        let (_, _, function) = function_around(code, code, at);
        let is_told = function.contains("tell(") || function.contains("tell_all(");
        if is_published || (!is_reader && !is_told) {
            strays.push(name.to_owned());
        }
    }
    strays
}

#[test]
fn news_about_an_account_is_told_in_one_place() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let news = news(&src);
    for known in [
        "MemberTimeoutChanged",
        "MemberRoleChanged",
        "ProfileChanged",
    ] {
        assert!(news.contains(known), "{known} is missing: {news:?}");
    }
    let mut wrong = Vec::new();
    for file in rust_files_under(&src) {
        let name = file.strip_prefix(&src).unwrap().to_string_lossy();
        // The hub's own tests publish whatever they like.
        if name == TELLER || name.ends_with("tests.rs") {
            continue;
        }
        let is_reader = READERS.iter().any(|reader| name.starts_with(reader));
        let code = code_only(&std::fs::read_to_string(&file).unwrap());
        for event in strays(&code, &news, is_reader) {
            wrong.push(format!("{name}: {event}"));
        }
    }
    assert!(
        wrong.is_empty(),
        "tell these with `joining::tell`, not the hub: {wrong:#?}"
    );
}

#[test]
fn the_check_sees_an_event_that_goes_around() {
    let news = BTreeSet::from(["ProfileChanged".to_owned()]);
    let direct = "async fn f() { state.hub\n.publish(Event::ProfileChanged(user)); }";
    let named = "async fn f() { let news = Event::ProfileChanged(user); hub.publish(news); }";
    let told = "async fn f() { tell(&state, Event::ProfileChanged(user)).await; }";
    let read = "fn f() { matches!(event, Event::ProfileChanged(_)) }";
    let other = "async fn f() { hub.publish(Event::ReportsChanged); }";
    assert_eq!(strays(direct, &news, false).len(), 1);
    assert_eq!(strays(direct, &news, true).len(), 1);
    assert_eq!(strays(named, &news, false).len(), 1);
    assert!(strays(told, &news, false).is_empty());
    assert!(strays(read, &news, true).is_empty());
    assert!(strays(other, &news, false).is_empty());
}

/// What publishes an event stands outside the readers, so the check reads it.
#[test]
fn the_publishing_side_of_the_hub_is_no_reader() {
    let is_reader = READERS
        .iter()
        .any(|reader| "hub/publishing.rs".starts_with(reader));
    assert!(!is_reader, "an event made and sent there is not seen");
}
