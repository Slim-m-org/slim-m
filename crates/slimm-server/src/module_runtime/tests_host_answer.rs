// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An answer to `host_call` reaches the module wherever in a fuel slice the call was made.

use std::sync::Arc;
use std::time::Duration;

use super::tests_fixtures::{GENEROUS, sha256_hex, wat};
use super::{CapabilitySurface, InMemoryKv, ModuleHost, RunError, RunLimits};

const REQUEST: &str = r#"{"capability":"kv.store","op":"get","key":"k"}"#;

/// `alloc` does enough work to be what most often crosses the end of a slice, and `run` asks 200
/// times and returns how many answers never came.
fn asks_often_wasm() -> Vec<u8> {
    wat(&format!(
        r#"(module
            (import "slim" "host_call" (func $host_call (param i32 i32) (result i64)))
            (memory (export "memory") 1)
            (data (i32.const 1024) "{}")
            (func (export "alloc") (param i32) (result i32) (local $i i32)
                (local.set $i (i32.const 20000))
                (loop $l
                    (local.set $i (i32.sub (local.get $i) (i32.const 1)))
                    (br_if $l (local.get $i)))
                (i32.const 8192))
            (func (export "run") (param i32 i32) (result i64) (local $n i32) (local $lost i32)
                (local.set $n (i32.const 200))
                (loop $l
                    (if (i64.eqz (call $host_call (i32.const 1024) (i32.const {len})))
                        (then (local.set $lost (i32.add (local.get $lost) (i32.const 1)))))
                    (local.set $n (i32.sub (local.get $n) (i32.const 1)))
                    (br_if $l (local.get $n)))
                (i32.store (i32.const 0) (local.get $lost))
                (i64.const 4)))"#,
        REQUEST.replace('"', "\\\""),
        len = REQUEST.len()
    ))
}

async fn lost_answers(fuel: u64) -> Result<u32, RunError> {
    let wasm = asks_often_wasm();
    let sha256 = sha256_hex(&wasm);
    let approved = vec!["kv.store".to_owned()];
    let surface = CapabilitySurface::enabled(approved, "asker", Arc::new(InMemoryKv::default()));
    let limits = RunLimits {
        fuel,
        wall: Duration::from_secs(10),
        ..GENEROUS
    };
    let out = ModuleHost::run_with_capabilities(wasm, sha256, limits, vec![], surface).await?;
    Ok(u32::from_le_bytes(out.try_into().expect("four bytes")))
}

#[tokio::test]
async fn no_answer_is_lost_to_the_end_of_a_fuel_slice() {
    assert_eq!(lost_answers(50_000_000).await.expect("runs"), 0);
}

#[tokio::test]
async fn what_the_answers_cost_still_counts_against_the_run() {
    let err = lost_answers(3_000_000).await.expect_err("over budget");
    assert!(matches!(err, RunError::ResourceLimited(_)), "{err}");
}
