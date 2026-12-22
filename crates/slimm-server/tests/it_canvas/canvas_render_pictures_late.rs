// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A render that leaves a picture out for want of memory says so and is not cached as final, and
//! the pictures the rasteriser decodes are charged to the same memory budget as every other decode.

use std::time::Duration;

use serde_json::json;
use slimm_server::media::{Media, MemoryBudget};

use crate::canvas_edges::Rig;
use crate::canvas_ops::fixtures::{general, new_store_and_pool, register};
use crate::canvas_render::SERIAL;
use crate::canvas_render_rules::{solid_png, upload};
use crate::support;

const MIB: u64 = 1024 * 1024;
const REGION: &str = "min_x=0&min_y=0&max_x=400&max_y=300";

async fn rig_with(budget: MemoryBudget) -> Rig {
    let (store, pool, guard) = new_store_and_pool().await;
    let (root, root_id) = register(&store, "root").await;
    let channel = general(&store).await;
    let app = support::app::builder(store.clone())
        .media(Media::for_tests().with_memory_budget(budget))
        .router();
    Rig {
        app,
        store,
        pool,
        channel,
        root,
        root_id,
        _guard: guard,
    }
}

async fn board_with_picture(rig: &Rig) {
    let attachment = upload(rig, &rig.root, solid_png(1500, [200, 30, 30])).await;
    rig.quick(
        "image",
        (50.0, 50.0, 300.0, 200.0),
        json!({ "attachment": attachment }),
    )
    .await;
}

#[tokio::test]
async fn a_picture_left_out_for_lack_of_memory_is_not_cached_as_the_answer() {
    let _turn = SERIAL.lock().await;
    slimm_server::http::set_picture_budget(Duration::from_secs(60));
    let budget = MemoryBudget::new(64 * MIB, Duration::from_millis(50));
    let rig = rig_with(budget.clone()).await;
    // Held from the start but for the one MiB the upload's own strip needs, so no preview is derived before the render asks.
    let busy = budget.admit_within(63 * MIB, Duration::from_secs(1)).await;
    board_with_picture(&rig).await;
    let during = rig.render(&format!("{REGION}&format=svg")).await;
    assert_eq!(during.status, 200, "{}", during.text());
    assert_eq!(during.text().matches("<image ").count(), 0);
    assert_eq!(during.header("x-canvas-truncated"), "true");
    assert_eq!(
        during.header("etag"),
        "",
        "a stale picture would be revalidated"
    );

    drop(busy);
    let after = rig.render(&format!("{REGION}&format=svg")).await;
    assert_eq!(after.text().matches("<image ").count(), 1);
    assert_eq!(after.header("x-canvas-truncated"), "");
    assert_ne!(after.header("etag"), "");
}

#[tokio::test]
async fn a_picture_too_big_to_decode_in_the_budget_is_drawn_as_a_box() {
    let _turn = SERIAL.lock().await;
    slimm_server::http::set_picture_budget(Duration::from_secs(60));
    let rig = rig_with(MemoryBudget::new(4 * MIB, Duration::from_millis(50))).await;
    board_with_picture(&rig).await;

    let png = rig.render(&format!("{REGION}&scale=1")).await;

    assert_eq!(png.status, 200, "{}", png.text());
    assert_eq!(png.header("x-canvas-truncated"), "true");
    let pixel = image::load_from_memory(&png.body)
        .unwrap()
        .to_rgb8()
        .get_pixel(200, 150)
        .0;
    assert!(
        !(pixel[0] > 180 && pixel[1] < 60 && pixel[2] < 60),
        "the picture was decoded outside the budget: {pixel:?}"
    );
}
