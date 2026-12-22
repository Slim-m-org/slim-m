// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The board render's rules (decision 0147): limits, who may ask, caching, load and pictures.

use std::time::Duration;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::http::{hold_render_slots, set_render_deadline};
use slimm_server::permissions::Permissions;
use tower::ServiceExt;

use crate::canvas_edges::rig;
use crate::canvas_ops::fixtures::member;
use crate::canvas_render::SERIAL;

const REGION: &str = "min_x=0&min_y=0&max_x=400&max_y=300";

fn error_of(body: &[u8]) -> Value {
    serde_json::from_slice(body).unwrap_or(Value::Null)
}

#[tokio::test]
async fn every_bad_request_is_a_400_and_a_good_one_is_not() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    for query in [
        "min_x=0&min_y=0&max_x=400",
        "min_x=5&min_y=0&max_x=1&max_y=10",
        "min_x=0&min_y=0&max_x=0&max_y=10",
        "min_x=0&min_y=0&max_x=9000&max_y=10",
        "min_x=5000&min_y=0&max_x=5100&max_y=10",
        "min_x=0&min_y=0&max_x=100&max_y=100&scale=0.05",
        "min_x=0&min_y=0&max_x=100&max_y=100&scale=4.5",
        "min_x=0&min_y=0&max_x=100&max_y=100&scale=NaN",
        "min_x=0&min_y=0&max_x=100&max_y=100&scale=abc",
        "min_x=0&min_y=0&max_x=2000&max_y=1000&scale=4",
        "scale=1",
        "format=jpeg",
    ] {
        let answer = rig.render(query).await;
        assert_eq!(
            answer.status,
            StatusCode::BAD_REQUEST,
            "{query}: {}",
            answer.text()
        );
    }
    for query in [
        "",
        "scale=0.1",
        "min_x=-5000&min_y=-5000&max_x=100&max_y=100",
        "min_x=0&min_y=0&max_x=2000&max_y=1000&scale=1&format=svg",
    ] {
        let answer = rig.render(query).await;
        assert_eq!(answer.status, StatusCode::OK, "{query}: {}", answer.text());
    }
}

#[tokio::test]
async fn a_region_past_the_board_is_clamped_and_says_so() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let answer = rig
        .render("min_x=-2000&min_y=-100&max_x=100&max_y=100&format=svg")
        .await;
    assert_eq!(answer.status, StatusCode::OK);
    assert_eq!(answer.header("x-canvas-region"), "-960,-100,100,100");
}

#[tokio::test]
async fn only_someone_who_can_see_an_open_board_may_render_it() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let (bob, bob_id) = member(&rig.store, "bob").await;
    assert_eq!(
        rig.render_as(&bob, REGION, None).await.status,
        StatusCode::OK,
        "a spectator may"
    );
    let signed_out = rig
        .app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/channels/{}/canvas/render?{REGION}", rig.channel))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(signed_out.status(), StatusCode::UNAUTHORIZED);

    rig.store
        .set_member_overwrite(
            rig.channel,
            bob_id,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    let hidden = rig.render_as(&bob, REGION, None).await;
    assert_eq!(hidden.status, StatusCode::FORBIDDEN);
    assert_eq!(
        error_of(&hidden.body).get("code"),
        None,
        "not told apart from a closed board"
    );
}

