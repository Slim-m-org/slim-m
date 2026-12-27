// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Runtime configuration, loaded from `SLIMM_`-prefixed environment variables.
//!
//! Flat environment-variable config keeps the self-host operational surface
//! minimal: a single Docker Compose deployment sets a handful of variables and
//! nothing more.

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::num::NonZeroU32;

use serde::Deserialize;

#[derive(Clone, Deserialize)]
pub struct Config {
    /// TCP port the HTTP and WebSocket surface binds to.
    #[serde(default = "default_port")]
    pub port: u16,

    /// Address the HTTP and WebSocket surface binds to; every interface unless narrowed.
    #[serde(default = "default_bind_address")]
    pub bind_address: IpAddr,

    /// Filesystem path to the embedded SQLite database file.
    #[serde(default = "default_database_path")]
    pub database_path: String,

    /// Base64 of the 32-byte key that seals stored two-factor secrets. Blank reads as unset, and
    /// the key then lives in a file beside the database; see docs/OPERATING.md.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub data_key: Option<String>,

    /// Path of a file holding that key, for Docker secrets under `/run/secrets`. Blank reads as
    /// unset; a path that is set but cannot be read stops the start.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub data_key_file: Option<String>,

    /// How many Argon2id password hashes may run at once. Each costs ~19 MiB, so
    /// this caps the transient memory a burst of logins can claim; requests over
    /// the limit wait on the semaphore rather than piling that memory up.
    #[serde(default = "default_hash_concurrency")]
    pub hash_concurrency: usize,

    /// Base URL of the push relay (for example `https://relay.example.com`);
    /// `/v1/send` is appended when calling it. Blank reads as unset.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub push_relay_url: Option<String>,
    /// Bearer key this deployment authenticates to the relay with. Blank reads as unset, and then
    /// the server gets one from the relay by itself; see [`crate::push::registration`].
    ///
    /// Without a relay URL push is off, which is a supported first-class configuration for a
    /// LAN-only or NAT-unreachable self-host, not an error.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub push_relay_key: Option<String>,

    /// The LiveKit SFU clients connect to, for example
    /// `wss://livekit.example.com`. Handed to the client alongside a token,
    /// so it is the address reachable from outside, not the compose-internal
    /// one.
    pub livekit_url: Option<String>,
    /// API key the SFU knows this deployment by.
    pub livekit_api_key: Option<String>,
    /// The matching secret, which room tokens are signed with.
    ///
    /// All three LiveKit settings are optional together, and a deployment
    /// without them simply has no voice: the same first-class two-state shape
    /// as push above, because a text-only self-host is a supported way to run
    /// this and should not need to stand up an SFU to start.
    pub livekit_api_secret: Option<String>,
    /// Where this server reaches the SFU's room service, when that differs from
    /// [`Self::livekit_url`]: the compose-internal address skips the public
    /// proxy hop on every roster and kick call.
    pub livekit_service_url: Option<String>,

    /// Directory attachment and avatar bytes are stored under, beside the
    /// database rather than in it. A sibling of the database's own default
    /// (`data/slimm.db`), so a local `cargo run` gets both without any
    /// configuration, and the container image overrides both to absolute
    /// paths under the same mounted volume (see `docker/server.Dockerfile`).
    #[serde(default = "default_attachments_dir")]
    pub attachments_dir: String,

    /// Directory holding one data file per installed module; `None` means a
    /// `modules` directory beside the database file.
    #[serde(default)]
    pub modules_dir: Option<String>,

    /// Largest attachment a single upload may store, in bytes.
    #[serde(default = "default_attachment_max_bytes")]
    pub attachment_max_bytes: u64,

    /// Most bytes the deployment will hold in stored attachments and custom
    /// emoji together, or `None` for no ceiling. Open resumable upload sessions
    /// count at their declared size until they finish, are discarded or expire.
    ///
    /// `None` is the default because the right number is the operator's disk,
    /// not ours, and a guess would either refuse a legitimate upload on a large
    /// volume or do nothing on a small one. The shipped compose stack sets a
    /// concrete value, the same way it does for `SLIMM_TRUST_PROXY_HOPS`, so a
    /// self-host that follows the guide gets one without having to know it
    /// exists.
    ///
    /// Avatars are deliberately outside it. They live in their own directory,
    /// one file per account overwritten in place, so their total is bounded by
    /// the member count times `AVATAR_MAX_BYTES` and no upload can grow it -
    /// and they are not rows in `attachments`, so the sum this is checked
    /// against cannot see them anyway. Counting them would need a second
    /// mechanism to bound something that is already bounded.
    #[serde(default, deserialize_with = "empty_as_none")]
    pub max_total_attachment_bytes: Option<u64>,

