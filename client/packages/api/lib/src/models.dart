// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Wire types, mirroring the schemas in `schema/openapi.yaml`.
///
/// Hand-written rather than generated, and deliberately so: nothing here is
/// checked against the schema by any test. The route surface is gated
/// (`crates/slimm-server/tests/it_infra/openapi_contract.rs`), but field names,
/// nullability, and status codes are not, on any of the three sides. A field
/// renamed on the server and not here fails at runtime, as a null where a value
/// was expected, so treat the schema as the record and change both together.
library;

// Split for the line budget; each is exported here so importing this one file
// still surfaces every model, as if they had all been written in one place.
export 'models_admin.dart';
export 'models_space_afk.dart';
export 'models_space_video_limits.dart';
export 'models_app_surface.dart';
export 'models_app_commands.dart';
export 'models_bot_commands.dart';
export 'models_bot_ui.dart';
export 'models_watch_session.dart';
export 'models_call_keys.dart';
export 'models_call_record.dart';
export 'models_voice.dart';
export 'models_voice_calls.dart';
export 'models_call_stats.dart';
export 'models_call_transcript.dart';
export 'models_transcript_mark.dart';
export 'models_attachments.dart';
export 'models_dms.dart';
export 'models_read_states.dart';
export 'models_dock.dart';
export 'models_dock_changelog.dart';
export 'models_dock_connector.dart';
export 'models_dock_host_run.dart';
export 'models_dock_installed.dart';
export 'models_dock_runtime.dart';
export 'models_dock_activity.dart';
export 'models_dock_platform.dart';
export 'models_module_hooks.dart';
export 'models_bot_form.dart';
export 'models_components.dart';
export 'models_layout.dart';
export 'models_embeds.dart';
export 'models_emoji.dart';
export 'models_soundboard.dart';
export 'models_screen_stamps.dart';
export 'models_space_theme.dart';
export 'models_claim_requests.dart';
export 'models_discord_claim.dart';
export 'models_discord_import.dart';
export 'models_slack_import.dart';
export 'models_exports.dart';
export 'models_forwards.dart';
export 'models_favorites.dart';
export 'models_gifs.dart';
export 'models_identity.dart';
export 'models_link_preview.dart';
export 'models_admin_audit.dart';
export 'models_debug_logs.dart';
export 'models_server_logs.dart';
export 'models_linked_account.dart';
export 'models_moderation.dart';
export 'models_moderation_history.dart';
export 'models_canvas.dart';
export 'models_canvas_comments.dart';
export 'models_canvas_export.dart';
export 'models_canvas_tiles.dart';
export 'models_canvas_ops.dart';
export 'models_channel.dart';
export 'models_code_runs.dart';
export 'models_channel_notification_override.dart';
export 'models_voice_notification.dart';
export 'models_message_history.dart';
export 'models_message_ops.dart';
export 'models_module_commands.dart';
export 'models_module_rooms.dart';
export 'models_web_apps.dart';
export 'models_module_settings.dart';
export 'models_module_slots.dart';
export 'models_notification_preference.dart';
export 'models_notification_schedule.dart';
export 'models_pins.dart';
export 'models_polls.dart';
export 'models_presence.dart';
export 'models_reactions.dart';
export 'models_role_preview.dart';
export 'models_roles.dart';
export 'models_space.dart';
export 'models_space_analytics.dart';
export 'models_data_key.dart';
export 'models_uplink_test.dart';
export 'models_saved.dart';
export 'models_uploads.dart';
export 'models_users.dart';
export 'models_via_module.dart';
export 'models_totp.dart';
export 'models_join_checks.dart';
export 'models_version.dart';

// Message needs these in scope here, which only `import` grants; the exports
// above are what re-surface them to callers of this file.
import 'models_app_commands.dart';
import 'models_app_surface.dart';
import 'models_call_record.dart';
import 'models_attachments.dart';
import 'models_code_runs.dart';
import 'models_components.dart';
import 'models_layout.dart';
import 'models_embeds.dart';
import 'models_forwards.dart';
import 'models_polls.dart';
import 'models_reactions.dart';
import 'models_via_module.dart';
import 'text_marks.dart';