#[tokio::test]
async fn a_closed_board_a_dm_and_a_missing_channel_are_refused_as_every_board_read_is() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let voice = rig.store.create_channel("quiet", "voice").await.unwrap().id;
    let friend = rig.store.create_user("friend", "Friend").await.unwrap().id;
    let dm = rig.store.open_dm(rig.root_id, friend).await.unwrap().id;
    let ask = |channel: String| {
        let rig = &rig;
        async move {
            let uri = format!("/channels/{channel}/canvas/render?{REGION}");
            let request = Request::builder()
                .uri(uri)
                .header("authorization", format!("Bearer {}", rig.root));
            let response = rig
                .app
                .clone()
                .oneshot(request.body(Body::empty()).unwrap())
                .await
                .unwrap();
            let status = response.status();
            let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
                .await
                .unwrap();
            (status, error_of(&bytes))
        }
    };
    let (status, body) = ask(voice.to_string()).await;
    assert_eq!(
        (status, body["code"].as_str()),
        (StatusCode::FORBIDDEN, Some("canvas_off"))
    );
    let (status, _) = ask(dm.to_string()).await;
    assert_eq!(status, StatusCode::OK, "a DM has a board");
    let (status, _) = ask(uuid::Uuid::now_v7().to_string()).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn a_repeat_with_the_tag_is_a_304_until_the_board_or_the_question_changes() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    rig.quick("note", (10.0, 10.0, 100.0, 50.0), json!({}))
        .await;
    let first = rig.render_as(&rig.root, REGION, None).await;
    let tag = first.header("etag").to_owned();
    assert!(
        tag.starts_with('"') && first.header("cache-control").contains("private"),
        "{tag}"
    );

    let again = rig.render_as(&rig.root, REGION, Some(&tag)).await;
    assert_eq!(again.status, StatusCode::NOT_MODIFIED);
    assert!(again.body.is_empty());
    assert_eq!(again.header("etag"), tag);
    let weak = rig
        .render_as(&rig.root, REGION, Some(&format!("W/{tag}")))
        .await;
    assert_eq!(weak.status, StatusCode::NOT_MODIFIED);

    let svg = rig
        .render_as(&rig.root, &format!("{REGION}&format=svg"), Some(&tag))
        .await;
    assert_eq!(
        svg.status,
        StatusCode::OK,
        "the other format is another picture"
    );
    assert_ne!(svg.header("etag"), tag);
    let scaled = rig
        .render_as(&rig.root, &format!("{REGION}&scale=2"), Some(&tag))
        .await;
    assert_eq!(scaled.status, StatusCode::OK);

    rig.quick("note", (200.0, 10.0, 100.0, 50.0), json!({}))
        .await;
    let changed = rig.render_as(&rig.root, REGION, Some(&tag)).await;
    assert_eq!(
        changed.status,
        StatusCode::OK,
        "a new object is a new picture"
    );
    assert_ne!(changed.header("etag"), tag);
}

#[tokio::test]
async fn a_server_at_its_render_limit_says_busy_and_a_slow_render_says_so() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    rig.quick(
        "note",
        (10.0, 10.0, 100.0, 50.0),
        json!({ "text": "hello" }),
    )
    .await;
    {
        let _held = hold_render_slots();
        let busy = rig.render(REGION).await;
        assert_eq!(busy.status, StatusCode::SERVICE_UNAVAILABLE);
        assert_eq!(error_of(&busy.body)["code"], "canvas_render_busy");
        let cached = rig.render_as(&rig.root, REGION, Some("\"0-0\"")).await;
        assert_eq!(
            cached.status,
            StatusCode::SERVICE_UNAVAILABLE,
            "only a matching tag skips the slot"
        );
    }
    set_render_deadline(Duration::ZERO);
    let slow = rig.render(REGION).await;
    set_render_deadline(Duration::from_secs(2));
    assert_eq!(slow.status, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(error_of(&slow.body)["code"], "canvas_render_timeout");
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(
        rig.render(REGION).await.status,
        StatusCode::OK,
        "the slots came back"
    );
}

#[tokio::test]
async fn a_render_charges_the_callers_own_budget() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let (bob, _) = member(&rig.store, "bob").await;
    let mut limited = None;
    for _ in 0..25 {
        let answer = rig
            .render_as(&bob, "min_x=0&min_y=0&max_x=10&max_y=10&format=svg", None)
            .await;
        if answer.status == StatusCode::TOO_MANY_REQUESTS {
            limited = Some(answer);
            break;
        }
    }
    assert!(
        limited.is_some(),
        "a burst of twenty is not twenty-five back to back"
    );
    assert_eq!(
        rig.render("min_x=0&min_y=0&max_x=10&max_y=10").await.status,
        StatusCode::OK,
        "another account's budget is whole"
    );
}

#[tokio::test]
async fn a_board_past_the_object_cap_draws_the_topmost_and_says_it_cut() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    for slot in 0..5_001u32 {
        let at = (
            -950.0 + f64::from(slot % 250) * 15.0,
            -530.0 + f64::from(slot / 250) * 15.0,
        );
        rig.quick(
            "shape",
            (at.0, at.1, 10.0, 10.0),
            json!({ "shape": "rectangle" }),
        )
        .await;
    }
    let answer = rig
        .render("min_x=-960&min_y=-540&max_x=2880&max_y=620&format=svg")
        .await;
    assert_eq!(answer.status, StatusCode::OK);
    assert_eq!(answer.header("x-canvas-truncated"), "true");
    assert_eq!(answer.text().matches("data-kind=\"shape\"").count(), 5_000);
}