    /// Free space uploads must leave on the media volume; past it they are a 507.
    /// Unset is the larger of 2 GiB and 2% of the volume, and 0 turns the floor off.
    #[serde(default, deserialize_with = "empty_as_none")]
    pub min_free_disk_bytes: Option<u64>,

    /// Whether blobs under the media root are sealed at rest (`slim-m blob v1`). Off by default
    /// until the measurements in the sealed-transport plan pass; sealing also waits for the data
    /// key to be recoverable. Set `SLIMM_BLOB_SEALING=true` to turn it on.
    #[serde(default)]
    pub blob_sealing: bool,

    /// How many plaintext bytes a second the sweep that seals existing blobs may read, so it
    /// never competes with members for the disk. `0` lifts the limit.
    #[serde(default = "default_blob_sweep_bytes_per_sec")]
    pub blob_sweep_bytes_per_sec: u64,

    /// Which third-party GIF search provider this deployment proxies to:
    /// `tenor` or `klipy`, case-insensitively. Unset or empty means no GIF
    /// search at all - empty is read the same as unset because Compose's
    /// `${VAR:-}` interpolation hands the container an empty string rather
    /// than omitting the variable, the same reason `cors_allowed_origins`
    /// treats the two alike - and unrecognized text is a startup error
    /// rather than a silent fallback, the same treatment an unsafe relay
    /// URL scheme gets.
    ///
    /// Both this and `gif_api_key` must be set together, the same two-state
    /// shape push and LiveKit above already use: a self-host with no key for
    /// either provider simply has no GIF search, a fully supported
    /// deployment. The proxy exists so a client's search and every thumbnail
    /// it renders reach the provider through this server rather than
    /// directly, keeping members' own IP addresses away from Tenor or Klipy;
    /// see [`crate::http::gifs`].
    pub gif_provider: Option<String>,
    /// The operator's API key for whichever provider `gif_provider` names.
    pub gif_api_key: Option<String>,

    /// Whether the server unfurls pasted links into preview cards. Off by
    /// default because it makes the server issue outbound requests to
    /// arbitrary, member-supplied URLs; every such fetch runs behind the
    /// SSRF guard described in decision 0019. Set `SLIMM_LINK_PREVIEWS=true`
    /// to turn it on.
    #[serde(default)]
    pub link_previews: bool,

    /// Browser origins allowed to call this deployment cross-origin, comma
    /// separated, for example `https://app.example.com,http://localhost:8099`.
    ///
    /// Unset or empty means no CORS layer at all, and a browser on any other
    /// origin is refused. Native clients send no `Origin` and are unaffected,
    /// so only a web build of the client needs this; see [`crate::cors`] for
    /// why that default is the safe one.
    pub cors_allowed_origins: Option<String>,

    /// How many reverse proxies in front of this server may be believed about
    /// who an unauthenticated caller is, for rate limiting.
    ///
    /// Zero, the default, believes none of them and keys on the TCP peer, which
    /// is the only safe answer for a directly-exposed server: `X-Forwarded-For`
    /// is unsigned and anyone may send one.
    ///
    /// Set it to the number of proxies you actually run - 1 behind the Caddy in
    /// `deploy/` - and the address that many places from the right of that
    /// header is used instead. Counting from the right is what makes it safe;
    /// see `http::extract::limit_key`.
    ///
    /// Getting it wrong is not equally bad in both directions. Too low keys
    /// every unauthenticated caller together, so one of them can hold a bucket
    /// empty for everybody. Too high reads an address the client chose, so each
    /// caller can mint unlimited buckets. Neither is silent in the logs, but
    /// only the second is a bypass, which is why the default is zero.
    #[serde(default)]
    pub trust_proxy_hops: usize,

    /// The TCP peers whose `X-Forwarded-For` is believed at all (`SLIMM_TRUSTED_PROXIES`):
    /// IPs or CIDRs, `!` to exclude one; unset means loopback and the private ranges.
    #[serde(default)]
    pub trusted_proxies: Option<String>,

