// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Dock: browsing and installing modules from the addons repo, per
//! docs/decisions/0021-modules-and-the-dock.md. Gated on MANAGE_SERVER, the
//! same bit as `/space/analytics` and `/space/storage`, since it lives under
//! Space settings alongside them.
//!
//! Phase 1 (browse) and Phase 2 (install/enable/uninstall) only: nothing
//! here runs a module, or knows what one does. `manifest.rs` parses and
//! strictly validates what the registry returns; `ssrf.rs` and `fetch.rs`
//! reach it through a host-allowlisted client, the same posture decision
//! 0019 gives link preview's arbitrary-host fetch, narrowed here to the one
//! fixed host this Dock is configured with; `wire.rs` holds the DTOs.

mod capabilities;
mod changes;
mod connector_guard;
mod dock_connector;
mod dock_host_run;
mod dock_install;
pub(super) use dock_install::announce_modules_changed;
mod dock_package;
mod fetch;
mod index_cache;
pub(super) mod keywords;
pub(super) mod manifest;
mod module_data;
mod sources;
mod ssrf;
mod testing;
pub(super) mod wire;

pub(super) use manifest::hooks::{INTERCEPTOR_CAPABILITY, PERMISSION_CAPABILITY, PHASES};
pub(super) use module_data::purge_member as purge_module_member_data;
pub use module_data::retry_member_purges;
pub(crate) use module_data::{RETRY_INTERVAL as MODULE_PURGE_INTERVAL, spawn_purge_sweep};

use std::sync::Arc;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::request::Parts;
use axum::routing::{get, post};
use url::Url;

use self::dock_fetch::{fetch_index, fetch_manifest, pinned_origin};
use self::dock_install::{ArtifactSource, InstallRequest, install_manifest};
use self::dock_lifecycle::{clear_storage, disable, enable, list_installed, uninstall};
use self::dock_settings::{get_settings, put_settings};
use self::dock_sources::{add_source, list_sources, remove_source};
use super::AppState;
use super::error::ApiError;
use super::extract::require_manage_server;
use super::extract::{Authed, AuthedLimited, Json, Query, WRITE, enforce};
use crate::config::Config;
use crate::lazy_client::LazyClient;
use crate::ratelimit::Class;

use fetch::FetchError;
use manifest::{Manifest, ManifestError, validate_slug};
use sources::SourceQuery;
use wire::{IndexEntryDto, InstalledModuleDto, ManifestDto};

pub(super) mod dock_fetch;
pub(super) mod dock_lifecycle;
pub(super) mod dock_settings;
pub(super) mod dock_sources;

const BODY_LIMIT: usize = 4 * 1024;
/// Room for 32 settings of up to 1000 characters each.
const SETTINGS_BODY_LIMIT: usize = 64 * 1024;

/// The fixed host every Dock fetch targets in production; see
/// `Config::addons_repo`'s own doc for why only the repo is configurable.
const ADDONS_HOST: &str = "raw.githubusercontent.com";

const MAX_MODULE_ID_LEN: usize = 64;

/// This deployment's Dock: cheap to clone (an `Option<Arc<_>>`), the same
/// shape `http::link_preview::LinkPreviews` and `http::gifs::GifSearch` use.
#[derive(Clone)]
pub struct Dock {
    inner: Option<Arc<Enabled>>,
    slot_cache: super::module_slot_cache::SlotCache,
    module_data: Arc<std::sync::OnceLock<Arc<crate::module_runtime::SqliteData>>>,
    /// Pushed events each module has waiting, kept current by the event queue.
    queue_depths: Arc<super::module_events::QueueDepths>,
    /// Every module's pending events, shared so the host can queue straight to one (call audio).
    event_queues: Arc<super::module_events::Queues>,
    /// The live module hooks; see `module_hooks`.
    hooks: Arc<super::module_hooks::Registry>,
    /// Modules' shared room states; see `module_rooms`.
    rooms: Arc<super::module_rooms::Rooms>,
    /// The realtime rooms behind modules' web apps; see `web_relay`.
    web_relay: Arc<super::web_relay::Relay>,
    /// The pages those web apps are served from, one shared copy each.
    web_pages: Arc<super::web_apps::PageCache>,
    /// The connector supervisor's client, when the operator set it up (decision 0134).
    host_run: Option<super::connector_host::HostRun>,
    /// Members' runs waiting on connectors; see `connector_runs`.
    connector_runs: Arc<super::connector_runs::ConnectorRuns>,
    /// Held across an install or an enable, so the id and keyword checks and the write cannot interleave.
    changes: changes::Changes,
}

