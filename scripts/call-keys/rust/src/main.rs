// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Makes and checks `scripts/call-keys/vectors.json`: `cargo run -- write` or `cargo run -- check`.

mod cases;
mod protocol;

use std::path::Path;

fn main() {
    let here = Path::new(env!("CARGO_MANIFEST_DIR"));
    let file = here.join("../vectors.json");
    let list = here.join("../../../crates/slimm-server/src/identity_wordlist.txt");
    let list = std::fs::read_to_string(list).expect("the word list of decision 0112");
    let words: Vec<&str> = list.lines().collect();
    assert_eq!(words.len(), 2048);

    let made = cases::build(&words);
    let refused = cases::check_refusals(&made);
    match std::env::args().nth(1).as_deref() {
        Some("write") => {
            let text = serde_json::to_string_pretty(&made).expect("plain values") + "\n";
            std::fs::write(&file, text).expect("writing the vectors");
            println!("wrote the vectors, {refused} refusals hold");
        }
        Some("check") => {
            let text = std::fs::read_to_string(&file).expect("reading the vectors");
            let stored: serde_json::Value = serde_json::from_str(&text).expect("valid JSON");
            assert_eq!(
                stored, made,
                "the stored vectors differ from the ones made here"
            );
            println!("rust: every vector matches, {refused} refusals hold");
        }
        _ => panic!("say write or check"),
    }
}