/// A session's credentials. The tokens are secrets: never log this.
class TokenPair {
  const TokenPair({
    required this.userId,
    required this.accessToken,
    required this.refreshToken,
    required this.accessExpiresAt,
  });

  final String userId;
  final String accessToken;
  final String refreshToken;

  /// Unix milliseconds at which [accessToken] stops working.
  final int accessExpiresAt;

  /// Whether this pair still holds a refresh token, which a web tab only does for a pair stored before the cookie.
  bool get carriesRefreshToken => refreshToken.isNotEmpty;

  factory TokenPair.fromJson(Map<String, dynamic> json) => TokenPair(
        userId: json['user_id'] as String,
        accessToken: json['access_token'] as String,
        // Absent for a web client, whose refresh token is in an HttpOnly cookie.
        refreshToken: json['refresh_token'] as String? ?? '',
        accessExpiresAt: json['access_expires_at'] as int,
      );

  /// What a web tab keeps between loads: who it is signed in as, and nothing it could sign in with.
  ///
  /// The empty access token fails the first call, which refreshes through the cookie.
  factory TokenPair.signedInHint(String userId) => TokenPair(
        userId: userId,
        accessToken: '',
        refreshToken: '',
        accessExpiresAt: 0,
      );

  /// Reads either a full stored pair or a web tab's [toHintJson].
  factory TokenPair.fromStoredJson(Map<String, dynamic> json) => TokenPair(
        userId: json['user_id'] as String,
        accessToken: json['access_token'] as String? ?? '',
        refreshToken: json['refresh_token'] as String? ?? '',
        accessExpiresAt: json['access_expires_at'] as int? ?? 0,
      );

  /// The same session with its refresh token dropped, for one whose legacy token is known to be spent.
  TokenPair withoutRefreshToken() => TokenPair(
        userId: userId,
        accessToken: accessToken,
        refreshToken: '',
        accessExpiresAt: accessExpiresAt,
      );

  /// A peer tab's announcement: the access fields only, whatever else the message carries.
  factory TokenPair.fromAccessJson(Map<String, dynamic> json) => TokenPair(
        userId: json['user_id'] as String,
        accessToken: json['access_token'] as String? ?? '',
        refreshToken: '',
        accessExpiresAt: json['access_expires_at'] as int? ?? 0,
      );

  /// Whether [other] holds the very refresh token this pair does.
  bool matchesRefreshToken(TokenPair other) =>
      refreshToken.isNotEmpty && refreshToken == other.refreshToken;

  /// Whether this pair holds an access token to present.
  bool get hasAccessToken => accessToken.isNotEmpty;

  /// What one tab tells the others after a rotation: the access token, never a refresh token.
  Map<String, dynamic> toAccessJson() => {
        'user_id': userId,
        'access_token': accessToken,
        'access_expires_at': accessExpiresAt,
      };

  /// The part of a session safe to keep where page script can read it: whose it is, and until when it was last renewed.
  Map<String, dynamic> toHintJson() => {
        'user_id': userId,
        'access_expires_at': accessExpiresAt,
      };

  /// For persisting the session locally, in a platform key store rather than
  /// a log or anywhere else these secrets could linger in plain text.
  Map<String, dynamic> toJson() => {
        'user_id': userId,
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'access_expires_at': accessExpiresAt,
      };

  /// Deliberately hides the secrets, so an accidental interpolation into a log
  /// cannot leak a working credential.
  @override
  String toString() =>
      'TokenPair(userId: $userId, expiresAt: $accessExpiresAt)';
}

/// A single-use ticket that opens a WebSocket.
class Ticket {
  const Ticket({required this.ticket, required this.expiresAt});

  final String ticket;
  final int expiresAt;

  factory Ticket.fromJson(Map<String, dynamic> json) => Ticket(
        ticket: json['ticket'] as String,
        expiresAt: json['expires_at'] as int,
      );

