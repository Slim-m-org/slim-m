// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

use super::*;

fn names() -> Names {
    Names {
        people: [("U1".to_owned(), named(11, "Ann"))].into(),
        channels: [
            ("C1".to_owned(), named(22, "general")),
            ("G1".to_owned(), named(33, "layoffs")),
        ]
        .into(),
        private: ["G1".to_owned()].into(),
    }
}

fn named(number: u64, name: &str) -> Named {
    Named {
        number: Snowflake(number),
        name: name.to_owned(),
    }
}

#[test]
fn topics_and_titles_have_no_markup() {
    let text = "ask <@U1> or <@U9> in <#C1>, see <https://a.example|the *page*> &amp; :tada:";
    let topic = "ask <@11> or @somebody in <#22>, see the *page* & :tada:";
    assert_eq!(super::topic(text, &names()), topic);
    assert_eq!(
        title(text, &names()),
        "ask @somebody or @somebody in #general, see the page & \u{1f389}"
    );
    assert_eq!(title("<@U1> <@U9> which boat?", &names()), "which boat?");
    assert_eq!(
        title(
            "<!channel> <@U1> :thumbsup::skin-tone-3: :party-parrot:",
            &names()
        ),
        "@channel @somebody \u{1f44d}\u{1f3fc} :party_parrot:"
    );
    for shown in [
        super::topic("<#G1|layoffs>", &names()),
        title("<#G1|layoffs>", &names()),
    ] {
        assert_eq!(shown, "#private-channel");
    }
    assert_eq!(title(&"word ".repeat(50), &names()).chars().count(), 60);
}

#[test]
fn mrkdwn_becomes_markdown() {
    let typed = from_mrkdwn(":party-parrot: at a:b-c:d", &names());
    assert_eq!(typed, ":party_parrot: at a:b-c:d");
    for (slack, wanted) in [
        ("*bold* _it_ ~gone~ `a*b`", "**bold** _it_ ~~gone~~ `a*b`"),
        ("*both _of them_*", "**both _of them_**"),
        (
            "2 * 3 * 4 and snake_case_name",
            "2 \\* 3 \\* 4 and snake_case_name",
        ),
        ("a &lt;b&gt; &amp;amp; c", "a <b> &amp; c"),
        ("hi <@U1> and <@U9|ann>", "hi <@11> and \\@ann"),
        (
            "<#C1|general> <#C9|old> <#C8>",
            "<#22> #old #private-channel",
        ),
        (
            "<https://a.example/x_(y)|the *page*>",
            "[the \\*page\\*](https://a.example/x_%28y%29)",
        ),
        ("<https://a.example>", "https://a.example"),
        ("<mailto:a@b.example|a@b.example>", "a@b.example"),
        (
            "<!here> <!subteam^S1|@ops> <!subteam^S2>",
            "@here \\@ops \\@group",
        ),
        ("<!date^1392734382^{date}|then>", "<t:1392734382:f>"),
        ("&gt; said\nnot", "> said\nnot"),
        ("&gt;&gt;&gt; one\ntwo", "> one\n> two"),
        ("\u{2022} one\n    \u{25e6} two", "- one\n    - two"),
        (
            ":wave::skin-tone-3: :blob: at 10:30:00",
            "\u{1f44b}\u{1f3fc} :blob: at 10:30:00",
        ),
        (
            "x ```let a = &lt;<http://b.c|b.c>;``` y",
            "x \n```\nlet a = <b.c;\n```\n y",
        ),
        ("# no title\n- no list", "\\# no title\n\\- no list"),
        (
            "&lt;@11&gt; [a](b) @bob a@bob.c",
            "\\<@11> \\[a](b) \\@bob a@bob.c",
        ),
        ("*open", "\\*open"),
    ] {
        assert_eq!(from_mrkdwn(slack, &names()), wanted, "{slack}");
    }
}

#[test]
fn nesting_without_end_is_not_followed() {
    let text = "*_".repeat(20_000) + "a" + &"_*".repeat(20_000);
    assert!(from_mrkdwn(&text, &names()).contains('a'));
    // Each of these begins something that never ends.
    for piece in ["*a ", "<", "`a\n", ":a ", "_a <"] {
        let text = piece.repeat(200_000);
        assert!(from_mrkdwn(&text, &names()).len() >= text.len());
    }
}