    /// The `owner/repo` the Dock's marketplace browses and installs from
    /// (see docs/decisions/0021-modules-and-the-dock.md). The Dock always
    /// reaches it at `https://raw.githubusercontent.com/<repo>/main/`; only
    /// the repo slug is configurable, never the host, so the marketplace
    /// fetch stays inside the same fixed allowlist regardless of what an
    /// operator sets here. See [`Config::addons_repos`] for the one slug the
    /// Dock may fall back to.
    #[serde(default = "default_addons_repo")]
    pub addons_repo: String,

    /// A directory laid out like a module registry (`index.json`,
    /// `modules/<id>/...`) the Dock offers as an extra, unverified source named
    /// `dev`, so a module author can install a build without publishing it.
    /// Unset is the default and keeps the source, and its routes, absent. An
    /// operator tool: set it only on a deployment you are developing against.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub dev_module_dir: Option<String>,

    /// Base URL of a self-hosted Piston instance (engineer-man/piston), for
    /// example `http://piston:2000` on a compose-internal network; the
    /// `/api/v2/...` paths are appended when calling it. See
    /// `crate::code_runner` for the whole broker.
    ///
    /// Optional, and absent is the default and fully supported state: a
    /// deployment that never sets this behaves exactly as it does today,
    /// with no Run affordance on any code block and nothing resembling a
    /// startup error - the same first-class two-state shape `push_relay_url`
    /// above already has. slim-m runs no runner of its own and executes
    /// nothing itself; this only ever points at a Piston instance the
    /// operator stood up and trusts, the same relationship this project
    /// already has with the push relay and a self-hosted LiveKit. Blank reads
    /// as unset.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub code_runner_url: Option<String>,

    /// The connector supervisor's socket (decision 0134); with `supervisor_secret`, turns on host-run connectors.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub connector_supervisor_socket: Option<String>,
    #[serde(default, deserialize_with = "blank_as_none")]
    pub supervisor_secret: Option<String>,
    /// Where a host-run connector reaches this server's API; `http://server:8080` when unset.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub connector_api_url: Option<String>,

    /// The `ws://` or `wss://` address of the optional call-audio listener
    /// (decision 0105). Unset leaves call audio off, like the other sidecars.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub listener_url: Option<String>,
    /// The bearer secret the server presents to the listener; required with the URL.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub listener_secret: Option<String>,
    /// The LiveKit address the listener dials, when it differs from the one clients use.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub listener_livekit_url: Option<String>,

    /// The `ws://` or `wss://` address of the optional bridge for Discord voice bots
    /// (docs/discord-compat/voice.md). Unset means that such bots join no calls.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub voice_bridge_url: Option<String>,
    /// The bearer secret the server presents to the bridge; required with the URL.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub voice_bridge_secret: Option<String>,
    /// The LiveKit address the bridge dials, when it differs from the one clients use.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub voice_bridge_livekit_url: Option<String>,

    /// The Discord application members link their accounts through
    /// (`/me/links/discord/start`). All three set turns linking on; blank
    /// reads as unset, and a deployment without them simply has no Discord
    /// link. The redirect URI must be the one registered with Discord,
    /// ending in `/links/discord/callback` on this server's public address.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub discord_client_id: Option<String>,
    #[serde(default, deserialize_with = "blank_as_none")]
    pub discord_client_secret: Option<String>,
    #[serde(default, deserialize_with = "blank_as_none")]
    pub discord_redirect_uri: Option<String>,
    /// The sign-in portal that says who somebody is on Discord or Slack, for a server without an
    /// application of its own there (decision 0166). Blank, the default, asks nobody.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub link_portal: Option<String>,
    /// This server's own https address, which `link_portal` needs: a proof counts only for it.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub public_address: Option<String>,
    /// Whether bots written for Discord can connect here (`/api`, `/gateway` and `/cdn`,
    /// docs/discord-compat/design.md). `SLIMM_DISCORD_API=off` closes all of it; copying a
    /// Discord server does not depend on it.
    #[serde(default = "on", deserialize_with = "switch")]
    pub discord_api: bool,
    /// Where a copy of a Discord server reads from: the API and the file store.
    /// Blank means Discord itself; only a test points them elsewhere.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub discord_api_url: Option<String>,
    #[serde(default, deserialize_with = "blank_as_none")]
    pub discord_cdn_url: Option<String>,