pub(crate) fn solid_png(side: u32, rgb: [u8; 3]) -> Vec<u8> {
    let mut bytes = Vec::new();
    image::RgbImage::from_pixel(side, side, image::Rgb(rgb))
        .write_to(
            &mut std::io::Cursor::new(&mut bytes),
            image::ImageFormat::Png,
        )
        .unwrap();
    bytes
}

pub(crate) async fn upload(rig: &crate::canvas_edges::Rig, token: &str, bytes: Vec<u8>) -> String {
    let request = Request::builder()
        .method("POST")
        .uri("/attachments?filename=pic.png")
        .header("authorization", format!("Bearer {token}"))
        .body(Body::from(bytes))
        .unwrap();
    let response = rig.app.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::CREATED);
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    serde_json::from_slice::<Value>(&bytes).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned()
}

#[tokio::test]
async fn a_picture_on_the_board_is_drawn_from_our_own_attachment_and_nothing_is_fetched() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let attachment = upload(&rig, &rig.root, solid_png(40, [0, 0, 255])).await;
    let shown = rig
        .quick(
            "image",
            (100.0, 100.0, 120.0, 120.0),
            json!({ "attachment": attachment }),
        )
        .await;
    let lost = rig
        .quick(
            "image",
            (250.0, 100.0, 100.0, 100.0),
            json!({ "attachment": "ab".repeat(32) }),
        )
        .await;
    let outside = rig
        .quick(
            "image",
            (250.0, 220.0, 100.0, 60.0),
            json!({ "attachment": "http://127.0.0.1:1/x.png" }),
        )
        .await;

    let png = rig.render(&format!("{REGION}&scale=1")).await;
    assert_eq!(png.status, StatusCode::OK, "{}", png.text());
    let rgb = image::load_from_memory(&png.body).unwrap().to_rgb8();
    assert_eq!(
        rgb.get_pixel(160, 160).0,
        [0, 0, 255],
        "the picture's own pixels"
    );
    assert_eq!(
        rgb.get_pixel(300, 150).0,
        [0xE9, 0xEA, 0xEC],
        "an attachment nobody has is a box"
    );

    let svg = rig.render(&format!("{REGION}&format=svg")).await.text();
    assert!(
        svg.contains("data:image/png;base64,"),
        "a preview is embedded"
    );
    assert!(
        !svg.contains("127.0.0.1"),
        "an address in props is never followed"
    );
    for id in [&shown, &lost, &outside] {
        assert!(svg.contains(id.as_str()));
    }
}

#[tokio::test]
async fn a_picture_follows_the_rule_a_download_does() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let (bob, _) = member(&rig.store, "bob").await;
    let linked = upload(&rig, &rig.root, solid_png(40, [0, 0, 255])).await;
    let (status, placed) = crate::canvas_ops::fixtures::post_object(
        &rig.app,
        rig.channel,
        &rig.root,
        json!({
            "id": crate::canvas_ops::fixtures::id(), "kind": "image", "x": 10.0, "y": 10.0, "w": 80.0, "h": 80.0,
            "props": { "attachment": linked, "content_type": "image/png" },
        }),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED, "{placed}");
    let unlinked = upload(&rig, &rig.root, solid_png(41, [0, 255, 0])).await;
    rig.quick(
        "image",
        (200.0, 10.0, 80.0, 80.0),
        json!({ "attachment": unlinked }),
    )
    .await;

    let boxes = |svg: &str| svg.matches("data:image/png").count();
    let own = rig.render(&format!("{REGION}&format=svg")).await.text();
    assert_eq!(boxes(&own), 2, "the uploader may fetch both");
    let theirs = rig
        .render_as(&bob, &format!("{REGION}&format=svg"), None)
        .await
        .text();
    assert_eq!(
        boxes(&theirs),
        1,
        "bob sees a picture the board links, and a box for one nothing links"
    );
}

