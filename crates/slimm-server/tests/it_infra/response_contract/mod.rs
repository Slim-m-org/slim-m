// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Gates the bodies the server really sends against the bodies
//! schema/openapi.yaml promises.
//!
//! `tests/it_infra/openapi_contract.rs` already pins the route surface, but only the
//! method and path of it. Everything inside a response - which fields exist,
//! their types, their nullability, the status code and content type they
//! arrive under - was checked by review alone, on three sides that are all
//! written by hand: the Rust DTO, this schema, and the Dart model in
//! `client/packages/api`. This test removes the schema-to-server half of that
//! gap by driving every documented operation for real and validating the
//! answer against the document.
//!
//! Both directions of drift fail, and deliberately so:
//!
//! - The schema promising a field the server does not send is caught by
//!   `required` in the validator. A client written from the schema would have
//!   read that field.
//! - The server sending a field the schema does not document is caught by the
//!   second pass in `openapi.rs`. The additive-only policy this project holds
//!   is about how the *schema* may evolve between versions so old clients keep
//!   working; it is not a licence for the server to emit fields no client can
//!   know exist, which is precisely how a hand-written Dart model ends up
//!   missing one.
//!
//! Coverage is enumerated, never assumed. Every operationId in the schema must
//! either be exercised below or appear in `UNCOVERED` with a reason, and an
//! entry in `UNCOVERED` that is stale (unknown, or actually covered) fails
//! too. Silence is the one outcome this test must never produce, because a
//! contract test that quietly skips an endpoint reads as assurance while
//! giving none.
//!
//! Refusals are checked too, by `script/refusals.rs`. Until it existed this
//! test returned before the schema was consulted on any non-2xx, so the whole
//! documented error surface - 401 on 158 operations, 403 on 103, 400 on 87,
//! 404 on 50, 409 on 23 - was validated by nothing, and a handler whose error
//! body had drifted from `Error` passed every gate here. One representative
//! case per status rather than one per operation: `Error` is the same object
//! on every route, so the shape is what is bought. The status-to-condition
//! mapping per operation is not, and is not claimed.
//!
//! A refusal deliberately does not count toward `covered`; see
//! `Contract::refuses` for why counting it would let a happy path lapse.

mod fake_supervisor;
mod openapi;
mod script;
mod verdict;
mod world;

use std::collections::BTreeSet;

use world::Contract;

/// Operations this test cannot drive, each with the reason. Anything not on
/// this list must be called.
const WITH_A_HOST: &str = "exists only on a server with a host; tests/it_accounts/host_line.rs \
    and host_owner_reset.rs drive it against a made-up one.";