struct Enabled {
    client: LazyClient,
    /// The official source's bases, tried in order; see `Config::addons_repos`.
    official_bases: Vec<Url>,
    /// The root every source hangs off as `<root>/<owner>/<repo>/main/`.
    source_root: Url,
    official_repos: Vec<String>,
    allowed_host: String,
    /// The operator's local module directory, canonical; `None` leaves the `dev` source absent.
    dev_dir: Option<std::path::PathBuf>,
}

impl Dock {
    /// Slot results held for a few seconds; see `module_slots`.
    pub(super) fn slot_cache(&self) -> &super::module_slot_cache::SlotCache {
        &self.slot_cache
    }

    /// The depths the event queue reports into, shared so the Dock can read them.
    pub(super) fn queue_depths(&self) -> Arc<super::module_events::QueueDepths> {
        Arc::clone(&self.queue_depths)
    }

    /// The queues pushed events wait in; see `module_events`.
    pub(super) fn event_queues(&self) -> Arc<super::module_events::Queues> {
        Arc::clone(&self.event_queues)
    }

    pub(crate) fn has_queued_events(&self) -> bool {
        self.event_queues.is_busy()
    }

    pub(crate) fn kept_rooms(&self) -> Vec<super::module_rooms::KeptRoom> {
        self.rooms.kept()
    }

    pub(crate) fn open_kept_rooms(&self, rooms: Vec<super::module_rooms::KeptRoom>, now: i64) {
        self.rooms.open_kept(rooms, now);
    }

    /// The rooms modules keep shared state in.
    pub(crate) fn rooms(&self) -> &super::module_rooms::Rooms {
        &self.rooms
    }

    /// The relay that carries messages between the people playing a module's web app.
    pub fn web_relay(&self) -> &Arc<super::web_relay::Relay> {
        &self.web_relay
    }

    /// The cache of served web app pages.
    pub(super) fn web_pages(&self) -> &super::web_apps::PageCache {
        &self.web_pages
    }

    /// The runs waiting on a connector's answer.
    pub(super) fn connector_runs(&self) -> &super::connector_runs::ConnectorRuns {
        &self.connector_runs
    }

    /// The hooks modules have placed in front of actions.
    pub fn hooks(&self) -> &super::module_hooks::Registry {
        &self.hooks
    }

    /// The one module data store, so its pool cache outlives any run or install.
    pub fn module_data(
        &self,
        store: &crate::store::Store,
    ) -> Arc<crate::module_runtime::SqliteData> {
        self.module_data
            .get_or_init(|| {
                Arc::new(crate::module_runtime::SqliteData::new(
                    store.modules_dir(),
                    store.module_keys(),
                    tokio::runtime::Handle::current(),
                ))
            })
            .clone()
    }

    /// Always enabled: unlike link previews, the Dock has no deployment-wide
    /// off switch - `MANAGE_SERVER` alone gates it. Only the repo it points
    /// at is configurable.
    pub fn new(config: &Config) -> Self {
        let root = Url::parse(&format!("https://{ADDONS_HOST}/"))
            .expect("a fixed host is always a valid URL");
        Self::rooted_at(root, config.addons_repos(), false)
            .with_dev_dir(config.dev_module_dir.as_deref())
            .with_connector_runtime(super::connector_host::HostRunner::from_config(config))
    }

    /// Host-run connectors through this supervisor client; `None` keeps them off.
    pub fn with_connector_runtime(
        mut self,
        runner: Option<super::connector_host::HostRun>,
    ) -> Self {
        self.host_run = runner;
        self
    }

    /// Makes a member's run wait `deadline` for a connector, so a test need not wait the real one.
    #[doc(hidden)]
    pub fn with_connector_run_deadline(mut self, deadline: std::time::Duration) -> Self {
        self.connector_runs = Arc::new(super::connector_runs::ConnectorRuns::with_deadline(
            deadline,
        ));
        self
    }

    /// The connector supervisor's client, when the operator configured one.
    pub fn host_run(&self) -> Option<super::connector_host::HostRun> {
        self.host_run.clone()
    }

    /// Reads the operator's `dev_module_dir`, if it names a directory.
    fn with_dev_dir(mut self, dir: Option<&str>) -> Self {
        let Some(dir) = dir else { return self };
        match std::fs::canonicalize(dir) {
            Ok(path) if path.is_dir() => {
                if let Some(inner) = self.inner.as_mut().and_then(Arc::get_mut) {
                    inner.dev_dir = Some(path);
                }
            }
            _ => tracing::warn!(
                dir,
                "SLIMM_DEV_MODULE_DIR is not a readable directory; the dev source stays off"
            ),
        }
        self
    }

