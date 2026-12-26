// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The persistence layer over one embedded SQLite database: the [`Store`]
//! handle itself, the domain types shared across every feature submodule, and
//! the handful of methods (account creation, liveness, live user ids) that do
//! not belong to any single feature area.
//!
//! Everything else is split by feature, mirroring the HTTP surface: messages in
//! [`messages`], channel CRUD in [`channels`], user profiles and the member
//! list in [`users`], reactions in [`reactions`], and so on. Inherent on
//! [`Store`] for now; it lifts to a repository trait when Postgres needs one.

use std::sync::Arc;

use sqlx::SqlitePool;

use crate::alarm::Alarms;
use crate::ids::UserId;

mod account_deletion;
mod admin_alerts;
mod admin_audit;
mod admin_audit_search;
mod admin_audit_sight;
mod analytics;
mod apps;
mod attachments;
mod bootstrap;
mod bot_command_options;
mod bot_commands;
mod bot_permissions;
mod bot_prefix;
mod bot_token;
mod bot_turns;
mod bot_ui;
mod bots;
mod calls;
mod canvas;
mod debug_logs;
use canvas::{
    canvas_comments, canvas_media_slots, canvas_object_locks, canvas_op_clock, canvas_ops,
    canvas_ops_sweep, canvas_ops_write, canvas_purge,
};
mod categories;
mod category_delete;
mod category_mutes;
mod category_order;
mod category_overwrites;
mod category_sight;
mod channels;
pub(crate) use channels::channel_slow_mode;
use channels::{
    channel_beginning, channel_create, channel_discard, channel_notification_prefs, channel_order,
    channel_settings,
};
mod bot_emoji;
mod code_runs;
mod credentials;
mod data_key_gate;
mod data_key_state;
mod deployment_identity;
pub(crate) mod discord;
pub(crate) mod discord_import;
mod dms;
mod dock_sources;
mod emoji;
mod emoji_limit;
mod forward_cascade;
mod group_dm_delete;
mod group_dm_limits;
mod group_dms;
mod interactions;
mod invite_reuse;
mod invites;
mod linked_accounts;
mod log_folding;
mod loose_writes;
mod lost_blobs;
mod member_activity;
mod member_gate;
mod members_bulk;
mod messages;
mod profile_files;
mod sealed_blobs;
mod sealed_pictures;
mod sealed_secrets;
pub(crate) mod slack_link;
mod soundboard;
mod trial_accounts;
use messages::{
    message_command_causes, message_embeds, message_forwards, message_history,
    message_module_origins, message_ops, message_retention, message_search, message_search_filters,
    messages_bulk,
};
mod models;
mod moderation_audit;
mod moderation_history;
mod module_data_dir;
mod modules;
mod scene_refresh;
use modules::{module_health, module_kv, module_permissions, module_stats};
mod attachment_text;
mod attachment_voice;
mod data_exports;
mod export_capacity;
mod export_member;
mod export_rows;
mod export_scope;
mod export_space;
mod nicknames;
mod notification_schedule;
mod notifications;
mod overwrites_batch;
mod permissions;
mod pins;
mod poll_runoff;
mod polls;
mod pool_access;
mod presence;
mod push;
mod push_outbox;
mod reaction_moves;
mod reactions;
mod read_markers;
mod read_state;
mod tally_version;
mod voice_transcripts;
pub use read_state::{SeqHeads, UNREAD_COUNT_CAP};
mod dropped_refresh;
mod recovery;
mod refresh_rotation;
mod removals;
mod reports;
mod roles;
use roles::{role_hierarchy, role_reorder, role_update};
mod attachment_access;
mod attachment_originals;
mod call_stats;
mod call_transcript_marks;
mod call_transcripts;
mod favorites;
mod hold_music;
mod last_online;
mod login_throttle;
mod media_compression;
mod private_files;
mod private_thread_room;
mod private_threads;
mod safety;
mod saved_messages;
mod screen_stamps;
mod sessions;
mod sign_in_alert;
mod space;
mod space_afk;
mod space_landing;
mod space_link_previews;
mod space_log_mode;
mod space_module_display;
mod space_owner;
mod space_settings_patch;
mod space_setup;
mod space_themes;
mod space_video_limits;
mod space_welcome;
mod stamp_reports;
mod storage;
mod sub_category_overwrites;
mod thread_care;
mod thread_listing;
mod threads;
mod timeouts;
mod totp;
mod totp_verify;
mod uplink_tests;
mod user_notes;
mod users;
mod voice_call_events;
mod voice_commands;
mod voice_notify;
mod voice_rooms;
mod voice_sessions;
mod voice_silences;
mod watch_sessions;
mod web_app_messages;
mod webhook_pictures;
mod webhooks;
mod write_refusal;