  @override
  String toString() => 'Ticket(expiresAt: $expiresAt)';
}

/// A message. [id] is the client-generated identity and idempotency key; [seq]
/// is the server's per-channel order key and the sync cursor. They are separate
/// on purpose and must not be conflated.
class Message {
  const Message({
    required this.id,
    required this.channelId,
    required this.authorId,
    required this.authorDisplayName,
    required this.seq,
    required this.content,
    required this.createdAt,
    required this.editedAt,
    this.replyToId,
    this.threadChannelId,
    this.threadReplyCount,
    this.threadLastReplyAt,
    this.threadUnreadCount,
    // Empty is the honest default and the common case; requiring these at
    // every construction site bought no safety and broke every caller.
    this.reactions = const [],
    this.attachments = const [],
    this.codeRuns = const [],
    this.poll,
    this.appSurface,
    this.call,
    this.forwarded,
    this.mentionsMe = false,
    this.silent = false,
    this.linkPreviewsRemoved = false,
    this.matchedAttachmentId,
    this.threadParentChannelId,
    this.embeds = const [],
    this.webhookUsername,
    this.webhookAvatarToken,
    this.viaModule,
    this.viaCommand,
    this.repostOfAuthorId,
    this.deleted = false,
    this.components = const [],
    this.layout = const [],
  });

  final String id;
  final String channelId;

  /// Null once the author's account has been deleted.
  final String? authorId;

  /// The author's display name, sent with the message so a channel does not
  /// need a lookup per distinct sender. Null for the same reason [authorId]
  /// is: the account was anonymized and there is no name left to show.
  final String? authorDisplayName;
  final int seq;
  final String content;
  final int createdAt;
  final int? editedAt;

  /// The message this one replies to, or null. Only ever the id: resolve the
  /// parent's own content, author and liveness by looking that id up locally
  /// like any other message, never trust a cached copy of them here - there
  /// is none, on purpose, so a later edit or delete of the parent is never
  /// something this row could go stale about.
  final String? replyToId;

  /// The thread opened from this message, or null if none has been started
  /// yet. Open (or reuse) it with [SlimmApiThreads.openThread].
  final String? threadChannelId;

  /// Undeleted replies in this message's thread, or null exactly when
  /// [threadChannelId] is null. Can be zero: opening a thread creates its
  /// channel before the first reply lands in it, so a caller rendering a
  /// reply-count affordance must check for a positive count, not merely a
  /// non-null [threadChannelId].
  final int? threadReplyCount;

  /// When the thread's newest undeleted reply was sent, unix milliseconds,
  /// or null when [threadReplyCount] is null or zero.
  final int? threadLastReplyAt;

  /// How many of the thread's live messages the caller has not yet read, or
  /// null exactly when [threadChannelId] is null - same convention as the
  /// other two thread fields. Genuinely 0 for a thread the caller has fully
  /// read, never omitted the way an unstarted thread's fields are.
  final int? threadUnreadCount;

  /// Reaction summaries, one entry per distinct emoji, with `reacted` set
  /// from the calling user's point of view. Always present: an empty list
  /// means no reactions, never that the server omitted them.
  final List<ReactionSummary> reactions;

  /// The poll this message carries, if it is a poll message. Null both for an
  /// ordinary message and for a key the server omitted, so an older server
  /// that never heard of polls parses identically to one that just has none
  /// here.
  final Poll? poll;

  /// The app this message launches, or null when it launches none. Null both
  /// for an ordinary message and for a key an older server omitted, so it
  /// parses identically either way. Fixed once the message exists, like [poll];
  /// the surface's live state rides [codeRuns] at block 0.
  final AppSurface? appSurface;

  /// The call this message records, or null on an ordinary message. A call
  /// message's own [content] is always empty: what to say about a call
  /// depends on which side is reading it, so the wording is the client's.
  final CallRecord? call;

  /// Attachments riding on this message, in display order. Always present:
  /// an empty list means none, never that the server omitted them. Unlike
  /// [reactions] and [poll], a freshly sent message can carry these
  /// immediately, since they are uploaded before the send and only
  /// referenced by it.
  final List<Attachment> attachments;