#[tokio::test]
async fn a_large_picture_is_drawn_from_a_small_preview_of_it() {
    let _turn = SERIAL.lock().await;
    // What is drawn is under test, not how fast: deriving the preview can take seconds on a loaded runner.
    slimm_server::http::set_picture_budget(std::time::Duration::from_secs(60));
    let rig = rig().await;
    let attachment = upload(&rig, &rig.root, solid_png(1500, [200, 30, 30])).await;
    rig.quick(
        "image",
        (50.0, 50.0, 300.0, 200.0),
        json!({ "attachment": attachment }),
    )
    .await;

    let svg = rig.render(&format!("{REGION}&format=svg")).await.text();
    let embedded = svg
        .split("base64,")
        .nth(1)
        .unwrap()
        .split('"')
        .next()
        .unwrap();
    let bytes =
        base64::Engine::decode(&base64::engine::general_purpose::STANDARD, embedded).unwrap();
    let decoded = image::load_from_memory(&bytes).unwrap();
    assert!(decoded.width() <= 320, "{}", decoded.width());

    let png = rig.render(&format!("{REGION}&scale=1")).await;
    let pixel = image::load_from_memory(&png.body)
        .unwrap()
        .to_rgb8()
        .get_pixel(200, 150)
        .0;
    assert!(
        pixel[0] > 180 && pixel[1] < 60 && pixel[2] < 60,
        "{pixel:?}"
    );
}

#[test]
fn the_rasteriser_reads_no_file_a_picture_href_names() {
    let (dir, _guard) = crate::support::TestDirGuard::new("slimm-render-href");
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("red.png");
    std::fs::write(&path, solid_png(20, [255, 0, 0])).unwrap();
    let svg = format!(
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 20 20"><image x="0" y="0" width="20" height="20" href="{}"/></svg>"#,
        path.display()
    );
    let png = slimm_server::canvas_render::raster::png(
        &svg,
        20,
        20,
        &slimm_server::canvas_render::budget::Cancel::new(
            std::time::Instant::now() + std::time::Duration::from_secs(60),
        ),
    )
    .unwrap();
    let pixel = image::load_from_memory(&png)
        .unwrap()
        .to_rgba8()
        .get_pixel(10, 10)
        .0;
    assert_eq!(pixel[3], 0, "nothing was drawn from the file: {pixel:?}");
}

#[tokio::test]
async fn a_picture_whose_file_cannot_be_read_is_a_box_and_leaves_a_log_line() {
    let (logs, _guard) = crate::support::log_capture::capture();
    let _turn = SERIAL.lock().await;
    let mut rig = rig().await;
    let media = slimm_server::media::Media::for_tests();
    rig.app = crate::support::app::builder(rig.store.clone())
        .media(media.clone())
        .router();
    let attachment = upload(&rig, &rig.root, solid_png(40, [0, 0, 255])).await;
    std::fs::remove_file(media.volume_dir().join(&attachment)).unwrap();
    rig.quick(
        "image",
        (100.0, 100.0, 120.0, 120.0),
        json!({ "attachment": attachment }),
    )
    .await;

    let png = rig.render(&format!("{REGION}&scale=1")).await;

    assert_eq!(png.status, StatusCode::OK, "{}", png.text());
    let text = logs.text();
    assert!(
        text.contains("a canvas picture could not be read"),
        "{text}"
    );
    assert!(text.contains(&attachment), "{text}");
}

fn noise_png(side: u32, seed: u32) -> Vec<u8> {
    let mut state = seed.wrapping_mul(2_654_435_761) | 1;
    let image = image::RgbImage::from_fn(side, side, |_, _| {
        let mut next = || {
            state ^= state << 13;
            state ^= state >> 17;
            state ^= state << 5;
            (state >> 24) as u8
        };
        image::Rgb([next(), next(), next()])
    });
    let mut bytes = Vec::new();
    image
        .write_to(
            &mut std::io::Cursor::new(&mut bytes),
            image::ImageFormat::Png,
        )
        .unwrap();
    bytes
}

#[tokio::test]
async fn pictures_left_out_for_the_byte_total_mark_the_render_cut() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    for seed in 1..=9 {
        let attachment = upload(&rig, &rig.root, noise_png(1400, seed)).await;
        rig.quick(
            "image",
            (0.0, 0.0, 600.0, 600.0),
            json!({ "attachment": attachment }),
        )
        .await;
    }
    let answer = rig.render(&format!("{REGION}&format=svg")).await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.text());
    let embedded = answer.text().matches("<image ").count();
    assert!((1..9).contains(&embedded), "{embedded}");
    assert_eq!(answer.header("x-canvas-truncated"), "true");
}
