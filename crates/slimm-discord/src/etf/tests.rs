// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Against the bytes that Discord and erlpack 0.1.4 were seen to write, and against noise.

use serde_json::{Value, json};

use super::{from_json, to_json};

const ROOM: usize = 16 * 1024;

fn bytes(hex: &str) -> Vec<u8> {
    let hex: String = hex.split_whitespace().collect();
    let pair = |at| u8::from_str_radix(&hex[at..at + 2], 16).unwrap();
    (0..hex.len()).step_by(2).map(pair).collect()
}

fn read(hex: &str) -> Option<Value> {
    to_json(&bytes(hex), ROOM)
}

/// The term of `json` without the version in front.
fn written(json: &str) -> Vec<u8> {
    from_json(json).unwrap().split_off(1)
}

/// `value` under the key `d` of a term.
fn under_d(value: &str) -> Option<Value> {
    read(&format!("83 74 00000001 6d 00000001 64 {value}")).map(|mut frame| frame["d"].take())
}

#[test]
fn an_answered_heartbeat_is_what_discord_sends_byte_for_byte() {
    let discords = "83 74 00000004 64 0001 74 64 0003 6e696c 64 0001 73 64 0003 6e696c
        64 0002 6f70 61 0b 64 0001 64 64 0003 6e696c";
    let ours = from_json(r#"{"t":null,"s":null,"op":11,"d":null}"#).unwrap();
    assert_eq!(ours, bytes(discords));
}

#[test]
fn frames_of_erlpack_are_read_as_it_was_given_them() {
    let identify = "8374000000026d000000026f7061026d000000016474000000076d00000005746f6b656e6d
        00000005612e622e636d00000007696e74656e747362000082016d00000008636f6d70726573737305
        66616c73656d0000000573686172646c00000002610061016a6d0000000f6c617267655f7468726573
        686f6c6461fa6d0000000a70726f7065727469657374000000036d000000026f736d000000056c696e
        75786d0000000762726f777365726d00000001786d000000066465766963656d00000001786d000000
        0870726573656e636574000000046d000000067374617475736d000000066f6e6c696e656d00000005
        73696e6365464279b4b024a800006d0000000361666b730566616c73656d0000000a61637469766974
        6965736a";
    let given = json!({"op": 2, "d": {"token": "a.b.c", "intents": 33281, "compress": false,
        "shard": [0, 1], "large_threshold": 250,
        "properties": {"os": "linux", "browser": "x", "device": "x"},
        "presence": {"status": "online", "since": 1_766_490_000_000.0, "afk": false,
            "activities": []}}});
    assert_eq!(read(identify), Some(given));

    let members = "8374000000026d000000026f7061086d000000016474000000066d000000086775696c645f69
        646d00000013313538353236373037363836353331303434376d00000008757365725f6964736c0000
        00016d00000013313538353236373037363836353331303434386a6d0000000571756572797303
        6e696c6d000000056c696d697461006d000000056e6f6e63656d00000005c3a9e29c936d0000000970
        726573656e636573730474727565";
    let given = json!({"op": 8, "d": {"guild_id": "1585267076865310447",
        "user_ids": ["1585267076865310448"], "query": null, "limit": 0, "nonce": "é✓",
        "presences": true}});
    assert_eq!(read(members), Some(given));

    let numbers = "6c0000000c610061ff620000010062ffffffff6280000000627fffffff6e0400000000806e04
        00ffffffff4641f0000000000000463ff800000000000046bfd0000000000000467e37e43c8800759c6a";
    let given = json!([
        0,
        255,
        256,
        -1,
        i32::MIN,
        i32::MAX,
        1_u64 << 31,
        u32::MAX,
        4_294_967_296.0,
        1.5,
        -0.25,
        1e300
    ]);
    assert_eq!(under_d(numbers), Some(given));
}

#[test]
fn what_eterl_writes_otherwise_is_read_too() {
    assert_eq!(under_d("77 03 6e696c"), Some(Value::Null));
    assert_eq!(under_d("77 04 74727565"), Some(json!(true)));
    assert_eq!(under_d("64 0005 66616c7365"), Some(json!(false)));
    assert_eq!(under_d("76 0003 6e696c"), Some(Value::Null));
    let an_id = "6e 08 00 6f0c1b0b2b080016";
    let id = u64::from_le_bytes([0x6f, 0x0c, 0x1b, 0x0b, 0x2b, 0x08, 0x00, 0x16]);
    assert_eq!(under_d(an_id), Some(json!(id)));
    assert_eq!(under_d("6e 01 01 05"), Some(json!(-5)));
    assert_eq!(under_d("6b 0002 0001"), Some(json!([0, 1])));
}

#[test]
fn what_discord_closes_on_is_refused() {
    for (what, term) in [
        ("nothing", ""),
        ("no version", "74 00000000"),
        ("another version", "82 74 00000000"),
        ("cut short", "83 74 00000001 6d 00000001"),
        ("a key as small atom", "83 74 00000001 73 01 64 61 01"),
        ("a key as atom", "83 74 00000001 64 0001 64 61 01"),
        ("the atom null", "83 73 04 6e756c6c"),
        ("an unknown atom", "83 73 02 6f6b"),
        ("a tuple", "83 68 01 61 01"),
        ("a pid", "83 67 73 01 61 00000001 00000001 00"),
        ("a packed term", "83 50 00000002 789c4b6400000200c4"),
        ("a list with another end", "83 6c 00000001 61 01 61 02"),
        ("text that is none", "83 6d 00000001 ff"),
        ("a float that is no number", "83 46 7ff8000000000000"),
        ("a number of nine bytes", "83 6e 09 00 010101010101010101"),
        ("a sign that is none", "83 6e 01 02 01"),
        ("a number below the least", "83 6e 08 01 0100000000000080"),
        ("a large number's tag", "83 6f 00000001 00 01"),
    ] {
        assert_eq!(read(term), None, "{what}");
    }
    assert_eq!(read("83 61 07 ff ff"), Some(json!(7)), "bytes behind it");
}

#[test]
fn a_small_term_does_not_become_a_large_value() {
    let list = |count: usize| {
        let mut term = vec![131, 107];
        term.extend((count as u16).to_be_bytes());
        term.resize(term.len() + count, 7);
        term
    };
    assert!(to_json(&list(8_000), ROOM).is_some());
    assert!(to_json(&list(8_192), ROOM).is_none());
    // Lists that promise more than there is, each inside the one before.
    let promises = [&[131][..], &[108, 255, 255, 255, 255].repeat(3_000)].concat();
    assert!(to_json(&promises, ROOM).is_none());
    let promise = [131, 108, 255, 255, 255, 255, 97, 1];
    assert!(to_json(&promise, ROOM).is_none());
}

#[test]
fn a_term_may_only_be_so_deep() {
    let nested = |depth: usize| {
        let mut term = vec![131];
        term.extend([108, 0, 0, 0, 1].repeat(depth));
        term.push(106);
        term.extend(vec![106; depth]);
        to_json(&term, ROOM)
    };
    assert!(nested(32).is_some());
    assert!(nested(33).is_none());
}

/// Every frame below reads, or is refused, and what reads is no larger than it may be.
#[test]
fn noise_never_panics_and_never_grows() {
    let frame = r#"{"op":2,"d":{"token":"a","intents":3276799,"n":-7,"f":1.5,"big":-5000000000,
        "shard":[0,1],"id":"1585267076865310447","on":true,"off":null,"list":["a",[],{}]}}"#;
    let atoms_as_text = |term: &[u8]| {
        let mut out = Vec::new();
        let mut rest = term;
        while let Some((byte, after)) = rest.split_first() {
            let is_word = [&b"nil"[..], b"true", b"false"].iter().any(|word| {
                after.len() > 2
                    && after[2..].starts_with(word)
                    && usize::from(after[1]) == word.len()
            });
            if *byte == 100 && after.first() == Some(&0) && !is_word {
                out.extend([109, 0, 0, 0, after[1]]);
                rest = &after[2..];
            } else {
                out.push(*byte);
                rest = after;
            }
        }
        out
    };
    let good = atoms_as_text(&from_json(frame).unwrap());
    let read = to_json(&good, ROOM).expect("the term nothing was done to");
    assert_eq!(read["d"]["intents"], 3_276_799);

    let mut state = 0x9E37_79B9_7F4A_7C15_u64;
    let mut next = |below: usize| {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        (state % below as u64) as usize
    };
    const TAGS: [u8; 16] = [
        70, 80, 97, 98, 100, 104, 106, 107, 108, 109, 110, 111, 115, 116, 118, 119,
    ];
    let mut taken = 0;
    for round in 0..200_000 {
        let mut term = if round % 4 == 0 {
            let len = next(64);
            (0..len).map(|_| next(256) as u8).collect()
        } else {
            good.clone()
        };
        for _ in 0..=next(4) {
            if term.is_empty() {
                break;
            }
            let at = next(term.len());
            match next(5) {
                0 => term[at] = next(256) as u8,
                1 => term[at] = TAGS[next(TAGS.len())],
                2 => term.truncate(at),
                3 => term.insert(at, next(256) as u8),
                _ => {
                    let piece = term[at..].to_vec();
                    term.splice(at..at, piece);
                }
            }
        }
        if round % 4 == 0 {
            term.insert(0, 131);
        }
        const LITTLE: usize = 512;
        if let Some(value) = to_json(&term, LITTLE) {
            taken += 1;
            // A number may be written longer than it was counted, never by more than this.
            assert!(value.to_string().len() <= 16 * LITTLE, "{term:?}");
        }
    }
    assert!(
        taken > 1_000,
        "only {taken} were read, so the rest tested little"
    );
}

