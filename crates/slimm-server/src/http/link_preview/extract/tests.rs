// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tests of reading a preview out of a page, and of its scan staying linear.

use super::*;

#[test]
fn a_raw_angle_bracket_inside_a_quoted_value_stays_in_the_value() {
    let html = r#"<meta property="og:title" content="A -> B"><meta content='x > y' property='og:description'>"#;
    let p = extract(html).unwrap();
    assert_eq!(p.title.as_deref(), Some("A -> B"));
    assert_eq!(p.description.as_deref(), Some("x > y"));
}

#[test]
fn reads_opengraph_in_either_attribute_order_and_quote_style() {
    let html = r#"
      <meta property="og:title" content="Hello &amp; Goodbye">
      <meta content='A description' property='og:description'>
      <meta name="og:image" content="https://cdn.example.com/a.png">
      <meta property="og:site_name" content="Example">
    "#;
    let p = extract(html).unwrap();
    assert_eq!(p.title.as_deref(), Some("Hello & Goodbye"));
    assert_eq!(p.description.as_deref(), Some("A description"));
    assert_eq!(p.image.as_deref(), Some("https://cdn.example.com/a.png"));
    assert_eq!(p.site_name.as_deref(), Some("Example"));
}

#[test]
fn falls_back_to_title_and_meta_description() {
    let html = "<head><title>Plain Title</title>\
      <meta name=\"description\" content=\"Meta desc\"></head>";
    let p = extract(html).unwrap();
    assert_eq!(p.title.as_deref(), Some("Plain Title"));
    assert_eq!(p.description.as_deref(), Some("Meta desc"));
}

#[test]
fn opengraph_title_wins_over_plain_title() {
    let html = "<title>Plain</title>\
      <meta property=\"og:title\" content=\"OG Wins\">";
    assert_eq!(extract(html).unwrap().title.as_deref(), Some("OG Wins"));
}

#[test]
fn opengraph_description_wins_over_an_earlier_plain_one() {
    let html = "<meta name=\"description\" content=\"Listen to this episode on Spotify. A long blurb\">\
      <meta property=\"og:description\" content=\"The Show \u{b7} Episode\">";
    assert_eq!(
        extract(html).unwrap().description.as_deref(),
        Some("The Show \u{b7} Episode")
    );
}

#[test]
fn first_value_wins_for_a_repeated_field() {
    let html = "<meta property=\"og:title\" content=\"First\">\
      <meta property=\"og:title\" content=\"Second\">";
    assert_eq!(extract(html).unwrap().title.as_deref(), Some("First"));
}

#[test]
fn a_page_with_nothing_usable_previews_as_none() {
    assert_eq!(extract("<html><body>no meta here</body></html>"), None);
}

#[test]
fn caps_a_verbose_field() {
    let long = "x".repeat(2000);
    let html = format!("<meta property=\"og:title\" content=\"{long}\">");
    assert_eq!(extract(&html).unwrap().title.unwrap().chars().count(), 500);
}

#[test]
fn reads_an_og_video_url() {
    let html = r#"<meta property="og:video" content="https://www.youtube.com/embed/dQw4w9WgXcQ">"#;
    assert_eq!(
        extract(html).unwrap().video_url.as_deref(),
        Some("https://www.youtube.com/embed/dQw4w9WgXcQ")
    );
}

#[test]
fn a_page_with_only_an_og_video_url_still_previews() {
    let html =
        r#"<meta property="og:video:url" content="https://www.youtube.com/embed/dQw4w9WgXcQ">"#;
    assert!(extract(html).is_some());
}

#[test]
fn a_title_that_never_closes_does_not_hide_the_tags_after_it() {
    let html = "<title>never closed <meta property=\"og:title\" content=\"Still here\">";
    assert_eq!(extract(html).unwrap().title.as_deref(), Some("Still here"));
}