  /// The shared result of each fenced code block that has been run in this
  /// message, one entry per block that has a run. Always present: an empty
  /// list means none. Everyone viewing the message sees the same list; a
  /// re-run replaces its block's entry.
  final List<CodeRun> codeRuns;

  /// What this message forwards, or null when it forwards nothing.
  ///
  /// [content] is the sender's own note alongside it and is often empty; the
  /// thing being forwarded is in here and is never mixed into that text.
  final ForwardedMessage? forwarded;

  /// Whether this message mentions the caller - by name, by a role they
  /// hold, or by @everyone/@here. Per-viewer exactly like a reaction's
  /// `reacted`; always false on the sender's own send or edit response.
  /// Never persisted locally: it only ever drives the channel rail's own
  /// mention cursor at the moment a message is applied - see
  /// `MessageStore.applyMessage`.
  final bool mentionsMe;

  /// Sent to mention nobody, said on the live create frame alone.
  final bool silent;

  /// The author or a moderator removed this message's link-preview cards. Set
  /// on reads; a live create or edit frame says false, so a receiver ORs it
  /// in (`MessageExtras`, the local cache) and the `message.link_previews_removed`
  /// frame carries the change.
  final bool linkPreviewsRemoved;

  /// On a search result found only through an attachment's extracted text, that
  /// attachment's id. Null on every other message.
  final String? matchedAttachmentId;

  /// On a search result posted inside a thread, the channel the thread hangs
  /// off; [channelId] is then the thread's own. Null on every other message.
  final String? threadParentChannelId;

  /// Structured content a webhook or a bot attached; fixed once the message
  /// exists, like [attachments]. Always present, empty when there is none.
  final List<Embed> embeds;

  /// A webhook post's own `username` label, null on every other message. Shown
  /// beside the webhook badge, never in place of it.
  final String? webhookUsername;

  /// The picture a webhook post has of its own, redeemed like an embed's.
  /// Shown beside the webhook badge, never in place of it.
  final String? webhookAvatarToken;

  /// The module that posted this message, null on every other one.
  final ViaModule? viaModule;

  /// The command this bot message answers, null on every other one.
  final ViaCommand? viaCommand;

  /// The member whose words a bot re-posted here, null on every other message. A
  /// viewer who blocked that member hides the message as they hide the member's own.
  final String? repostOfAuthorId;

  /// On the answer to a send: nobody can read the message, because it was deleted since or
  /// because its text was a command and went to a bot.
  final bool deleted;

  /// Buttons a bot attached, in rows. A bot can replace them later, so a live
  /// `message.components` frame, not this field on an edit, is what changes
  /// them; `message.embeds` does the same for embeds.
  final List<ComponentRow> components;

  /// The message as its bot laid it out, drawn instead of [content], [embeds]
  /// and [components]. Empty when it did not.
  final List<LayoutPiece> layout;