#[test]
fn ids_go_out_as_numbers_and_what_only_looks_like_one_stays_text() {
    let id = "1585267076865310447";
    let big = [
        &[110, 8, 0][..],
        &1_585_267_076_865_310_447_u64.to_le_bytes(),
    ]
    .concat();
    let text = [&[109, 0, 0, 0, 19][..], id.as_bytes()].concat();
    let holds = |json: String, part: &[u8]| written(&json).windows(part.len()).any(|at| at == part);
    for key in [
        "id",
        "guild_id",
        "roles",
        "mention_roles",
        "applied_tags",
        "ids",
        "channel_ids",
    ] {
        let one = format!(r#"{{"{key}":"{id}"}}"#);
        assert!(holds(one, &big), "{key}");
        assert!(
            holds(format!(r#"{{"{key}":["{id}"]}}"#), &big),
            "{key} as a list"
        );
    }
    for key in [
        "content",
        "custom_id",
        "nonce",
        "permissions",
        "values",
        "value",
        "name",
    ] {
        assert!(holds(format!(r#"{{"{key}":"{id}"}}"#), &text), "{key}");
    }
    // Beneath an object the key is another one.
    assert!(holds(format!(r#"{{"roles":[{{"name":"{id}"}}]}}"#), &text));
    for odd in [
        "12",
        "+1585267076865310447",
        "01585267076865310447",
        "abc",
        "",
    ] {
        let odd_text = [&[109, 0, 0, 0, odd.len() as u8][..], odd.as_bytes()].concat();
        assert!(
            holds(format!(r#"{{"session_id":"{odd}"}}"#), &odd_text),
            "{odd}"
        );
    }
}

#[test]
fn names_of_events_and_fields_are_atoms_and_other_keys_text() {
    let sent = written(r#"{"t":"READY","d":{"t":"x","session_type":"normal"}}"#);
    let wanted = bytes(
        "74 00000002 64 0001 74 64 0005 5245414459 64 0001 64 74 00000002
        64 0001 74 6d 00000001 78 64 000c 73657373696f6e5f74797065 64 0006 6e6f726d616c",
    );
    assert_eq!(sent, wanted);
    let sent = written(r#"{"1585267076865310447":1,"en-US":2,"nil":3}"#);
    let wanted = bytes(
        "74 00000003 6d 00000013 31353835323637303736383635333130343437 61 01
        6d 00000005 656e2d5553 61 02 6d 00000003 6e696c 61 03",
    );
    assert_eq!(sent, wanted);
}

#[test]
fn every_kind_of_value_goes_out_as_discord_sends_it() {
    for (json, term) in [
        ("255", "61 ff"),
        ("256", "62 00000100"),
        ("-1", "62 ffffffff"),
        ("2147483648", "6e 04 00 00000080"),
        ("4294967296", "6e 05 00 0000000001"),
        ("-5000000000", "6e 05 01 00f2052a01"),
        ("1.5", "46 3ff8000000000000"),
        ("[]", "6a"),
        ("[0,1]", "6c 00000002 61 00 61 01 6a"),
        ("{}", "74 00000000"),
        (r#""é""#, "6d 00000002 c3a9"),
        (r#""a\nb""#, "6d 00000003 610a62"),
        ("true", "64 0004 74727565"),
    ] {
        assert_eq!(written(json), bytes(term), "{json}");
    }
}