    fn rooted_at(source_root: Url, official_repos: Vec<String>, allow_private: bool) -> Self {
        let official_bases = official_repos
            .iter()
            .map(|repo| {
                source_root
                    .join(&format!("{repo}/main/"))
                    .expect("a fixed host and a repo slug always form a valid URL")
            })
            .collect();
        Self::from_parts(source_root, official_repos, official_bases, allow_private)
    }

    fn from_parts(
        source_root: Url,
        official_repos: Vec<String>,
        official_bases: Vec<Url>,
        allow_private: bool,
    ) -> Self {
        let allowed_host = source_root
            .host_str()
            .expect("the source root always has a host")
            .to_owned();
        let queue_depths = Arc::default();
        Self {
            slot_cache: super::module_slot_cache::SlotCache::default(),
            hooks: Arc::default(),
            rooms: Arc::default(),
            web_relay: Arc::default(),
            web_pages: Arc::default(),
            connector_runs: Arc::default(),
            changes: changes::Changes::default(),
            module_data: Arc::default(),
            event_queues: new_event_queues(&queue_depths),
            queue_depths,
            host_run: None,
            inner: Some(Arc::new(Enabled {
                client: LazyClient::new(move || ssrf::build_client(allow_private)),
                official_bases,
                source_root,
                official_repos,
                allowed_host,
                dev_dir: None,
            })),
        }
    }

    /// A disabled stand-in for a test building [`AppState`] with no interest
    /// in the Dock: every one of its routes would need a real fetch, so
    /// nothing exercises it by accident.
    pub fn disabled() -> Self {
        let queue_depths = Arc::default();
        Self {
            inner: None,
            slot_cache: super::module_slot_cache::SlotCache::default(),
            hooks: Arc::default(),
            rooms: Arc::default(),
            web_relay: Arc::default(),
            web_pages: Arc::default(),
            connector_runs: Arc::default(),
            changes: changes::Changes::default(),
            module_data: Arc::default(),
            event_queues: new_event_queues(&queue_depths),
            queue_depths,
            host_run: None,
        }
    }

    /// Whether the operator turned the local `dev` source on.
    pub(crate) fn has_dev_source(&self) -> bool {
        self.inner.as_deref().is_some_and(|d| d.dev_dir.is_some())
    }

    /// The official source's repo slug, for the sources listing.
    pub(crate) fn official_repo(&self) -> Result<&str, ApiError> {
        Ok(&self.enabled()?.official_repos[0])
    }

    /// Whether `repo` is any slug the official source is read from.
    pub(crate) fn is_official(&self, repo: &str) -> Result<bool, ApiError> {
        Ok(self
            .enabled()?
            .official_repos
            .iter()
            .any(|official| official.eq_ignore_ascii_case(repo)))
    }

    fn enabled(&self) -> Result<&Enabled, ApiError> {
        self.inner.as_deref().ok_or(ApiError::NotConfigured(
            "the module marketplace is not configured",
        ))
    }
}

impl Enabled {
    /// A community source's base: always the fixed host, only the slug varies.
    fn base_for(&self, repo: &str) -> Result<Url, ApiError> {
        self.source_root
            .join(&format!("{repo}/main/"))
            .map_err(|_| ApiError::Internal)
    }
}

/// The package preview, install and export routes, mounted apart from [`routes`] for their longer request timeout.
pub fn package_routes() -> Router<AppState> {
    dock_package::routes()
}

/// The Dock routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/space/dock/modules", get(list_modules))
        .route("/space/dock/modules/{id}", get(get_module))
        .route(
            "/space/dock/modules/{id}/install",
            post(install).delete(uninstall),
        )
        .route(
            "/space/dock/modules/{id}/storage",
            axum::routing::delete(clear_storage),
        )
        .route("/space/dock/modules/{id}/enable", post(enable))
        .route("/space/dock/modules/{id}/disable", post(disable))
        .route(
            "/space/dock/modules/{id}/connector-token",
            post(dock_connector::reissue_token),
        )
        .route("/space/dock/installed", get(list_installed))
        .merge(dock_host_run::routes())
        .route("/space/dock/sources", get(list_sources).post(add_source))
        .route(
            "/space/dock/sources/{sourceId}",
            axum::routing::delete(remove_source),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
        .route(
            "/space/dock/modules/{id}/settings",
            get(get_settings)
                .put(put_settings)
                .layer(DefaultBodyLimit::max(SETTINGS_BODY_LIMIT)),
        )
}

