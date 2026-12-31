// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Embed pictures at Discord's own address that mean a picture of this server.

use axum::body::Body;
use axum::http::Request;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use image::ImageFormat;
use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use serde_json::{Value, json};
use slimm_server::http::link_preview::LinkPreviews;
use slimm_server::permissions::Permissions;
use tower::ServiceExt;

use super::emoji::{MANAGES, asked, own_shelf, still};
use super::guild::PICTURE;
use super::interactions::stage_in;
use super::support::app::TestApp;
use super::support::ws::read_frame_of_type;
use super::world::{PLAIN, World};

pub const CDN: &str = "https://cdn.discordapp.com";

/// A world that asks nobody outside for the pictures of links, unless `previews` is set.
pub async fn world(name: &str, previews: bool) -> World {
    let links = LinkPreviews::for_test();
    links.set_override(Some(previews));
    let app = TestApp::start_with(name, |state| state.link_previews(links)).await;
    World::in_app(app, PLAIN | Permissions::MANAGE_SERVER.bits()).await
}

/// The status and first bytes of what a member's app gets for a picture's token.
pub async fn load(world: &World, token: &str) -> (u16, Vec<u8>) {
    let request = Request::get(format!("/link-preview/image/{token}"))
        .header(
            "authorization",
            format!("Bearer {}", world.app.member.token),
        )
        .body(Body::empty());
    let answer = world.app.router.clone().oneshot(request.unwrap()).await;
    let answer = answer.unwrap();
    let status = answer.status().as_u16();
    let bytes = axum::body::to_bytes(answer.into_body(), 1 << 20).await;
    (status, bytes.unwrap()[..4].to_vec())
}

/// The newest message's embeds, as a member's app gets them.
pub async fn shown(world: &World) -> Value {
    let path = format!("/channels/{}/messages?limit=1", world.general_uuid);
    world.member_reads(&path).await[0]["embeds"].clone()
}

const PNG: [u8; 4] = [0x89, b'P', b'N', b'G'];

#[tokio::test]
async fn a_picture_of_ours_is_shown_from_here() {
    let world = world("pointed", false).await;
    let change = json!({"avatar": PICTURE, "banner": PICTURE});
    let me = world.ok("PATCH", "/users/@me", change).await;
    let (id, avatar) = (&world.bot_id, me["avatar"].as_str().unwrap());
    let banner = me["banner"].as_str().unwrap();
    let avatar = format!("{CDN}/avatars/{id}/{avatar}.webp?size=2048");
    let banner = format!("https://media.discordapp.net/banners/{id}/{banner}.png");
    let stand_in = format!("{CDN}/embed/avatars/4.png");
    let embeds = json!([
        {"title": "a", "image": {"url": avatar}, "thumbnail": {"url": stand_in}},
        {"title": "b", "image": {"url": banner}},
    ]);
    let sent = world.say(json!({"embeds": embeds})).await;
    assert_eq!(
        sent["embeds"][0]["image"]["url"],
        json!(avatar),
        "to the bot"
    );
    let embeds = shown(&world).await;
    for token in [
        &embeds[0]["image_token"],
        &embeds[0]["thumbnail_token"],
        &embeds[1]["image_token"],
    ] {
        let token = token.as_str().unwrap_or_else(|| panic!("{embeds}"));
        assert_eq!(load(&world, token).await, (200, PNG.to_vec()));
    }
    let before = embeds[0]["image_token"].clone();
    let me = world
        .ok("PATCH", "/users/@me", json!({"avatar": PICTURE}))
        .await;
    let new = me["avatar"].as_str().unwrap();
    let new = format!("{CDN}/avatars/{id}/{new}.png");
    world
        .say(json!({"embeds": [{"image": {"url": new}}]}))
        .await;
    let now = shown(&world).await[0]["image_token"].clone();
    assert!(now.is_string() && now != before, "apps keep the old one");
}