    /// End-to-end encrypted calls (decision 0171): `off`, `direct` for direct and group calls, or
    /// `all`. Off until the apps can encrypt; nothing of it shows before.
    #[serde(default, deserialize_with = "encrypted_calls")]
    pub encrypted_calls: EncryptedCalls,

    /// Whether a Slack workspace can be copied in from its export file. `SLIMM_SLACK_IMPORT=off`
    /// refuses new ones; nothing else depends on it.
    #[serde(default = "on", deserialize_with = "switch")]
    pub slack_import: bool,
    /// The largest export that is taken, in bytes. It lies on the media volume until it is copied.
    #[serde(
        default = "slack_max_bytes",
        deserialize_with = "slack_max_bytes_or_blank"
    )]
    pub slack_import_max_bytes: u64,
    /// Where the files of a workspace are fetched from. Blank means Slack itself; only a test
    /// points it elsewhere.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub slack_files_url: Option<String>,

    /// The Slack app members link their accounts through (`/me/links/slack/start`,
    /// docs/decisions/0164-linking-slack.md), like the Discord one above: all three or no Slack
    /// link. The redirect URI ends in `/links/slack/callback` on this server's public address.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub slack_client_id: Option<String>,
    #[serde(default, deserialize_with = "blank_as_none")]
    pub slack_client_secret: Option<String>,
    #[serde(default, deserialize_with = "blank_as_none")]
    pub slack_redirect_uri: Option<String>,
    /// Where people sign in with Slack. Blank means Slack itself; only a test points it elsewhere.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub slack_url: Option<String>,

    /// Steam linking and "now playing" (decision 0115). The Web API key is
    /// from steamcommunity.com/dev/apikey; the redirect URI is this server's
    /// public `/links/steam/callback`. Both set turns it on; blank reads as
    /// unset, and a deployment without them has no Steam link.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub steam_api_key: Option<String>,
    #[serde(default, deserialize_with = "blank_as_none")]
    pub steam_redirect_uri: Option<String>,

    /// Directory the backup container writes its `status.json` into, mounted read-only here.
    /// Blank reads as unset, and Storage then says backups are not set up.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub backup_status_dir: Option<String>,

    /// What the first registration must bring (`#claim=` on the web app's address). Blank reads as unset.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub claim_token: Option<String>,

    /// Everything can be read and nothing changed; see [`crate::http::read_only`].
    #[serde(default, deserialize_with = "off_unless")]
    pub read_only: bool,

    /// Somebody else runs this machine: `/version` says so and hints only its operator can act on stay quiet.
    #[serde(default, deserialize_with = "off_unless")]
    pub managed: bool,

    /// The Space's name on a database nobody has registered on yet; never overwrites one. Blank reads as unset.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub space_name: Option<String>,

    /// The copy of the database made before an update changes it; see [`crate::db::pre_update`].
    #[serde(default, deserialize_with = "pre_update_copy")]
    pub pre_update_copy: PreUpdateCopy,
    /// How many days such a copy stays.
    #[serde(default = "default_pre_update_keep_days")]
    pub pre_update_keep_days: NonZeroU32,

    /// Free MiB on the data volume under which admins are alerted; the default also looks at the share, see `admin_alerts::watch`. 0 turns the alert off.
    #[serde(default = "default_alert_min_disk_free_mb")]
    pub alert_min_disk_free_mb: u64,

    /// Where server log files go; unset is a `logs` directory beside the database (decision 0129).
    #[serde(default, deserialize_with = "blank_as_none")]
    pub log_dir: Option<String>,
    /// A log file this many days old is deleted.
    #[serde(default = "default_log_keep_days")]
    pub log_keep_days: u32,
    /// Most bytes the log files hold together; 0 keeps logs on stdout only.
    #[serde(default = "default_log_max_bytes")]
    pub log_max_bytes: u64,
}

fn default_pre_update_keep_days() -> NonZeroU32 {
    NonZeroU32::new(14).expect("not zero")
}

fn default_log_keep_days() -> u32 {
    14
}

fn default_log_max_bytes() -> u64 {
    256 * 1024 * 1024
}