impl From<FetchError> for ApiError {
    fn from(err: FetchError) -> Self {
        match err {
            // Unreachable unless the Dock's own fixed-base URL construction broke, never a caller's doing.
            FetchError::Refused => ApiError::Internal,
            FetchError::Missing => {
                ApiError::NotFound("no add-on registry was found at that source")
            }
            FetchError::Unavailable => ApiError::Unavailable,
        }
    }
}

impl From<ManifestError> for ApiError {
    fn from(err: ManifestError) -> Self {
        match err {
            ManifestError::Malformed(reason) => ApiError::UpstreamInvalid(reason),
        }
    }
}

/// `pub(crate)` rather than `pub(self)`: `http::module_commands` validates a
/// command route's own `moduleId` path segment the same way, and a second
/// slug validator there could silently drift from this one's rules.
///
/// Also the one place the broker ids are held back. `CODE_RUNNER_MODULE_ID` is
/// answered before the module store is ever consulted, so a registry listing
/// under that id would install, show as enabled, register its permissions, and
/// then have every one of its commands routed to the code runner instead -
/// permanently unreachable, with nothing said at install time. Refusing it here
/// covers install and manifest fetch together, and cannot reach the runner's own
/// path: both run routes branch on the id before `execute_command` calls this.
pub(crate) fn validate_module_id(id: &str) -> Result<(), ApiError> {
    if id == super::module_commands::CODE_RUNNER_MODULE_ID {
        return Err(ApiError::BadRequest(
            "that module id is reserved for this deployment's code runner",
        ));
    }
    validate_slug(id, MAX_MODULE_ID_LEN).map_err(|_| ApiError::BadRequest("invalid module id"))
}

async fn list_modules(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    Query(query): Query<SourceQuery>,
) -> Result<Json<Vec<IndexEntryDto>>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_server(&state, ctx.user_id).await?;
    let dock = state.dock.enabled()?;
    let resolved = sources::resolve(&state, dock, query.source.as_deref()).await?;
    let index = fetch_index(dock, &resolved.origin).await?;
    let taken = match &resolved.repo {
        Some(repo) => sources::taken_ids(&state, dock, repo).await?,
        None => Default::default(),
    };
    Ok(Json(
        index
            .into_iter()
            .map(|e| {
                let shadowed = taken.contains(&e.id);
                IndexEntryDto::new(e, shadowed)
            })
            .collect(),
    ))
}

async fn get_module(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    Path(id): Path<String>,
    Query(query): Query<SourceQuery>,
) -> Result<Json<ManifestDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_server(&state, ctx.user_id).await?;
    validate_module_id(&id)?;
    if query.source.as_deref() == Some(sources::FILE_ID) {
        let (manifest, _) = dock_package::stored_file_module(&state, &id).await?;
        return Ok(Json(ManifestDto::from(manifest)));
    }
    let dock = state.dock.enabled()?;
    let resolved = sources::resolve(&state, dock, query.source.as_deref()).await?;
    let origin = pinned_origin(dock, &resolved.origin, &id).await?;
    let manifest = fetch_manifest(dock, &origin, &id).await?;
    Ok(Json(ManifestDto::from(manifest)))
}

async fn install(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(id): Path<String>,
    Query(query): Query<SourceQuery>,
    Json(req): Json<InstallRequest>,
) -> Result<Json<InstalledModuleDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    validate_module_id(&id)?;
    if query.source.as_deref() == Some(sources::FILE_ID) {
        let (manifest, files) = dock_package::stored_file_module(&state, &id).await?;
        let artifact = ArtifactSource::Bytes(files);
        let repo = Some(sources::FILE_REPO);
        return install_manifest(&state, &manifest, artifact, &req, repo, &ctx)
            .await
            .map(Json);
    }
    let dock = state.dock.enabled()?;
    let resolved = sources::resolve(&state, dock, query.source.as_deref()).await?;
    sources::check_id_free(&state, dock, &resolved, &id).await?;
    let origin = pinned_origin(dock, &resolved.origin, &id).await?;
    let manifest = fetch_manifest(dock, &origin, &id).await?;
    let artifact = ArtifactSource::Fetch {
        dock,
        origin: &origin,
    };
    let repo = resolved.repo.as_deref();
    install_manifest(&state, &manifest, artifact, &req, repo, &ctx)
        .await
        .map(Json)
}

fn new_event_queues(
    depths: &Arc<super::module_events::QueueDepths>,
) -> Arc<super::module_events::Queues> {
    super::module_events::Queues::with_depths(
        super::module_events::QUEUE_CAPACITY,
        Arc::clone(depths),
    )
}