pub(crate) use account_deletion::DELETED_PERSON;
pub use account_deletion::{Cleared, ClosedAccount, DeleteAccountError, DeletedAccount};
pub use admin_alerts::{AdminAlert, Raised, ResolvedAlert};
pub use admin_audit::AdminAuditEntry;
pub use admin_audit_search::{
    AdminAuditFilter, AdminAuditLoggedName, AdminAuditMatch, AdminAuditNamed, AdminAuditPerson,
    OVERRIDE_ACTIONS,
};
pub use admin_audit_sight::AdminAuditSight;
pub use analytics::{
    ANALYTICS_WINDOW_DAYS, AnalyticsStats, DayCount, MemberAttachmentUsage, MetricSample,
};
pub use apps::{AppLaunch, AppSurface, CreateAppSurfaceError};
pub use attachment_originals::KeptOriginal;
pub use attachment_text::TextCandidate;
pub use attachment_voice::{MAX_VOICE_MS, VoiceInfo, WAVEFORM_BUCKETS};
pub use attachments::{AttachmentSummary, LinkError, MAX_ATTACHMENTS_PER_MESSAGE, OriginalInfo};
pub use bootstrap::Bootstrap;
pub use bot_command_options::BotCommandOption;
pub use bot_commands::{
    BotCommand, BotCommandRegistration, MAX_BOT_COMMAND_DESCRIPTION_LEN, MAX_BOT_COMMAND_NAME_LEN,
    MAX_BOT_COMMAND_USAGE_LEN, MAX_BOT_COMMANDS, MAX_BOT_PREFIX_LEN, RESERVED_BOT_PREFIXES,
    SetBotCommandsError, VisibleBotCommand, validate_bot_prefix,
};
pub use bot_emoji::{BotEmoji, EmojiKey, MAX_EMOJI_OF_BOTS, MAX_EMOJI_PER_BOT, native_name};
pub use bot_permissions::UpdateBotPermissionsError;
pub use bot_prefix::SetBotPrefixError;
pub use bot_token::{ReissueError, ReissuedToken};
pub use bot_ui::VisibleBotUi;
pub use bots::{BOT_TOKEN_PREFIX, Bot, CreateBotError, NewBot};
pub use call_transcript_marks::{
    MAX_MARKS_PER_AUTHOR, MAX_MARKS_PER_TRANSCRIPT, MarkKind, MarkSource, NewMark, PutMark,
    TranscriptMark,
};
pub use call_transcripts::{
    CallTranscript, HIGHLIGHT_CLOSE, HIGHLIGHT_OPEN, MAX_TRANSCRIPT_RETENTION_DAYS, NewTranscript,
    NewTranscriptLine, TranscriptCursor, TranscriptHit, TranscriptLine, TranscriptionMode,
};
pub use calls::{CallLength, CallRecord};
pub use canvas::canvas_batch::{BatchError, BatchItem};
pub use canvas::canvas_export::{CanvasExport, ExportError, ExportRequest, MAX_EXPORT_OBJECTS};
pub use canvas::canvas_ops_batch::OpBatchError;
pub use canvas::canvas_reads::CanvasSummary;
pub use canvas::canvas_tile_scenes::{
    CANVAS_TILE_POINT, MODULE_TILE_KIND, ModuleTileRef, TileScene,
};
pub use canvas::{
    BOARD_MAX_X, BOARD_MAX_Y, BOARD_MIN_X, BOARD_MIN_Y, CanvasObject, EDGE_END_OUTSIDE_BOARD,
    MAX_CANVAS_OBJECT_CAP, MAX_OBJECT_EXTENT, MAX_OBJECTS_PER_CHANNEL, MIN_CANVAS_OBJECT_CAP,
    OUTSIDE_BOARD, PlaceError, PlaceRequest, Placement, Rect, ViewportQuery, WORLD_LIMIT,
};
pub(crate) use canvas::{board_holds_point, valid_bounds};
pub use canvas_comments::{
    CanvasComment, CanvasCommentThread, CommentError, CommentSummary, MAX_COMMENTS_PER_OBJECT,
};
pub use canvas_media_slots::{CanvasMediaSlot, MediaSlotError, MediaSlotKind};
pub use canvas_object_locks::LockError;
pub use canvas_ops::{
    CANVAS_OP_GAP, CANVAS_OP_PAGE_BYTES, CanvasOpBody, CanvasOpEntry, CanvasOpsPage,
};
pub use canvas_ops_sweep::{CANVAS_AUDIT_RETENTION_MS, CANVAS_OP_RETENTION_MS, SweptCanvasOps};
pub use canvas_ops_write::{
    CanvasOpRequest, ClearScope, MAX_REMOVE_IDS_PER_OP, SubmitOpError, SubmittedOp,
};
pub use canvas_purge::PurgeError;
pub use categories::{CategoryUpdate, CategoryWriteError, CreatedCategory};
pub use category_order::{
    CategoryOrderGroup, CategoryOrderReach, CategoryReorderOutcome, ReorderCategoriesError,
};
pub use channel_beginning::{Audience, Beginning};
pub use channel_create::{ChannelDefaults, CreateChannelError, CreatedChannel, NewChannel};
pub use channel_discard::{DiscardError, DiscardedCanvas};
pub use channel_notification_prefs::NotificationChoice;
pub use channel_order::{CategoryReach, ChannelOrderGroup, ReorderChannelsError, ReorderOutcome};
pub use channel_settings::ChannelPatch;
pub use channels::DeleteChannelError;
pub use code_runs::{CodeRunRecord, CodeRunSummary, MAX_SHARED_OUTPUT_BYTES, clamp_output};
pub use data_exports::{
    CreateExportError, DataExport, EXPORT_RETENTION_MS, ExportKind, ExportStatus,
};
pub use data_key_gate::{KeyAdmission, KeyStanding};
pub use data_key_state::{DATA_KEY_ALERT_SUBJECTS, DataKeyStatus, KeyOrigin, SealOutcome};
pub use debug_logs::{
    DEBUG_LOG_RETENTION_MS, DEBUG_LOGS_PER_USER, DebugLogFull, DebugLogSummary, NewDebugLog,
};
pub use deployment_identity::MAX_SPACE_NAME_CHARS;
pub use discord::audit::{Act, AuditLine, AuditSearch, Edge, LastRows, ModerationLine};
pub use discord::commands::{NewCommand, StoredCommand};
pub use discord::moves::{Move, Moves};
pub use discord::rights::{DiscordRight, DiscordRights};
pub use discord::webhooks::WEBHOOKS_PER_CHANNEL;
pub use dms::{DmConversation, GroupDm, OpenDmError};
pub use dock_sources::DockSource;
pub use emoji::{CreateEmojiError, CustomEmoji};
pub use export_capacity::DEFAULT_EXPORT_CEILING_BYTES;
pub use export_rows::RowStream;
pub use favorites::{FavoriteError, FavoriteKind, FavoriteRow, MAX_FAVORITES, NewFavorite};
pub use forward_cascade::{CascadedDeletion, DetachedForward, ForwardCascade};
pub use group_dm_limits::GROUP_DM_MAX_PER_ACCOUNT;
pub use group_dms::{
    GROUP_DM_MAX_PARTICIPANTS, GROUP_DM_MIN_PARTICIPANTS, GroupDmError, LeftGroup,
};
pub use interactions::{
    CommandRun, Interaction, InteractionInput, InteractionKind, SubmissionClaim,
};
pub use invites::{
    GrantReach, Invite, InviteCheck, InviteMetadata, InviteScope, InviteTerms, RedeemError,
    Redemption,
};
pub use linked_accounts::{AccountLinkError, LinkedAccount, PendingLink, normalize_handoff};
pub use login_throttle::{
    ACCOUNT_FREE_FAILURES, ACCOUNT_MAX_DELAY_MS, FORGET_AFTER_MS, FREE_FAILURES, MAX_DELAY_MS,
};
pub use lost_blobs::LedgerReconcile;
pub use media_compression::{MediaCompression, MediaCompressionUpdate, default_extensions};
pub use member_gate::{JoinGate, MAX_RULES_CHARS, MemberGate};
pub use message_command_causes::CommandCause;
pub use message_embeds::{Embed, EmbedField, NewEmbed, NewEmbedField};
pub use message_forwards::{ForwardOrigin, ForwardSource, ForwardSummary};
pub use message_history::{MAX_EDIT_REVISIONS, MessageRevision};
pub use message_module_origins::{ModuleOrigin, ModuleStamp};
pub use message_ops::{MessageOpEntry, MessageOpKind, MessageOpsPage};
pub use message_retention::{MAX_MESSAGE_RETENTION_DAYS, PrunedMessage, SweptMessageRetention};
pub use message_search::{FtsQuery, SearchError};
pub use message_search_filters::{HasKind, MessageSearchFilters};
pub use messages::row::ChannelGone;
pub use messages::{Edited, MessageDeletion, NewMessage, SendError, SendRules, Sent};
pub use messages_bulk::{BulkDeleteError, BulkDeletion, DeletedMessage};
pub(crate) use models::{
    CANVAS_CHANNEL_KIND, CANVAS_OPEN_SQL, DM_CHANNEL_KIND, TEXT_CHANNEL_KIND, VOICE_CHANNEL_KIND,
};
pub use models::{Channel, ChannelCategory, ChannelRoom, Imported, Message, User};
pub use moderation_history::{AuditLogEntry, HistoryCursor, ModerationHistoryItem};
pub use module_health::{EventCandidate, ModuleHealth};
pub use module_kv::KvSetError;
pub use module_permissions::{
    GrantModulePermissionError, GrantedModulePermission, ModulePermission,
};
pub use module_stats::{ModuleRunStat, RunResult, RunTiming, StorageUsage};
pub use modules::hook_runs::{HookRunRecord, HookStreak};
pub(crate) use modules::module_senders::RunSource;
pub use modules::{
    ConnectorInstall, DockProvenance, DueTimer, EgressHost, HookChange, HookDecl, HookKind,
    HostRun, HostRunSpec, InstallModuleRequest, InstalledConnector, InstalledModule,
    MAX_WEB_APP_BYTES, MAX_WEB_APP_KEYS, MAX_WEB_APP_SAVE_BYTES, MAX_WEB_APP_VALUE_BYTES,
    ModuleExtensionPoint, ModuleExtensionPointSpec, ModuleHook, ModulePermissionSpec,
    ModulePlatform, ModuleRuntimeLimits, ModuleSchedule, ModuleSettingDef, ModuleSlot,
    ScheduleMove, SettingChoice, SettingKind, SharedEntry, SharedRange, TimerSpec, TurnedOff,
    WebAppMeta, WebAppSlot, WebAppValue, WebAppWrite, WebPage, hook_stats_key,
};
pub use notification_schedule::{DaySetting, NotificationScheduleDetail};
pub use overwrites_batch::OverwriteBatchEntry;
pub use permissions::permissions_preview::RolePreview;
pub use permissions::{ChannelOverwrite, Crowd, OverwritePair, SharedOverwrites};
pub use pins::{MAX_PINS_PER_CHANNEL, PinError, PinnedMessage};
pub use poll_runoff::Runoff;
pub use polls::{
    Ballot, CreatePollError, EndedPoll, MAX_OPTION_CHARS, MAX_OPTIONS, MAX_QUESTION_CHARS,
    MIN_OPTIONS, NewPoll, Poll, PollEnd, PollKind, PollOption, PollTally, VoteError, VoteOutcome,
};
pub use pool_access::{PoolStats, Turn, is_busy};
pub use private_thread_room::{NoPlaceToReopen, ThreadPatch, Whose};
pub use private_threads::{NewPrivateThread, PrivateThread, PrivateThreadError};
pub use push::{PushError, PushRegistration, PushTarget};
pub use push_outbox::{PUSH_LIFE_MS, Resumed, WaitingPush, Wake};
pub use reactions::{MAX_EMOJI_BYTES, ReactError, ReactionSummary, ReactorCursor};
pub use read_markers::ChannelReadState;
pub use recovery::{ConsumeResetError, IssueResetError, ResetConsumed};
pub use refresh_rotation::{RefreshDenial, RefreshOutcome};
pub use removals::{PutOut, Removal, RemoveMemberError, SpaceRemoval};
pub use reports::{
    EPHEMERAL_KIND, EphemeralSubject, FiledReport, Report, ReportError, ReportSubject,
    ReporterOwnReport,
};
pub use role_hierarchy::RoleWithCount;
pub use role_reorder::{ReorderRolesError, RoleReorderOutcome};
pub use role_update::RoleChanges;
pub use roles::role_name_guard::fold_role_name;
pub use roles::{CreateRoleError, CreatedRole, ROLE_COLOR_COUNT, Role, RoleGuardError};
pub use safety::Device;
pub use saved_messages::{MAX_SAVED_MESSAGES, SaveError, SavedMessage};
pub use screen_stamps::{
    NewScreenStamp, ReportPicture, SCREEN_STAMP_TTL_MS, ScreenStamp, StampInsert, StampSender,
};
pub use sealed_pictures::{Pictures, try_key as try_sealed_pictures};
pub use sessions::{
    Account, ConnectorGrant, IssuedTokens, OpenError, RegisterError, SessionContext, SweptTokens,
};
pub use soundboard::{
    ClipEmoji, MAX_SOUNDBOARD_CLIPS, SoundClip, SoundClipChange, SoundClipError, StarterClipRow,
    StarterSeeded,
};
pub use space::{JoinPolicy, MAX_SCREEN_SHARE_MAX_HEIGHT, MIN_SCREEN_SHARE_MAX_HEIGHT};
pub use space_afk::{AfkAction, AfkSettings, MAX_AFK_TIMEOUT_MINUTES, afk_timeout_in_range};
pub use space_landing::{MAX_SPACE_DESCRIPTION_CHARS, SpaceLanding};
pub use space_module_display::ModuleDisplay;
pub use space_owner::{Handoff, Ownership};
pub use space_settings_patch::SpaceSettingsPatch;
pub use space_setup::SpaceSetup;
pub use space_themes::{PublishError, SpaceTheme, ThemePicture};
pub use space_video_limits::{
    MAX_VIDEO_BITRATE_KBPS, MIN_VIDEO_BITRATE_KBPS, VideoCodecPreference, VideoLimits,
    bitrate_in_range,
};
pub use space_welcome::{
    DEFAULT_WELCOME_MESSAGE, MAX_WELCOME_MESSAGE_CHARS, SpaceWelcome, render_welcome,
    welcome_message_id,
};
pub use stamp_reports::{MAX_REASON_CHARS, SCREEN_STAMP_KIND};
pub use storage::{ChannelStorage, DatabaseBytes, MAX_STORAGE_CHANNEL_ROWS, SweepStatus};
pub use tally_version::next_tally_version;
pub use thread_care::{Joined, ThreadMember, ThreadPeople};
pub use thread_listing::ThreadListItem;
pub use threads::{
    MAX_THREADS_PER_CHANNEL, OpenThreadError, OpenedThread, ThreadParent, ThreadSummary,
};
pub(crate) use timeouts::TIMEOUT_DENY;
pub use timeouts::{MAX_TIMEOUT_MS, MemberTimeout, TimeoutApplied, TimeoutError};
pub use totp::{RECOVERY_CODE_COUNT, TotpEnrolment, TotpError, TotpPolicy, TotpStatus};
pub use totp_verify::{ChallengeError, TotpChallenge, TotpProof, TotpSignIn};
pub use trial_accounts::{
    MAX_LIVE_TRIAL_ACCOUNTS, TRIAL_IDLE_MS, TRIAL_SEEN_STEP_MS, TrialSignupError,
};
pub use uplink_tests::{UPLINK_HISTORY_LEN, UplinkTest};
pub use user_notes::UserNote;
pub use users::ProfileUpdate;
pub use voice_call_events::{
    CALL_HISTORY_RETENTION_DAYS, CanvasActivity, CanvasPlacement, VoiceEvent, VoiceEventKind,
    bucket_activity,
};
pub use voice_commands::VoiceCommands;
pub use voice_rooms::NEUTRAL_ROOM_NAME;
pub use voice_sessions::{SessionScope, VOICE_SESSION_RETENTION_DAYS, VoiceSession};
pub use voice_silences::VoiceSilence;
pub use voice_transcripts::{TranscriptOutcome, TranscriptStatus, VoiceCandidate, VoiceTranscript};
pub use watch_sessions::{
    WATCH_SESSION_TTL_MS, WatchProvider, WatchSample, WatchSession, WatchSessionWrite,
    WatchWriteOutcome,
};
pub use web_app_messages::{REMOVABLE_WEB_APP_MESSAGES_SQL, WebAppMessage};
pub use webhooks::{NewWebhook, Webhook, WebhookContext};

