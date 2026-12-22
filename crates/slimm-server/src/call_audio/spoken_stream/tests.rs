// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;

fn control(id: &str, icon: Option<&str>) -> UiEntry {
    UiEntry {
        id: id.into(),
        label: id.into(),
        icon: icon.map(str::to_owned),
        permission: None,
        options: Vec::new(),
    }
}

#[test]
fn the_one_play_or_pause_button_is_the_control() {
    let controls = [
        control("jf-playpause", Some("pause")),
        control("jf-stop", Some("stop")),
        control("jf-quality", Some("settings")),
    ];
    assert_eq!(
        play_pause_control(&controls, &[]).as_deref(),
        Some("jf-playpause")
    );
    let paused = [control("yt-playpause", Some("play"))];
    assert_eq!(
        play_pause_control(&paused, &[]).as_deref(),
        Some("yt-playpause")
    );
}

#[test]
fn no_button_or_two_buttons_or_a_hidden_one_is_no_control() {
    assert_eq!(play_pause_control(&[], &[]), None);
    assert_eq!(
        play_pause_control(&[control("a", Some("stop")), control("b", None)], &[]),
        None
    );
    let two = [control("a", Some("pause")), control("b", Some("play"))];
    assert_eq!(play_pause_control(&two, &[]), None, "ambiguous");
    assert_eq!(
        play_pause_control(&two, &["b".into()]).as_deref(),
        Some("a")
    );
    assert_eq!(play_pause_control(&two[..1], &["a".into()]), None);
}

#[test]
fn a_button_that_offers_options_is_not_a_plain_press() {
    let mut menu = control("jf-audio", Some("play"));
    menu.options = vec![crate::bot_ui::UiOption {
        id: "en".into(),
        label: "English".into(),
    }];
    assert_eq!(play_pause_control(&[menu], &[]), None);
}
