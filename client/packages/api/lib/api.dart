// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Typed client for the slim-m wire protocol.
///
/// The contract lives in `schema/openapi.yaml`; this package is its Dart side.
/// Two ideas run through it and are worth knowing before use:
///
/// - Identity and order are separate. A message's `id` is a client-generated
///   UUIDv7 that also makes sending idempotent; its `seq` is the server's
///   per-channel order key and the only correct sync cursor.
/// - Writes go over REST and events arrive over the WebSocket. The socket is a
///   fan-out of things that already happened durably, never the write path.
library;

export 'src/logging/app_log.dart';
export 'src/tab_locks.dart';
export 'src/web_asset_url.dart';
export 'src/logging/failure.dart';
export 'src/logging/log_redaction.dart'
    show redactText, redactContext, redactedMark;
export 'src/logging/log_scrub.dart' show notForLog, wordError;

// The extensions are named here too because `show` filters by declaration
// name: an extension's methods need its own name exported to be in scope.
export 'src/edge_route.dart'
    show
        EdgeReading,
        EdgeTrace,
        EdgeWatch,
        cloudflareColoOf,
        parseCloudflareTrace;
export 'src/client.dart'
    show
        SlimmApi,
        TrustGate,
        Bot,
        botNotConnectedCode,
        ChannelRetention,
        DbPoolStats,
        NewBot,
        NewWebhook,
        RequestClassCount,
        RouteMetric,
        ServerMetrics,
        SpaceCapacity,
        SpaceCapacityEstimate,
        SpaceRules,
        SpaceSetup,
        ChannelUpdate,
        JoinGate,
        IdentityProof,
        SlimmApiIdentityProof,
        identityProofContext,
        Webhook,
        SlimmApiAdmin,
        SlimmApiSpaceSetup,
        AdminChangeFilter,
        SlimmApiAdminAudit,
        SlimmApiDebugLogs,
        AttachmentMeta,
        SlimmApiAttachments,
        SlimmApiCallKeys,
        CallRefusal,
        SlimmApiUploadSessions,
        kUploadSessionThreshold,
        kUploadPartBytes,
        usesUploadSessions,
        SlimmApiAuth,
        SlimmApiTotp,
        SlimmApiDiagnostics,
        SlimmApiDownloadLinks,
        DownloadLink,
        SlimmApiClaimRequests,
        SlimmApiDiscordClaims,
        SlimmApiHistoryCopy,
        SlimmApiJoinChecks,
        historyCopy,
        SlimmApiDiscordImport,
        SlimmApiSlackImport,
        slackImport,
        SlimmApiExports,
        SlimmApiDirectRoute,
        SlimmApiEdge,
        SlimmApiLinkedAccounts,
        SlimmApiAppCommands,
        SlimmApiBotCommands,
        SlimmApiBotUi,
        SlimmApiBots,
        SlimmApiCanvas,
        SlimmApiCanvasComments,
        SlimmApiCanvasTiles,
        SlimmApiChannelAdmin,
        SlimmApiDms,
        SlimmApiDock,
        SlimmApiDockHostRun,
        SlimmApiEmoji,
        SlimmApiSoundboard,
        SlimmApiTts,
        SlimmApiScreenStamps,
        SlimmApiSpaceThemes,
        SlimmApiFavorites,
        SlimmApiGifs,
        SlimmApiLinkPreview,
        SlimmApiMemberModeration,
        SlimmApiMessages,
        SlimmApiReactions,
        MessagePage,
        SlimmApiMetrics,
        SlimmApiModeration,
        SlimmApiModuleCommands,
        SlimmApiModuleHooks,
        SlimmApiModuleSettings,
        SlimmApiModuleRooms,
        SlimmApiWebApps,
        SlimmApiModuleSlots,
        SlimmApiModulePermissions,
        SlimmApiNotificationSchedule,
        SlimmApiPresence,
        SlimmApiPush,
        SlimmApiRoles,
        SlimmApiCategoryPermissions,
        CategoryOverwriteSet,
        ChannelOverwriteSet,
        SlimmApiSpace,
        SlimmApiJoinGate,
        SlimmApiThreads,
        SlimmApiInteractions,
        SlimmApiUsers,
        SlimmApiVoice,
        SlimmApiVoiceCalls,
        SlimmApiCallTranscripts,
        SlimmApiVoiceRooms,
        SlimmApiWatchSession,
        SlimmApiWebhooks;