/// The type a bot is told and the type the bytes are.
async fn fetched(world: &World, path: &str) -> (String, Option<ImageFormat>) {
    let request = Request::get(path).body(Body::empty()).unwrap();
    let answer = world.app.router.clone().oneshot(request).await.unwrap();
    assert_eq!(answer.status().as_u16(), 200, "{path}");
    let kind = answer.headers()["content-type"].to_str().unwrap().into();
    let bytes = axum::body::to_bytes(answer.into_body(), 1 << 24).await;
    let bytes = bytes.unwrap();
    assert!(image::load_from_memory(&bytes).is_ok(), "{path}");
    (kind, image::guess_format(&bytes).ok())
}

#[tokio::test]
async fn a_bot_that_asks_for_a_png_gets_no_webp() {
    let world = World::with("pointed-format", MANAGES).await;
    let see_through = image::RgbaImage::from_fn(1400, 1100, |x, y| {
        let mixed = (x ^ y.wrapping_mul(0x9E37_79B9)).wrapping_mul(0x85EB_CA6B);
        let grain = if x < 60 {
            (mixed >> 13) as u8 & 0xC0
        } else {
            0
        };
        image::Rgba([grain, 60, 30, (y / 5) as u8])
    });
    let mut png = Vec::new();
    let small = PngEncoder::new_with_quality(&mut png, CompressionType::Best, FilterType::NoFilter);
    see_through.write_with_encoder(small).unwrap();
    let emoji = asked("wide", "png", &png);
    let picture = &emoji["image"];
    let change = json!({"avatar": picture, "banner": picture});
    let me = world.ok("PATCH", "/users/@me", change).await;
    let made = world.ok("POST", &own_shelf(&world), emoji.clone()).await;
    let hash = |field: &str| me[field].as_str().unwrap().to_owned();
    let id = &world.bot_id;
    for place in [
        format!("/cdn/avatars/{id}/{}", hash("avatar")),
        format!("/cdn/banners/{id}/{}", hash("banner")),
        format!("/cdn/emojis/{}", made["id"].as_str().unwrap()),
    ] {
        let webp = ("image/webp".to_owned(), Some(ImageFormat::WebP));
        assert_eq!(fetched(&world, &format!("{place}.webp")).await, webp);
        for ending in ["png?size=512", "PNG", "jpg", "jpeg"] {
            let png = ("image/png".to_owned(), Some(ImageFormat::Png));
            let path = format!("{place}.{ending}");
            assert_eq!(fetched(&world, &path).await, png, "{path}");
        }
    }
}

#[tokio::test]
async fn a_layouts_picture_is_shown_from_here_too() {
    let world = world("pointed-layout", false).await;
    let media = json!({"url": format!("{CDN}/embed/avatars/1.png")});
    let section = json!({"type": 9, "components": [{"type": 10, "content": "x"}],
        "accessory": {"type": 11, "media": media}});
    let sent = json!({"flags": 1 << 15, "components": [section]});
    world.say(sent).await;
    let path = format!("/channels/{}/messages?limit=1", world.general_uuid);
    let message = world.member_reads(&path).await[0].clone();
    // Once for apps that draw the layout, once for those that do not.
    for token in [
        &message["layout"][0]["thumbnail"]["image_token"],
        &message["embeds"][0]["image_token"],
    ] {
        let token = token.as_str().unwrap_or_else(|| panic!("{message}"));
        assert_eq!(load(&world, token).await.0, 200);
    }
}

#[tokio::test]
async fn an_answer_only_one_person_sees_keeps_the_picture_when_it_is_edited() {
    let world = world("pointed-private", false).await;
    let mut stage = stage_in(world, json!({"name": "a", "description": "x"})).await;
    let mut client = stage.client().await;
    let asked = stage.run(json!([]), None).await;
    let embed = json!({"title": "t", "image": {"url": format!("{CDN}/embed/avatars/1.png")}});
    let data = json!({"flags": 64, "embeds": [embed]});
    stage.answer(&asked, json!({"type": 4, "data": data})).await;
    let first = read_frame_of_type(&mut client, "message.ephemeral").await;
    let token = first["message"]["embeds"][0]["image_token"].clone();
    assert!(token.is_string(), "{first}");
    let original = format!("{}/messages/@original", stage.webhook(&asked));
    let more = json!({"content": "more"});
    stage.world.ok("PATCH", &original, more).await;
    let second = read_frame_of_type(&mut client, "message.ephemeral").await;
    assert_eq!(second["message"]["embeds"][0]["image_token"], token);
}

