// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a setting is when nobody sets it.

use std::net::{IpAddr, Ipv4Addr};
use std::num::NonZeroU32;

use super::OFFICIAL_ADDONS_REPO;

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