  factory Message.fromJson(Map<String, dynamic> json) => Message(
        id: json['id'] as String,
        channelId: json['channel_id'] as String,
        authorId: json['author_id'] as String?,
        authorDisplayName: switch (json['author_display_name']) {
          final String name => capCombiningMarks(name),
          _ => null,
        },
        seq: json['seq'] as int,
        content: json['content'] as String,
        createdAt: json['created_at'] as int,
        editedAt: json['edited_at'] as int?,
        replyToId: json['reply_to_id'] as String?,
        threadChannelId: json['thread_channel_id'] as String?,
        threadReplyCount: json['thread_reply_count'] as int?,
        threadLastReplyAt: json['thread_last_reply_at'] as int?,
        threadUnreadCount: json['thread_unread_count'] as int?,
        // Not in the schema's `required` list despite its description promising
        // it is always sent; empty beats crashing on a conformant response.
        reactions: (json['reactions'] as List<dynamic>?)
                ?.map(
                    (r) => ReactionSummary.fromJson(r as Map<String, dynamic>))
                .toList(growable: false) ??
            const [],
        poll: json['poll'] == null
            ? null
            : Poll.fromJson(json['poll'] as Map<String, dynamic>),
        appSurface: json['app_surface'] == null
            ? null
            : AppSurface.fromJson(json['app_surface'] as Map<String, dynamic>),
        call: json['call'] == null
            ? null
            : CallRecord.fromJson(json['call'] as Map<String, dynamic>),
        attachments: (json['attachments'] as List<dynamic>?)
                ?.map((a) => Attachment.fromJson(a as Map<String, dynamic>))
                .toList(growable: false) ??
            const [],
        codeRuns: (json['code_runs'] as List<dynamic>?)
                ?.map((r) => CodeRun.fromJson(r as Map<String, dynamic>))
                .toList(growable: false) ??
            const [],
        forwarded: json['forwarded'] == null
            ? null
            : ForwardedMessage.fromJson(
                json['forwarded'] as Map<String, dynamic>),
        // Not in the schema's `required` list either, the same tolerance `reactions` above already needs.
        mentionsMe: json['mentions_me'] as bool? ?? false,
        silent: json['silent'] == true,
        linkPreviewsRemoved: json['link_previews_removed'] as bool? ?? false,
        matchedAttachmentId: json['matched_attachment_id'] as String?,
        threadParentChannelId: json['thread_parent_channel_id'] as String?,
        embeds: (json['embeds'] as List<dynamic>?)
                ?.map((e) => Embed.fromJson(e as Map<String, dynamic>))
                .toList(growable: false) ??
            const [],
        webhookUsername: json['webhook_username'] as String?,
        webhookAvatarToken: json['webhook_avatar_token'] as String?,
        viaModule: json['via_module'] == null
            ? null
            : ViaModule.fromJson(json['via_module'] as Map<String, dynamic>),
        viaCommand: switch (json['via_command']) {
          final Map<String, dynamic> used => ViaCommand.fromJson(used),
          _ => null,
        },
        repostOfAuthorId: json['repost_of_author_id'] as String?,
        deleted: json['deleted'] == true,
        components: ComponentRow.listFromJson(json['components']),
        layout: LayoutPiece.listFromJson(json['layout']),
      );
}

/// A device signed in to the account.
class Device {
  const Device({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.lastSeenAt,
    required this.isCurrent,
    this.clientKind,
    this.clientVersion,
    this.signedInAt,
  });

  final String id;
  final String name;

  /// When this install first signed in; signing in again keeps it.
  final int createdAt;

  /// When the current session began, or null from a server older than this field.
  final int? signedInAt;
  final int? lastSeenAt;

  /// A coarse client kind ("ios"/"android"/"desktop"/"web"), or null for a
  /// session opened before this field existed.
  final String? clientKind;

  /// The app version that opened this session, or null; same absence rule as
  /// [clientKind].
  final String? clientVersion;

  /// True for the device making the request, so the UI can label it and warn
  /// before someone signs themselves out.
  final bool isCurrent;

  factory Device.fromJson(Map<String, dynamic> json) => Device(
        id: json['id'] as String,
        name: json['name'] as String,
        createdAt: json['created_at'] as int,
        signedInAt: json['signed_in_at'] as int?,
        lastSeenAt: json['last_seen_at'] as int?,
        clientKind: json['client_kind'] as String?,
        clientVersion: json['client_version'] as String?,
        isCurrent: json['is_current'] as bool,
      );
}

/// The caller's own private note about another account. Caller-private,
/// always: this is never the subject's own view of anything, only what the
/// caller themselves wrote down about them.
///
/// `body` and `updatedAt` are both null together, meaning the caller has
/// left no note about that subject - the same all-null shape a fresh account
/// gets, so this cannot be used to tell "no note yet" apart from anything
/// else about the subject.
class UserNote {
  const UserNote({required this.body, required this.updatedAt});

  final String? body;
  final int? updatedAt;

  factory UserNote.fromJson(Map<String, dynamic> json) => UserNote(
        body: json['body'] as String?,
        updatedAt: json['updated_at'] as int?,
      );
}
