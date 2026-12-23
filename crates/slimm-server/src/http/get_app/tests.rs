// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which release each system is sent to, and what a `User-Agent` is read as.

use serde_json::{Value, json};

use super::release::Downloads;
use super::system::{System, Visitor, visitor};

const BASE: &str = "https://github.com/Slim-m-org/slim-m/releases";

fn files(version: &str) -> Vec<String> {
    vec![
        format!("slim-m-setup-{version}.exe"),
        format!("slim-m-client-{version}-macos.zip"),
        "slim-m-client-android-arm64-v8a.apk".to_owned(),
        format!("slim-m-client-{version}-1.fc44.x86_64.rpm"),
        format!("slim-m-client-{version}.flatpak"),
        format!("slim-m-client-{version}-linux-amd64.tar.gz"),
    ]
}

fn release(tag: &str, names: &[String]) -> Value {
    let assets: Vec<Value> = names
        .iter()
        .map(|name| {
            json!({
                "name": name,
                "state": "uploaded",
                "browser_download_url": format!("{BASE}/download/{tag}/{name}"),
            })
        })
        .collect();
    json!({ "tag_name": tag, "html_url": format!("{BASE}/tag/{tag}"), "assets": assets })
}

fn finished(version: &str) -> Value {
    release(&format!("client-v{version}"), &files(version))
}

fn read(list: Value) -> Downloads {
    Downloads::from_list(list.to_string().as_bytes()).unwrap()
}

fn windows_setup(version: &str) -> String {
    format!("{BASE}/download/client-v{version}/slim-m-setup-{version}.exe")
}

#[test]
fn versions_are_compared_as_numbers_not_text() {
    let found = read(json!([
        finished("0.9.0"),
        finished("0.158.1"),
        finished("0.27.0")
    ]));
    assert_eq!(
        found.url(System::Windows),
        Some(windows_setup("0.158.1").as_str())
    );
    assert_eq!(
        found.url(System::Linux),
        Some(format!("{BASE}/tag/client-v0.158.1").as_str())
    );
}

#[test]
fn a_release_without_its_files_yet_leaves_the_one_before_in_place() {
    let mut early = files("0.159.0");
    early.retain(|name| name.ends_with(".apk") || name.ends_with(".rpm"));
    let found = read(json!([
        release("client-v0.159.0", &early),
        finished("0.158.1")
    ]));
    assert_eq!(
        found.url(System::Windows),
        Some(windows_setup("0.158.1").as_str())
    );
    assert!(found.url(System::Mac).unwrap().contains("0.158.1"));
    assert!(found.url(System::Android).unwrap().contains("0.159.0"));
    assert_eq!(
        found.url(System::Linux),
        Some(format!("{BASE}/tag/client-v0.158.1").as_str())
    );
}

#[test]
fn an_upload_still_running_does_not_count() {
    let mut newest = finished("0.159.0");
    newest["assets"][0]["state"] = json!("starter");
    let found = read(json!([newest, finished("0.158.1")]));
    assert_eq!(
        found.url(System::Windows),
        Some(windows_setup("0.158.1").as_str())
    );
}

#[test]
fn server_schema_draft_and_prerelease_entries_are_passed_over() {
    let mut draft = finished("0.200.0");
    draft["draft"] = json!(true);
    let mut pre = finished("0.199.0");
    pre["prerelease"] = json!(true);
    let found = read(json!([
        release("server-v9.0.0", &files("9.0.0")),
        draft,
        release("schema-v9.0.0", &[]),
        pre,
        finished("0.158.1"),
    ]));
    assert_eq!(
        found.url(System::Windows),
        Some(windows_setup("0.158.1").as_str())
    );
}

#[test]
fn a_foreign_address_is_never_handed_out() {
    for address in [
        "https://evil.example/slim-m-setup-0.159.0.exe",
        "https://github.com/someone/slim-m/releases/download/x/setup.exe",
        "https://github.com/Slim-m-org/slim-m/releases/../../../evil/setup.exe",
        "http://github.com/Slim-m-org/slim-m/releases/download/x/setup.exe",
        "https://github.com.evil.example/Slim-m-org/slim-m/releases/x",
    ] {
        let mut newest = finished("0.159.0");
        newest["assets"][0]["browser_download_url"] = json!(address);
        newest["html_url"] = json!(address);
        let found = read(json!([newest, finished("0.158.1")]));
        assert_eq!(
            found.url(System::Windows),
            Some(windows_setup("0.158.1").as_str()),
            "{address}"
        );
        assert_eq!(
            found.url(System::Linux),
            Some(format!("{BASE}/tag/client-v0.158.1").as_str()),
            "{address}"
        );
    }
}

#[test]
fn what_is_not_a_release_list_is_refused_and_one_bad_entry_is_not() {
    assert_eq!(
        Downloads::from_list(b"{\"message\":\"rate limited\"}"),
        None
    );
    assert_eq!(Downloads::from_list(b"<html>"), None);
    let found = read(json!([{"tag_name": 7}, finished("0.158.1")]));
    assert!(found.url(System::Mac).is_some());
}

#[test]
fn user_agents_are_read() {
    let cases = [
        (
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/141 Safari/537.36",
            Visitor::Desktop(System::Windows),
        ),
        (
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like \
             Gecko) Version/17.0 Safari/605.1.15",
            Visitor::MacOrIpad,
        ),
        (
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 \
             Mobile/15E148 Safari/604.1",
            Visitor::Ios,
        ),
        (
            "Mozilla/5.0 (iPad; CPU OS 12_2 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148",
            Visitor::Ios,
        ),
        (
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 CriOS/141 \
             Mobile/15E148 Safari/604.1",
            Visitor::Ios,
        ),
        (
            "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 Chrome/141 Mobile Safari/537.36",
            Visitor::Desktop(System::Android),
        ),
        (
            "Mozilla/5.0 (X11; Linux x86_64; rv:143.0) Gecko/20100101 Firefox/143.0",
            Visitor::Desktop(System::Linux),
        ),
        (
            "Mozilla/5.0 (X11; CrOS x86_64 14541.0.0) AppleWebKit/537.36",
            Visitor::Unknown,
        ),
        ("curl/8.0", Visitor::Unknown),
        ("", Visitor::Unknown),
    ];
    for (agent, expected) in cases {
        assert_eq!(visitor(agent), expected, "{agent}");
    }
}

#[test]
fn only_the_four_systems_have_a_download() {
    for system in System::ALL {
        assert_eq!(System::from_slug(system.slug()), Some(system));
    }
    for other in ["ios", "Windows", "freebsd", ""] {
        assert_eq!(System::from_slug(other), None);
    }
}
