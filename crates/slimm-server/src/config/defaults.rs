// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a setting is when nobody sets it.

use std::net::{IpAddr, Ipv4Addr};
use std::num::NonZeroU32;

use super::deserialize::{on, slack_max_bytes};
use super::{Config, EncryptedCalls, OFFICIAL_ADDONS_REPO, PreUpdateCopy};

pub(super) fn default_pre_update_keep_days() -> NonZeroU32 {
    NonZeroU32::new(14).expect("not zero")
}

pub(super) fn default_log_keep_days() -> u32 {
    14
}

pub(super) fn default_log_max_bytes() -> u64 {
    256 * 1024 * 1024
}

pub(super) fn default_alert_min_disk_free_mb() -> u64 {
    crate::admin_alerts::watch::DEFAULT_MIN_DISK_FREE_MB
}

pub(super) fn default_port() -> u16 {
    8080
}

pub(super) fn default_bind_address() -> IpAddr {
    IpAddr::V4(Ipv4Addr::UNSPECIFIED)
}

pub(super) fn default_database_path() -> String {
    "data/slimm.db".to_owned()
}

pub(super) fn default_hash_concurrency() -> usize {
    4
}

pub(super) fn default_blob_sweep_bytes_per_sec() -> u64 {
    16 * 1024 * 1024
}

pub(super) fn default_attachments_dir() -> String {
    "data/media".to_owned()
}

/// 1 GiB, forty times Discord's free 25 MiB. Safe as a default because a
/// self-hosted operator owns the disk, can bound total use with
/// `SLIMM_MAX_TOTAL_ATTACHMENT_BYTES`, and can lower this per instance. The
/// upload path streams the body to disk while hashing it (see
/// `http::attachments::upload`), so a ceiling this high costs a bounded amount
/// of memory per upload rather than one that scales with the file's size.
pub(super) fn default_attachment_max_bytes() -> u64 {
    1024 * 1024 * 1024
}

pub(super) fn default_addons_repo() -> String {
    OFFICIAL_ADDONS_REPO.to_owned()
}

impl Default for Config {
    fn default() -> Self {
        Self {
            port: default_port(),
            bind_address: default_bind_address(),
            database_path: default_database_path(),
            data_key: None,
            data_key_file: None,
            data_key_fd: None,
            database_sealing: false,
            hash_concurrency: default_hash_concurrency(),
            push_relay_url: None,
            push_relay_key: None,
            livekit_url: None,
            livekit_api_key: None,
            livekit_api_secret: None,
            livekit_service_url: None,
            attachments_dir: default_attachments_dir(),
            modules_dir: None,
            attachment_max_bytes: default_attachment_max_bytes(),
            max_total_attachment_bytes: None,
            min_free_disk_bytes: None,
            blob_sealing: false,
            blob_sweep_bytes_per_sec: default_blob_sweep_bytes_per_sec(),
            gif_provider: None,
            gif_api_key: None,
            link_previews: false,
            cors_allowed_origins: None,
            trust_proxy_hops: 0,
            trusted_proxies: None,
            addons_repo: default_addons_repo(),
            dev_module_dir: None,
            code_runner_url: None,
            connector_supervisor_socket: None,
            supervisor_secret: None,
            connector_api_url: None,
            call_people_max: None,
            listener_url: None,
            listener_secret: None,
            listener_livekit_url: None,
            voice_bridge_url: None,
            voice_bridge_secret: None,
            voice_bridge_livekit_url: None,
            video_transcoder_url: None,
            video_transcoder_secret: None,
            discord_client_id: None,
            discord_client_secret: None,
            discord_redirect_uri: None,
            link_portal: None,
            public_address: None,
            discord_api: on(),
            space_list: false,
            slack_import: on(),
            slack_import_max_bytes: slack_max_bytes(),
            slack_files_url: None,
            slack_client_id: None,
            slack_client_secret: None,
            slack_redirect_uri: None,
            slack_url: None,
            discord_api_url: None,
            smtp: super::SmtpSettings::default(),
            discord_cdn_url: None,
            move_gate_url: None,
            move_gate_key: None,
            discord_link_url: None,
            host_line_url: None,
            host_reset_url: None,
            control_socket: None,
            control_fd: None,
            listen_fd: None,
            space_run: None,
            migrate: None,
            check: None,
            steam_api_key: None,
            steam_redirect_uri: None,
            backup_status_dir: None,
            claim_token: None,
            move_pack: None,
            managed: false,
            read_only: false,
            space_name: None,
            pre_update_copy: PreUpdateCopy::default(),
            encrypted_calls: EncryptedCalls::default(),
            pre_update_keep_days: default_pre_update_keep_days(),
            alert_min_disk_free_mb: default_alert_min_disk_free_mb(),
            log_dir: None,
            log_keep_days: default_log_keep_days(),
            log_max_bytes: default_log_max_bytes(),
        }
    }
}