const UNCOVERED: &[(&str, &str)] = &[
    ("getHost", WITH_A_HOST),
    ("openHostPage", WITH_A_HOST),
    ("startHostTrip", WITH_A_HOST),
    ("chooseHostServer", WITH_A_HOST),
    ("letHostServerGo", WITH_A_HOST),
    ("askDiscordOwner", WITH_A_HOST),
    ("endDiscordOwnerAsk", WITH_A_HOST),
    ("startHostCopy", WITH_A_HOST),
    ("answerHostPerson", WITH_A_HOST),
    ("removeHostWayBack", WITH_A_HOST),
    ("lookHostAgain", WITH_A_HOST),
    ("answerHostReset", WITH_A_HOST),
    ("resetHostedOwner", WITH_A_HOST),
    ("endHostedSecondStep", WITH_A_HOST),
    (
        "pauseSmallerFiles",
        "needs a pass that is still at work, which one over this space's few files may not be; \
         tests/it_chat/attachments/smaller_files.rs pauses one, and the answer is getSmallerFiles's.",
    ),
    (
        "showHostedMove",
        "exists only on a server with a host, and copies a whole Discord server; \
         tests/it_spaces/discord_import/hosted.rs drives it against a made-up one.",
    ),
    (
        "startHostedMove",
        "exists only on a server with a host, and copies a whole Discord server; \
         tests/it_spaces/discord_import/hosted.rs drives it against a made-up one.",
    ),
    (
        "cancelHostedMove",
        "exists only on a server with a host, and copies a whole Discord server; \
         tests/it_spaces/discord_import/hosted.rs drives it against a made-up one.",
    ),
    (
        "pauseHostedMove",
        "exists only on a server with a host, and copies a whole Discord server; \
         tests/it_spaces/discord_import/hosted.rs drives it against a made-up one.",
    ),
    (
        "inviteAfterHostedMove",
        "exists only on a server with a host, and copies a whole Discord server; \
         tests/it_spaces/discord_import/hosted.rs drives it against a made-up one.",
    ),
    (
        "followHostedSync",
        "exists only on a server with a host, and says how its sync with Discord stands; \
         tests/it_spaces/discord_link/hosted.rs drives it against a made-up one.",
    ),
    (
        "confirmDataKeyExport",
        "needs the checksum of the running server's own data key, which this script's store does not expose; \
         tests/it_spaces/data_key_confirm.rs covers its 200 and 400.",
    ),
    (
        "answerConnectorRun",
        "needs a member's run waiting on the connector's live socket; only its 404 can be \
         driven here. tests/it_modules/connectors/runs.rs covers its 204, 400, 403, 404 and 413.",
    ),
    (
        "announceSpaceToBot",
        "needs a bot connected the way Discord's are, and this script opens no such socket. \
         tests/it_discord/announce.rs covers its 204, 403, 404, 409 and 429.",
    ),
    (
        "runSpaceUplinkTest",
        "uploads 40 MB to an external speed endpoint; tests/it_voice/uplink_test.rs covers it against a local one",
    ),
    (
        "requestVoiceCallAudio",
        "needs a connected listener, an armed module and a member on the call; \
         tests/it_voice/call_audio.rs drives every outcome of it against a fake listener.",
    ),
    (
        "requestVoiceTranscript",
        "needs a connected listener and the on_request mode; tests/it_voice/call_transcripts.rs \
         drives it against a fake listener.",
    ),
    (
        "stopVoiceCallAudio",
        "needs a running session, which needs a connected listener; it can only answer \
         404 here. tests/it_voice/call_audio.rs covers its 204.",
    ),
    (
        "answerVoiceCallAudio",
        "needs an open ask, which needs a connected listener; tests/it_voice/call_audio.rs \
         drives every outcome of it.",
    ),
    (
        "getDockModuleCallAudioChannels",
        "needs a module with call audio approved; tests/it_voice/call_audio.rs reads it back.",
    ),
    (
        "setDockModuleCallAudioChannels",
        "needs a module with call audio approved; tests/it_voice/call_audio.rs covers its \
         200, 400 and 403.",
    ),
    (
        "putDockModuleHook",
        "the fixture's module declares no hooks, so it can only answer 404 here. Its 204 and \
         the order it sets are covered by tests/it_modules/module_hooks.rs.",
    ),
    (
        "startDiscordLink",
        "needs a configured Discord application, which this fixture's router has \
         none of, so it can only answer 501 here. Its 200 and 501 are covered by \
         tests/it_accounts/discord_link.rs against a local fake of Discord.",
    ),
    (
        "discordLinkCallback",
        "answers HTML to a browser, not JSON, and needs a state minted by \
         startDiscordLink plus a fake Discord to trade the code with, and it \
         links nothing itself; tests/it_accounts/discord_link.rs drives every outcome of it.",
    ),
    (
        "startSlackLink",
        "needs a configured Slack app, which this fixture's router has none of, so it can only \
         answer 501 here; tests/it_accounts/slack_link.rs covers both against a made-up Slack.",
    ),
    (
        "portalLinkCallback",
        "answers HTML to a browser, not JSON, and needs a proof signed by a portal; \
         tests/it_accounts/portal_link.rs drives it against the real portal.",
    ),
    (
        "portalLinkCancelled",
        "answers HTML to a browser, not JSON, and needs a state minted by startDiscordLink; \
         tests/it_accounts/portal_link.rs drives it.",
    ),
    (
        "slackLinkCallback",
        "answers HTML to a browser, not JSON, and needs a state minted by startSlackLink; \
         tests/it_accounts/slack_link.rs drives every outcome of it.",
    ),
    (
        "startSteamLink",
        "needs a configured Steam key and redirect, which this fixture's router has \
         none of, so it can only answer 501 here. Its outcomes are covered by \
         tests/it_accounts/steam_link.rs.",
    ),
    (
        "steamLinkCallback",
        "answers HTML to a browser, not JSON, and needs a state minted by \
         startSteamLink plus Steam's OpenID check; tests/it_accounts/steam_link.rs drives it \
         against a local fake of Steam.",
    ),
    (
        "getLinkedDiscordAvatar",
        "answers image bytes, not JSON, and only after a Discord link stored \
         one; tests/it_accounts/discord_link_avatar.rs drives the 200 and the 404.",
    ),
    (
        "spaceFrontPage",
        "answers HTML or image bytes, not JSON; tests/it_accounts/front_page.rs drives it.",
    ),
    (
        "inviteLandingPage",
        "answers HTML to a browser, not JSON; tests/it_accounts/invite_page.rs drives both outcomes.",
    ),
    (
        "getClientDownload",
        "answers a bodiless redirect whose 404 alone is JSON; tests/it_accounts/get_app.rs drives both.",
    ),
    (
        "setVoiceDeafened",
        "its 204 needs a reachable LiveKit room service, which this harness has none \
         of, and the 204 has no body to check. tests/it_voice/voice_deafened.rs drives the \
         success, the permission gate and the unconfigured 501.",
    ),
    (
        "setHandRaised",
        "its 204 needs a reachable LiveKit room service, which this harness has none \
         of, and its 204 has no body to check; tests/it_voice/raised_hands.rs drives it \
         against a fake room service.",
    ),
    (
        "lowerHand",
        "its 204 needs a reachable LiveKit room service, which this harness has none \
         of, and its 204 has no body to check; tests/it_voice/raised_hands.rs drives it \
         against a fake room service.",
    ),
    (
        "lowerAllHands",
        "its 204 needs a reachable LiveKit room service, which this harness has none \
         of, and its 204 has no body to check; tests/it_voice/raised_hands.rs drives it \
         against a fake room service.",
    ),
    (
        "playSoundboardClip",
        "its 204 needs a reachable LiveKit room service to list who is in the call, which this \
         harness has none of, and has no body to check; tests/it_voice/soundboard.rs drives \
         it against a fake room service.",
    ),
    (
        "speakTts",
        "its 202 needs a reachable LiveKit room service to see the caller in the call, which \
         this harness has none of; tests/it_voice/tts.rs drives every outcome of it against a \
         fake room service and a fake speaker.",
    ),
    (
        "placeScreenStamp",
        "its 204 needs a reachable LiveKit room service to see both people in the call and the \
         target sharing, which this harness has none of, and has no body to check; \
         tests/it_voice/screen_stamps drives every outcome of it against a fake room service.",
    ),
    (
        "kickVoiceParticipant",
        "the only path to its 204 goes through a reachable LiveKit room service, \
         which this harness has none of. Nothing is lost by not driving it: the \
         success response is 204 with no body, so there is no shape to check. Its \
         permission gate is covered in tests/it_voice/voice.rs.",
    ),
    (
        "moveVoiceParticipant",
        "its 204 needs a reachable LiveKit room service, which this harness has none \
         of, and has no body to check; tests/it_voice/voice_move.rs drives it against a fake \
         room service.",
    ),
    (
        "listVoiceRosters",
        "needs a reachable LiveKit room service, as listVoiceRoster does; its shape and \
         permission rules are covered by tests/it_voice/voice_rosters.rs",
    ),
    (
        "listVoiceRoster",
        "its 200 also goes through a reachable LiveKit room service, which this \
         harness has none of; the fixture's SFU url is undialable by design (see \
         world.rs). Its shape, the room-not-found-is-empty case, and the \
         appear-offline filter are covered by tests/it_voice/voice_roster.rs against a real \
         mock room service; its permission gate is covered there too.",
    ),
    (
        "connectWebSocket",
        "an upgrade, not a request/response: the only statuses it documents are 101 and \
     503 and neither carries a body. The frames that flow afterwards are exercised by \
     tests/it_realtime/ws.rs against a real socket.",
    ),
    (
        "connectWebAppSocket",
        "an upgrade, not a request/response: it documents only 101, 429 and 503, none with a body. The \
         frames are exercised by tests/it_modules/web_app_socket.rs against a real socket.",
    ),
    (
        "getWebAppPage",
        "answers the module's own HTML rather than JSON, so there is no schema body to check; its \
         headers, policy and refusals are covered by tests/it_modules/web_apps.rs.",
    ),
    (
        "getMetrics",
        "its 200 does a real network round trip probing the configured SFU's reachability, \
         same as listVoiceRoster and kickVoiceParticipant above, against this fixture's \
         deliberately undialable wss://sfu.invalid; driving it here would add a real DNS \
         lookup to a test that must not touch the network. The exposition format, every \
         series, the gating, and both reachable/unreachable SFU cases are covered by \
         tests/it_infra/metrics.rs, which stands up a real (and a deliberately closed) HTTP \
         listener instead.",
    ),
    (
        "getServerLogs",
        "streams plain text, not JSON; tests/it_infra/space_logging.rs drives the text, the gate, the audit row, the 501 and the 429.",
    ),
    (
        "diagnosticsDownload",
        "answers raw filler bytes, not JSON; tests/it_infra/diagnostics.rs drives the size, the cap and the 400.",
    ),
    (
        "diagnosticsUpload",
        "takes a raw byte body this script's JSON helpers cannot send; tests/it_infra/diagnostics.rs \
         drives the 200, the 413 and the rate limit.",
    ),
    (
        "receiveLiveKitWebhook",
        "authenticated by a signed JWT this fixture's script has no LiveKit key pair to \
         mint, never a session - see docs/decisions/0032-voice-participant-webhooks.md. \
         Its 204/403/501 shapes, the real signature verification, and the fan-out it \
         triggers are covered end to end by tests/it_realtime/live_voice_participant_events.rs and \
         tests/it_realtime/live_voice_screen_share_events.rs against the real handler.",
    ),
];