/// Largest number of ids to bind into one `IN (...)` list, for the batched
/// reads that build a variable-length query. Well under SQLite's default
/// `SQLITE_MAX_VARIABLE_NUMBER` of 32766, with headroom for the odd extra
/// bind a query carries alongside the list (a `user_id`, say). A caller with
/// more ids than this chunks and merges rather than handing SQLite a
/// statement it refuses to prepare; see [`Store::user_profiles`] and
/// [`Store::unread_counts`].
pub(crate) const MAX_IDS_PER_QUERY: usize = 20_000;

/// Unix milliseconds, `pub(crate)` so the push trigger path (outside this
/// module) can compare a lifecycle report's age against the same clock
/// everything here is stamped with.
pub(crate) fn now_ms() -> i64 {
    use std::time::{SystemTime, UNIX_EPOCH};
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// The persistence layer over one embedded SQLite database.
#[derive(Clone)]
pub struct Store {
    /// For reading only: SQLite refuses a write on these connections.
    pool: SqlitePool,
    /// The one connection for everything that writes, first come first served; see [`pool_access`].
    writer: SqlitePool,
    folder: SqlitePool,
    loosened: loose_writes::Loosened,
    judging: pool_access::Judging,
    /// Backs [`canvas_op_clock::Store::now_ms_unique`]. `Arc`-shared so every
    /// clone of one `Store` sees the same clock, and fresh on every new
    /// `Store` - which is what makes it fresh on every process restart too,
    /// since a restart constructs a brand new one rather than reusing state
    /// that outlived the process. See that method's own doc for why a fresh,
    /// unseeded clock is the exact gap the seeding step closes.
    canvas_op_clock: Arc<canvas_op_clock::CanvasOpClock>,
    /// Seals the secrets read back later (two-factor). A bare [`Store::new`] holds a throwaway
    /// key, so a process that should keep them must call [`Store::with_data_key`].
    data_key: Arc<crate::data_key::DataKey>,
    /// Where that key came from; absent on a store that never loaded one.
    key_origin: Option<Arc<KeyOrigin>>,
    /// Where module data files live; see [`Store::modules_dir`].
    modules_dir: Option<Arc<std::path::PathBuf>>,
    /// Where profile pictures live; only the start gate reads it, to try the key on a sealed one.
    avatars_dir: Option<Arc<std::path::PathBuf>>,
    /// Bumped by every change to what modules are installed or hooked; see [`Store::module_epoch`].
    module_epoch: Arc<std::sync::atomic::AtomicU64>,
    /// Bumped after every commit that links an attachment to a message; see [`Store::attachment_link_epoch`].
    attachment_link_epoch: Arc<std::sync::atomic::AtomicU64>,
    derived_keys: Arc<deployment_identity::DerivedKeys>,
    /// See [`modules::module_senders`].
    module_senders: Arc<modules::module_senders::ModuleSenders>,
    discord_numbers: Arc<discord::ids::Numbers>,
    discord_commands: Arc<discord::commands::CommandList>,
    seen_bot_marks: Arc<messages::SeenBotMarks>,
    /// Rung by the writes that give a sleeping sweep something to do.
    pub(crate) alarms: Alarms,
}

impl Store {
    /// A store on the database `pool` is open on, with connections of its own made as that pool
    /// makes them.
    pub fn new(pool: SqlitePool) -> Self {
        let pools = pool_access::split(&pool);
        Self {
            pool: pools.readers,
            writer: pools.writer,
            folder: pools.folder,
            loosened: pools.loosened,
            judging: pool_access::Judging::default(),
            canvas_op_clock: Arc::default(),
            data_key: Arc::new(crate::data_key::DataKey::ephemeral()),
            key_origin: None,
            modules_dir: None,
            avatars_dir: None,
            module_epoch: Arc::default(),
            attachment_link_epoch: Arc::default(),
            derived_keys: Arc::default(),
            module_senders: Arc::default(),
            discord_numbers: Arc::default(),
            discord_commands: Arc::default(),
            seen_bot_marks: Arc::default(),
            alarms: Alarms::default(),
        }
    }

    /// The same store sealing secrets with `key`.
    pub fn with_data_key(mut self, key: crate::data_key::DataKey) -> Self {
        self.data_key = Arc::new(key);
        self
    }

    /// The subkeys that seal blobs at rest, derived from the data key.
    pub fn blob_keys(&self) -> crate::media::sealed_blob::BlobKeys {
        crate::media::sealed_blob::BlobKeys::derive(&self.data_key)
    }

    /// Creates a passwordless user. Used by tests and internal fixtures; the
    /// authenticated registration path is [`Store::create_account`].
    pub async fn create_user(&self, username: &str, display_name: &str) -> anyhow::Result<User> {
        let id = UserId::generate();
        let now = now_ms();
        sqlx::query!(
            "INSERT INTO users (id, username, display_name, created_at) VALUES (?, ?, ?, ?)",
            id,
            username,
            display_name,
            now
        )
        .execute(&self.writer)
        .await?;
        Ok(User {
            id,
            username: username.to_owned(),
            display_name: display_name.to_owned(),
            created_at: now,
            avatar_updated_at: None,
            banner_updated_at: None,
            status_text: None,
            pronouns: None,
            about: None,
            profile_color: None,
            profile_color_rgb: None,
            is_bot: false,
            is_webhook: false,
            imported: None,
        })
    }
}
