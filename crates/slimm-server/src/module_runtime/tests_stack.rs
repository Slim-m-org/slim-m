// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How much of the host's own stack a run takes. It is on a blocking thread with
//! the default 2 MiB.

use std::sync::Arc;

use super::tests_fixtures::{GENEROUS, sha256_hex, wat};
use super::{CapabilitySurface, InMemoryKv, ModuleHost};

/// `alloc` asks the host again and answers how deep that went, giving up by itself after 20.
const ALLOC_ASKS_AGAIN: &str = r#"
    (module
        (import "slim" "host_call" (func $host_call (param i32 i32) (result i64)))
        (memory (export "memory") 1)
        (global $depth (mut i32) (i32.const 0))
        (func (export "alloc") (param $len i32) (result i32)
            (global.set $depth (i32.add (global.get $depth) (i32.const 1)))
            (if (i32.gt_u (global.get $depth) (i32.load8_u (i32.const 0)))
                (then (i32.store8 (i32.const 0) (global.get $depth))))
            (if (i32.lt_u (global.get $depth) (i32.const 20))
                (then (drop (call $host_call (i32.const 0) (i32.const 1)))))
            (global.set $depth (i32.sub (global.get $depth) (i32.const 1)))
            (i32.const 1024))
        (func (export "run") (param $in_ptr i32) (param $in_len i32) (result i64)
            (drop (call $host_call (i32.const 0) (i32.const 1)))
            (i64.const 1)))
"#;

#[tokio::test]
async fn a_module_cannot_nest_host_calls_in_its_own_alloc() {
    let wasm = wat(ALLOC_ASKS_AGAIN);
    let sha256 = sha256_hex(&wasm);
    let approved = vec!["kv.store".to_owned()];
    let surface = CapabilitySurface::enabled(approved, "nester", Arc::new(InMemoryKv::default()));
    let deepest = ModuleHost::run_with_capabilities(wasm, sha256, GENEROUS, vec![], surface)
        .await
        .expect("the run goes on without the inner answer");
    assert_eq!(
        deepest,
        [2],
        "the host's own alloc, and the one for its answer"
    );
}

/// wasmi's other way to run needs the compiler to turn every call to the next instruction into a
/// jump, and one build setting undoes that: then each instruction a module runs takes stack.
#[test]
fn the_interpreter_does_not_depend_on_the_optimiser_for_its_stack() {
    let manifest = include_str!("../../../../Cargo.toml");
    let wasmi = manifest.lines().find(|line| line.starts_with("wasmi = {"));
    let wasmi = wasmi.unwrap_or_default();
    assert!(wasmi.contains(r#""portable-dispatch""#), "{wasmi}");
    let own = include_str!("../../Cargo.toml");
    assert!(own.lines().any(|line| line == "wasmi.workspace = true"));
}