#[test]
fn a_stray_quote_in_one_tag_does_not_hide_the_tags_after_it() {
    let html = r#"<meta property="og:title" content="27" monitor"><meta property="og:description" content="Sharp"><meta property="og:image" content="https://example.com/a.png">"#;
    let p = extract(html).unwrap();
    assert_eq!(p.title.as_deref(), Some("27"));
    assert_eq!(p.description.as_deref(), Some("Sharp"));
    assert_eq!(p.image.as_deref(), Some("https://example.com/a.png"));
}

#[test]
fn many_tags_with_unclosed_quotes_scan_in_linear_time() {
    let html = "<meta \"=\">".repeat(26_214);
    let started = std::time::Instant::now();
    let _ = extract(&html);
    assert!(started.elapsed() < std::time::Duration::from_secs(2));
}

#[test]
fn a_tag_that_never_closes_ends_the_scan() {
    let html = "<meta property=\"og:title\" content=\"Fine\"><meta property=\"og:description";
    let p = extract(html).unwrap();
    assert_eq!(p.title.as_deref(), Some("Fine"));
    assert_eq!(p.description, None);
}

#[test]
fn reads_a_plausible_music_duration() {
    let track = r#"<meta name="music:duration" content="336"/><title>t</title>"#;
    assert_eq!(extract(track).unwrap().duration_s, Some(336));
    for bad in ["0", "-5", "86401", "3.5", "soon", ""] {
        let html = format!(r#"<meta name="music:duration" content="{bad}"/><title>t</title>"#);
        assert_eq!(extract(&html).unwrap().duration_s, None, "{bad}");
    }
}

#[test]
fn decodes_numeric_entities_in_one_pass() {
    assert_eq!(decode_entities("Don&#x27;t"), "Don't");
    assert_eq!(decode_entities("Don&#X27;t &#8217;"), "Don't \u{2019}");
    assert_eq!(decode_entities("&amp;#39;"), "&#39;");
    assert_eq!(
        decode_entities("&lt;b&gt; &quot;x&quot; &apos;"),
        "<b> \"x\" '"
    );
}

#[test]
fn a_malformed_entity_stays_literal() {
    for raw in [
        "&#xZZ;",
        "&#;",
        "&#x;",
        "&#0;",
        "&#xD800;",
        "&#x110000;",
        "&#+65;",
        "&#99999999999;",
        "&nbsp;",
        "AT&T",
        "&amp",
        "&",
    ] {
        assert_eq!(decode_entities(raw), raw);
    }
}

#[test]
fn an_entity_beside_multibyte_text_decodes() {
    assert_eq!(
        decode_entities("Caf\u{e9}&amp;\u{e9}t\u{e9}"),
        "Caf\u{e9}&\u{e9}t\u{e9}"
    );
    assert_eq!(
        decode_entities("&\u{e9}\u{e9}\u{e9}\u{e9};"),
        "&\u{e9}\u{e9}\u{e9}\u{e9};"
    );
}

#[test]
fn spotify_writes_apostrophes_as_hex_entities() {
    let html = r#"<meta property="og:title" content="Don&#x27;t Stop"/>"#;
    assert_eq!(extract(html).unwrap().title.as_deref(), Some("Don't Stop"));
}

/// Hostile pages fill the whole 256 KiB fetch bound; each must scan in linear time.
fn assert_scans_quickly(html: &str) {
    let started = std::time::Instant::now();
    let _ = extract(html);
    let took = started.elapsed();
    assert!(
        took < std::time::Duration::from_millis(500),
        "scan took {took:?}"
    );
}

#[test]
fn a_tag_of_repeated_attribute_names_scans_in_linear_time() {
    let filler = "property ".repeat(28_000);
    assert_scans_quickly(&format!("<meta {filler}>"));
}

#[test]
fn repeated_unclosed_titles_scan_in_linear_time() {
    assert_scans_quickly(&"<title>".repeat(37_000));
}