export 'src/session_end.dart' show SessionEnd;
export 'src/session_store.dart' show PeerTokens, SessionStore, SessionSync;
export 'src/connection_test.dart';
export 'src/windows_roots.dart';
export 'src/upload_source.dart';
export 'src/upload_session_ledger.dart'
    show UploadSessionLedger, UploadSessionStore;
export 'src/upload_uplink.dart'
    show
        UplinkEstimate,
        kQuickRequestBudget,
        kSingleRequestBudget,
        kSingleRequestMax,
        kUploadSessionFloor,
        quickRequestLimit,
        singleRequestLimit;
export 'src/uuid_v7.dart';
export 'src/events_tallies.dart';
export 'src/events.dart'
    show
        CanvasCleared,
        CanvasCursorMoved,
        CanvasMediaSlotChanged,
        CanvasObjectLockChanged,
        CanvasCommentChanged,
        CanvasCommentAction,
        CanvasTileSceneChanged,
        CanvasViewerChanged,
        CanvasObjectEdited,
        CanvasObjectMoved,
        CanvasObjectReordered,
        CanvasObjectPlaced,
        CanvasObjectsRemoved,
        CanvasObjectsRestored,
        CanvasStrokePreview,
        CanvasScreenAnnotation,
        CanvasMediaSlotPreview,
        CanvasObjectPreview,
        CanvasView,
        CallRinging,
        CallRingEnded,
        CategoryChanged,
        BlocksChanged,
        AccountNotificationsChanged,
        CategoryMuteChanged,
        SpaceSettingsChanged,
        ModulesChanged,
        ImportedPeopleChanged,
        SpaceThemesChanged,
        EmojiChanged,
        DmChanged,
        WebhooksChanged,
        ChannelCreated,
        ChannelDeleted,
        ChannelUpdated,
        ParseResyncThrottle,
        EventConnection,
        EventConnectionRefused,
        ErrorEvent,
        HelloEvent,
        MemberJoined,
        MemberRemoved,
        MemberRestored,
        MemberRoleChanged,
        JoinGateChanged,
        JoinRequestsChanged,
        MemberTimeoutChanged,
        VoiceSilenceChanged,
        MessageCreated,
        MessageDeleted,
        InteractionAnswered,
        InteractionForm,
        MessageComponentsChanged,
        MessageEmbedsChanged,
        MessageAttachmentsChanged,
        MessageLinkPreviewsRemoved,
        MessageVoiceTranscript,
        MessageEphemeral,
        MessageEdited,
        MessagePinned,
        MessageUnpinned,
        NewDeviceSignIn,
        NotificationOverrideChanged,
        OverwriteChanged,
        OwnerChanged,
        PollVoted,
        PongEvent,
        PresenceChanged,
        ProfileChanged,
        BotUiChanged,
        ReactionsChanged,
        ReadStateChanged,
        CodeRunChanged,
        CodeRunsCleared,
        AdminAlertsChanged,
        ReportsChanged,
        RoleChanged,
        ServerEvent,
        ThreadUpdated,
        TypingStarted,
        TypingStopped,
        VoiceActivityChanged,
        VoiceCallAudioChanged,
        ModuleRoomChanged,
        CallKeysChanged,
        CallTranscriptChanged,
        CallTranscriptLineAdded,
        CallTranscriptMarkChanged,
        VoiceActivity,
        VoiceMoved,
        VoiceNotice,
        VoiceRemoved,
        VoiceRemovalReason,
        SoundboardPlayed,
        TtsFailed,
        VoiceCommandHeard,
        VoiceCommandConfirm,
        VoiceCommandCandidate,
        VoiceCommandAction,
        VoiceParticipantJoined,
        VoiceParticipantLeft,
        VoiceScreenShareChanged,
        WatchTick,
        protocolVersion;
export 'src/exceptions.dart';
export 'src/limits.dart'
    show
        InputLimits,
        kMessageMaxChars,
        kPasswordMinChars,
        kUserNoteMaxChars,
        usernameCharacters;
export 'src/events_call_keys.dart'
    show
        CallCardAdded,
        CallCardGone,
        CallKeptOut,
        CallKeyNews,
        CallKeySent,
        CallKeyWanted;
export 'src/models.dart';
export 'src/name_match.dart';
export 'src/text_marks.dart'
    show capCombiningMarks, foldMarks, inCodeRanges, kMaxMarksPerBase;