/// More than the export of a large workspace, which is text only.
fn default_alert_min_disk_free_mb() -> u64 {
    crate::admin_alerts::watch::DEFAULT_MIN_DISK_FREE_MB
}

fn default_port() -> u16 {
    8080
}

fn default_bind_address() -> IpAddr {
    IpAddr::V4(Ipv4Addr::UNSPECIFIED)
}

fn default_database_path() -> String {
    "data/slimm.db".to_owned()
}

fn default_hash_concurrency() -> usize {
    4
}

fn default_blob_sweep_bytes_per_sec() -> u64 {
    16 * 1024 * 1024
}

fn default_attachments_dir() -> String {
    "data/media".to_owned()
}

/// 1 GiB, forty times Discord's free 25 MiB. Safe as a default because a
/// self-hosted operator owns the disk, can bound total use with
/// `SLIMM_MAX_TOTAL_ATTACHMENT_BYTES`, and can lower this per instance. The
/// upload path streams the body to disk while hashing it (see
/// `http::attachments::upload`), so a ceiling this high costs a bounded amount
/// of memory per upload rather than one that scales with the file's size.
fn default_attachment_max_bytes() -> u64 {
    1024 * 1024 * 1024
}

/// The official module registry's home since the move to the Slim-m-org
/// GitHub organisation.
pub const OFFICIAL_ADDONS_REPO: &str = "Slim-m-org/slim-addons";

/// Where the official registry lived before that move, kept as a fallback
/// because the Dock does not follow redirects.
pub const LEGACY_ADDONS_REPO: &str = "NC1107/slim-addons";

fn default_addons_repo() -> String {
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
            listener_url: None,
            listener_secret: None,
            listener_livekit_url: None,
            voice_bridge_url: None,
            voice_bridge_secret: None,
            voice_bridge_livekit_url: None,
            discord_client_id: None,
            discord_client_secret: None,
            discord_redirect_uri: None,
            link_portal: None,
            public_address: None,
            discord_api: on(),
            slack_import: on(),
            slack_import_max_bytes: slack_max_bytes(),
            slack_files_url: None,
            slack_client_id: None,
            slack_client_secret: None,
            slack_redirect_uri: None,
            slack_url: None,
            discord_api_url: None,
            discord_cdn_url: None,
            steam_api_key: None,
            steam_redirect_uri: None,
            backup_status_dir: None,
            claim_token: None,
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

impl Config {
    /// Where the HTTP and WebSocket surface listens.
    pub fn listen_addr(&self) -> SocketAddr {
        SocketAddr::new(self.bind_address, self.port)
    }

    /// The official registry slugs the Dock tries, in order. Either of the
    /// two official slugs also tries the other one, so a server keeps its
    /// catalog on both sides of the organisation move without following a
    /// redirect; any other slug is an operator's own registry and is tried
    /// alone.
    pub fn addons_repos(&self) -> Vec<String> {
        let repo = self.addons_repo.trim();
        let other = if repo.eq_ignore_ascii_case(OFFICIAL_ADDONS_REPO) {
            Some(LEGACY_ADDONS_REPO)
        } else if repo.eq_ignore_ascii_case(LEGACY_ADDONS_REPO) {
            Some(OFFICIAL_ADDONS_REPO)
        } else {
            None
        };
        std::iter::once(repo.to_owned())
            .chain(other.map(str::to_owned))
            .collect()
    }

    /// Reads configuration from `SLIMM_`-prefixed environment variables,
    /// for example `SLIMM_PORT` and `SLIMM_DATABASE_PATH`.
    pub fn from_env() -> anyhow::Result<Self> {
        let config = envy::prefixed("SLIMM_").from_env::<Config>()?;
        Ok(config)
    }
}

mod call_sidecars;
mod deserialize;
mod livekit;
mod redacted;

use deserialize::{
    blank_as_none, empty_as_none, encrypted_calls, off_unless, on, pre_update_copy, switch,
};
use deserialize::{slack_max_bytes, slack_max_bytes_or_blank};

pub use deserialize::{EncryptedCalls, PreUpdateCopy};
pub use livekit::MIN_LIVEKIT_SECRET_CHARS;

pub use call_sidecars::{BridgeSettings, ListenerSettings, MIN_SIDECAR_SECRET_CHARS};

#[cfg(test)]
mod tests;