#[tokio::test]
async fn every_other_address_stays_as_it_is() {
    let world = world("pointed-others", true).await;
    let change = json!({"avatar": PICTURE});
    let me = world.ok("PATCH", "/users/@me", change).await;
    let (id, hash) = (&world.bot_id, me["avatar"].as_str().unwrap());
    let zeros = "0".repeat(hash.len());
    let path = format!("/channels/{}/messages", world.general);
    let files = [("files[0]", "a.png", "one")];
    let file = world.form(("POST", &path), json!({}), &files).await.body;
    let file = file["attachments"][0]["url"].as_str().unwrap();
    let file = &file[file.find("/cdn/").unwrap() + "/cdn".len()..];
    for address in [
        format!("{CDN}/avatars/{id}/{zeros}.png"),
        format!("{CDN}/avatars/1/{hash}.png"),
        format!("{CDN}/icons/1/{hash}.png"),
        format!("{CDN}/emojis/512367613339369475.png"),
        format!("{CDN}/embed/avatars/6.png"),
        format!("{CDN}/avatars/{id}/{hash}.png/more.png"),
        format!("https://cdn.discordapp.com.example.org/avatars/{id}/{hash}.png"),
        format!("https://example.org/avatars/{id}/{hash}.png"),
        format!("{CDN}{file}"),
    ] {
        world
            .say(json!({"embeds": [{"image": {"url": address}}]}))
            .await;
        let token = shown(&world).await[0]["image_token"].clone();
        let (name, _) = token.as_str().unwrap().split_once('.').unwrap();
        let name = String::from_utf8(URL_SAFE_NO_PAD.decode(name).unwrap()).unwrap();
        assert_eq!(name, address);
    }
}

#[tokio::test]
async fn the_servers_own_pictures_and_emoji_are_shown_from_here() {
    let world = world("pointed-server", false).await;
    let here = format!("/guilds/{}", world.guild);
    let change = json!({"icon": PICTURE, "banner": PICTURE});
    let server = world.ok("PATCH", &here, change).await;
    let hash = |of: &str| server[of].as_str().unwrap().to_owned();
    let (icon, banner) = (hash("icon"), hash("banner"));
    let shelf = format!("{here}/emojis");
    let emoji = world.ok("POST", &shelf, still("teahouse")).await;
    let emoji = emoji["id"].as_str().unwrap();
    let guild = &world.guild;
    let pictures = [
        format!("{CDN}/icons/{guild}/{icon}.webp?size=64"),
        format!("{CDN}/banners/{guild}/{banner}.png"),
        format!("{CDN}/emojis/{emoji}.webp"),
        format!("{CDN}/icons/1/{icon}.png"),
    ];
    let embeds = pictures.map(|url| json!({"title": "t", "image": {"url": url}}));
    world.say(json!({"embeds": embeds})).await;
    let embeds = shown(&world).await;
    let tokens: Vec<_> = (0..4)
        .map(|at| embeds[at]["image_token"].as_str())
        .collect();
    assert_eq!(tokens[3], None, "another server's number");
    for token in &tokens[..3] {
        let token = token.unwrap_or_else(|| panic!("{embeds}"));
        assert_eq!(load(&world, token).await, (200, PNG.to_vec()));
    }
    let gone = format!("{shelf}/{emoji}");
    world.call("DELETE", &gone, Value::Null).await;
    assert_eq!(load(&world, tokens[2].unwrap()).await.0, 404, "removed");
}
