// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module's web app (decision 0149): the channel's list and the session that opens it.

use slimm_server::store::{
    DockProvenance, InstallModuleRequest, ModulePlatform, ModuleRuntimeLimits, WebPage,
};

use crate::response_contract::world::Contract;
use crate::support::wasm_fixtures::{canned_ok_wasm, sha256_hex};

const MODULE: &str = "web-arena";
const PAGE: &[u8] = b"<!doctype html><title>arena</title>";

async fn install_web_app(c: &Contract) {
    let wasm = canned_ok_wasm("hello");
    let host = ["web.app".to_owned()];
    let platform = ModulePlatform {
        addon_api: 8,
        ..ModulePlatform::default()
    };
    let store = &c.state.store;
    store
        .install_module_from_dock(
            InstallModuleRequest {
                id: MODULE,
                name: "Arena",
                version: "0.1.0",
                artifact_sha256: &sha256_hex(&wasm),
                approved_capabilities: &host,
                runtime_limits: &ModuleRuntimeLimits::default(),
                permissions: &[],
                extension_points: &[],
            },
            &wasm,
            &DockProvenance {
                manifest_json: None,
                host_capabilities: &host,
                source_repo: None,
                network_hosts: &[],
                local_network_approved: false,
                schedules: &[],
                platform: &platform,
                web_page: Some(WebPage {
                    title: "Arena",
                    permission: None,
                    max_players: 8,
                    shared_data: true,
                    sha256: &sha256_hex(PAGE),
                    bytes: PAGE,
                }),
            },
        )
        .await
        .unwrap();
    store.set_module_enabled(MODULE, true).await.unwrap();
}

pub(super) async fn web_app_calls(c: &mut Contract, root: &str, channel: &str) {
    install_web_app(c).await;
    c.get(
        "listWebApps",
        &format!("/channels/{channel}/web-apps"),
        root,
    )
    .await;
    c.bare(
        "openWebAppSession",
        "POST",
        &format!("/channels/{channel}/web-apps/{MODULE}/sessions"),
        root,
    )
    .await;
}
