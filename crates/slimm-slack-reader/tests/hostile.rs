// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files somebody built to harm whoever reads them, and files that are only broken.

mod support;

use slimm_fake_slack::small;
use slimm_fake_slack::zip::{Raw, of};
use slimm_slack_reader::Broken;
use support::Place;

fn lists() -> Vec<Raw> {
    let files = small::export("", false);
    let list = files.iter().filter(|(name, _)| !name.contains('/'));
    list.map(|(name, value)| Raw::deflated(name, value.to_string().as_bytes()))
        .collect()
}

fn with(more: impl IntoIterator<Item = Raw>) -> Vec<u8> {
    of(&lists().into_iter().chain(more).collect::<Vec<_>>())
}

const LINE: &str = r#"{"user":"U0ANN","text":"ok","ts":"1500000000.0001"}"#;

#[tokio::test]
async fn what_is_no_export_is_refused_in_words() {
    let whole = with([]);
    let locked = Raw {
        flags: 1,
        ..Raw::stored("users.json", b"[]")
    };
    let packed = Raw {
        method: 12,
        ..Raw::stored("users.json", b"[]")
    };
    for (zip, what) in [
        (b"no zip at all".to_vec(), "NoZip"),
        (Vec::new(), "NoZip"),
        (whole[..whole.len() - 30].to_vec(), "NoZip"),
        (of(&[]), "NoExport"),
        (of(&[Raw::stored("photo.jpg", b"x")]), "NoExport"),
        (of(&[Raw::stored("users.json", b"[]")]), "NoExport"),
        (of(&[locked]), "Locked"),
        (of(&[packed]), "Packing"),
    ] {
        let err = Place::new().read(&zip, 1 << 30).await.unwrap_err();
        assert_eq!(format!("{err:?}"), what);
        assert!(!err.to_string().is_empty());
    }
}

#[tokio::test]
async fn a_bomb_is_not_unpacked() {
    let blanks = vec![b' '; 40 << 20];
    let bomb = Raw::deflated("general/2014-08-14.json", &blanks);
    let err = Place::new()
        .read(&with([bomb.clone()]), 1 << 40)
        .await
        .unwrap_err();
    assert!(matches!(err, Broken::Bomb), "{err:?}");
    // One that says it is small ends where it said it would.
    let liar = Raw { size: 1000, ..bomb };
    let read = Place::new().read(&with([liar]), 1 << 40).await;
    assert!(read.is_ok_and(|summary| summary.messages == 0));
    let more = Raw::stored("general/2014-08-15.json", &vec![b' '; 4096]);
    let err = Place::new().read(&with([more]), 4096).await.unwrap_err();
    assert!(matches!(err, Broken::Bomb), "all of it together counts");
}

#[tokio::test]
async fn names_lead_nowhere() {
    let place = Place::new();
    let day = format!("[{LINE}]");
    let odd = [
        "../../general/2014-08-14.json",
        "/etc/2014-08-14.json",
        "C:\\x\\2014-08-14.json",
        "general/../2014-08-14.json",
    ];
    let summary = place
        .read(
            &with(odd.map(|name| Raw::stored(name, day.as_bytes()))),
            1 << 30,
        )
        .await;
    assert_eq!(summary.unwrap().messages, 0);
    assert_eq!(place.files(), ["export.zip", "index"]);
}

#[tokio::test]
async fn damaged_days_leave_the_others() {
    let day = |n: u32, text: &[u8]| Raw::deflated(&format!("general/2014-08-{n}.json"), text);
    let whole = format!("[{LINE}]");
    let long = format!(r#"[{{"text":"{}"}},{LINE}]"#, "x".repeat(3 << 20));
    let deep = format!("[{}{},{LINE}]", "[".repeat(100_000), "]".repeat(100_000));
    let mut lied = day(16, whole.replace("0001", "0004").as_bytes());
    lied.crc ^= 1;
    let summary = Place::new()
        .read(
            &with([
                day(10, whole.as_bytes()),
                day(11, long.replace("0001", "0002").as_bytes()),
                day(12, deep.replace("0001", "0003").as_bytes()),
                day(13, br#"[{"user":"U0ANN","text":"cut o"#),
                day(14, b"\xff\xfe[\0"),
                day(15, br#"{"not":"a list"}"#),
                lied,
                day(
                    17,
                    br#"[{"ts":"99999999999999.1"},{"ts":"-5"},{"ts":[]},7,null]"#,
                ),
            ]),
            1 << 30,
        )
        .await
        .unwrap();
    assert!((3..=4).contains(&summary.messages), "{summary:?}");
    assert!(summary.unreadable >= 9, "{summary:?}");
}

#[tokio::test]
async fn a_hundred_thousand_tiny_files_are_only_many() {
    let tiny = (0..100_000).map(|n| {
        Raw::stored(
            &format!(
                "channel-{}/2014-{:02}-{:02}.json",
                n / 300,
                n % 12 + 1,
                n % 28 + 1
            ),
            b"[]",
        )
    });
    let summary = Place::new().read(&with(tiny), 1 << 30).await.unwrap();
    assert_eq!(summary.messages, 0);
}
