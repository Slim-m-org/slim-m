// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `Debug` for [`Config`] and [`ListenerSettings`] that says whether a secret is set and never
//! what it is. Both destructure every field, so a new one cannot be left out unnoticed.

use std::fmt;

use super::{Config, ListenerSettings};

struct Redacted<'a>(&'a Option<String>);

impl fmt::Debug for Redacted<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(if self.0.is_some() {
            "Some([redacted])"
        } else {
            "None"
        })
    }
}

impl fmt::Debug for Config {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let Config {
            port,
            bind_address,
            database_path,
            data_key,
            data_key_file,
            data_key_fd,
            database_sealing,
            hash_concurrency,
            push_relay_url,
            push_relay_key,
            livekit_url,
            livekit_api_key,
            livekit_api_secret,
            livekit_service_url,
            encrypted_calls,
            attachments_dir,
            modules_dir,
            attachment_max_bytes,
            max_total_attachment_bytes,
            min_free_disk_bytes,
            blob_sealing,
            blob_sweep_bytes_per_sec,
            gif_provider,
            gif_api_key,
            link_previews,
            cors_allowed_origins,
            trust_proxy_hops,
            trusted_proxies,
            addons_repo,
            dev_module_dir,
            code_runner_url,
            connector_supervisor_socket,
            supervisor_secret,
            connector_api_url,
            call_people_max,
            listener_url,
            listener_secret,
            listener_livekit_url,
            voice_bridge_url,
            voice_bridge_secret,
            voice_bridge_livekit_url,
            video_transcoder_url,
            video_transcoder_secret,
            discord_client_id,
            discord_client_secret,
            discord_redirect_uri,
            link_portal,
            public_address,
            discord_api,
            discord_api_url,
            discord_cdn_url,
            smtp,
            move_gate_url,
            move_gate_key,
            discord_link_url,
            host_line_url,
            host_reset_url,
            control_socket,
            control_fd,
            listen_fd,
            space_run,
            migrate,
            check,
            space_list,
            slack_import,
            slack_import_max_bytes,
            slack_files_url,
            slack_client_id,
            slack_client_secret,
            slack_redirect_uri,
            slack_url,
            steam_api_key,
            steam_redirect_uri,
            backup_status_dir,
            claim_token,
            move_pack,
            pre_update_copy,
            pre_update_keep_days,
            managed,
            read_only,
            space_name,
            alert_min_disk_free_mb,
            log_dir,
            log_keep_days,
            log_max_bytes,
        } = self;
        f.debug_struct("Config")
            .field("port", port)
            .field("bind_address", bind_address)
            .field("database_path", database_path)
            .field("data_key", &Redacted(data_key))
            .field("data_key_file", data_key_file)
            .field("data_key_fd", data_key_fd)
            .field("database_sealing", database_sealing)
            .field("hash_concurrency", hash_concurrency)
            .field("push_relay_url", push_relay_url)
            .field("push_relay_key", &Redacted(push_relay_key))
            .field("livekit_url", livekit_url)
            .field("livekit_api_key", &Redacted(livekit_api_key))
            .field("livekit_api_secret", &Redacted(livekit_api_secret))
            .field("livekit_service_url", livekit_service_url)
            .field("encrypted_calls", encrypted_calls)
            .field("attachments_dir", attachments_dir)
            .field("modules_dir", modules_dir)
            .field("attachment_max_bytes", attachment_max_bytes)
            .field("max_total_attachment_bytes", max_total_attachment_bytes)
            .field("min_free_disk_bytes", min_free_disk_bytes)
            .field("blob_sealing", blob_sealing)
            .field("blob_sweep_bytes_per_sec", blob_sweep_bytes_per_sec)
            .field("gif_provider", gif_provider)
            .field("gif_api_key", &Redacted(gif_api_key))
            .field("link_previews", link_previews)
            .field("cors_allowed_origins", cors_allowed_origins)
            .field("trust_proxy_hops", trust_proxy_hops)
            .field("trusted_proxies", trusted_proxies)
            .field("addons_repo", addons_repo)
            .field("dev_module_dir", dev_module_dir)
            .field("code_runner_url", code_runner_url)
            .field("connector_supervisor_socket", connector_supervisor_socket)
            .field("supervisor_secret", &Redacted(supervisor_secret))
            .field("connector_api_url", connector_api_url)
            .field("call_people_max", call_people_max)
            .field("listener_url", listener_url)
            .field("listener_secret", &Redacted(listener_secret))
            .field("listener_livekit_url", listener_livekit_url)
            .field("voice_bridge_url", voice_bridge_url)
            .field("voice_bridge_secret", &Redacted(voice_bridge_secret))
            .field("voice_bridge_livekit_url", voice_bridge_livekit_url)
            .field("video_transcoder_url", video_transcoder_url)
            .field(
                "video_transcoder_secret",
                &Redacted(video_transcoder_secret),
            )
            .field("discord_client_id", discord_client_id)
            .field("discord_client_secret", &Redacted(discord_client_secret))
            .field("discord_redirect_uri", discord_redirect_uri)
            .field("link_portal", link_portal)
            .field("public_address", public_address)
            .field("discord_api", discord_api)
            .field("discord_api_url", discord_api_url)
            .field("discord_cdn_url", discord_cdn_url)
            .field("smtp", smtp)
            .field("move_gate_url", move_gate_url)
            .field("move_gate_key", &Redacted(move_gate_key))
            .field("discord_link_url", discord_link_url)
            .field("host_line_url", host_line_url)
            .field("host_reset_url", host_reset_url)
            .field("control_socket", control_socket)
            .field("control_fd", control_fd)
            .field("listen_fd", listen_fd)
            .field("space_run", space_run)
            .field("migrate", migrate)
            .field("check", check)
            .field("space_list", space_list)
            .field("slack_import", slack_import)
            .field("slack_import_max_bytes", slack_import_max_bytes)
            .field("slack_files_url", slack_files_url)
            .field("slack_client_id", slack_client_id)
            .field("slack_client_secret", &Redacted(slack_client_secret))
            .field("slack_redirect_uri", slack_redirect_uri)
            .field("slack_url", slack_url)
            .field("steam_api_key", &Redacted(steam_api_key))
            .field("steam_redirect_uri", steam_redirect_uri)
            .field("backup_status_dir", backup_status_dir)
            .field("claim_token", &Redacted(claim_token))
            .field("move_pack", &Redacted(move_pack))
            .field("pre_update_copy", pre_update_copy)
            .field("pre_update_keep_days", pre_update_keep_days)
            .field("managed", managed)
            .field("read_only", read_only)
            .field("space_name", space_name)
            .field("alert_min_disk_free_mb", alert_min_disk_free_mb)
            .field("log_dir", log_dir)
            .field("log_keep_days", log_keep_days)
            .field("log_max_bytes", log_max_bytes)
            .finish()
    }
}

impl fmt::Debug for ListenerSettings {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let ListenerSettings {
            url,
            secret: _,
            livekit_url,
        } = self;
        f.debug_struct("ListenerSettings")
            .field("url", url)
            .field("secret", &"[redacted]")
            .field("livekit_url", livekit_url)
            .finish()
    }
}