#[tokio::test]
async fn responses_match_the_schema() {
    let mut contract = Contract::new().await;
    script::run(&mut contract).await;

    let documented = contract.operation_ids();
    let exempt: BTreeSet<String> = UNCOVERED.iter().map(|(id, _)| (*id).to_owned()).collect();
    let mut problems: Vec<String> = contract.problems().to_vec();

    for (id, reason) in UNCOVERED {
        assert!(
            documented.contains(*id),
            "UNCOVERED lists `{id}` ({reason}), which schema/openapi.yaml does not document; \
             delete the entry"
        );
        assert!(
            !contract.covered().contains(*id),
            "UNCOVERED lists `{id}` as impossible to drive, but the script drives it; \
             delete the entry"
        );
    }

    for id in documented.difference(contract.covered()) {
        if exempt.contains(id) {
            continue;
        }
        problems.push(format!(
            "{id} is documented in schema/openapi.yaml but nothing in \
             tests/it_infra/response_contract/script.rs calls it, so no response of its has ever \
             been checked. Add a case, or add it to UNCOVERED with a reason."
        ));
    }

    problems.sort();
    problems.dedup();
    assert!(
        problems.is_empty(),
        "\n{} response(s) do not match schema/openapi.yaml:\n\n{}\n",
        problems.len(),
        problems.join("\n")
    );
}
