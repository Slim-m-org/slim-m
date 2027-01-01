// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a server says about itself before anyone signs in: its build, the
/// protocol it speaks, what it can do, and the identity a client pins.
library;

import 'models_identity.dart';
import 'models_join_checks.dart';
import 'models_server_logs.dart';
import 'models_space_video_limits.dart';

/// What a server says about the safety tools slim-m's model depends on.
///
/// [unknown] is not [missing]. A server too old to advertise anything has not
/// said it has no report or block; accusing it of that would be a lie the
/// client made up, and the two states read differently to the user for that
/// reason.
enum SafetyTools { present, missing, unknown }

/// The two capabilities slim-m's safety model is made of. Reporting is how a
/// person reaches a human; blocking is what they can do without one.
const safetyCapabilities = <String>['report', 'block'];

/// What a server that bots written for Discord can connect to names in `Version.capabilities`.
const String discordApi = 'discord_api';

/// The server's identity and negotiated protocol version.
class Version {
  const Version({
    required this.name,
    required this.version,
    required this.protocol,
    this.spaceName,
    this.spaceDescription,
    this.pushEnabled,
    this.pushPending = false,
    this.inviteRequired,
    this.claimed,
    this.gifSearchEnabled,
    this.iconUpdatedAt,
    this.linkPreviewsEnabled,
    this.discordLinkEnabled,
    this.slackLinkEnabled,
    this.steamLinkEnabled,
    this.managed = false,
    this.ownerResetUrl,
    this.voiceEnabled = true,
    this.readOnly = false,
    this.claimTokenRequired = false,
    this.joinChecks,
    this.screenShareMaxHeight,
    this.videoLimits = const SpaceVideoLimits(),
    this.strongNoiseSuppression = false,
    this.soundboardEnabled,
    this.raisedHandsEnabled,
    this.membersCanInvite = false,
    this.trialAccounts = false,
    this.hideBotsInMemberList = false,
    this.moduleMemberBadges = false,
    this.moduleProfileSections = true,
    this.transcribeVoiceMessages = true,
    this.debugLogging = ServerLogMode.off,
    this.canvasScopedClear,
    this.canvasEdges = false,
    this.canvasFrames = false,
    this.canvasNoteStyle = false,
    this.canvasChannels = false,
    this.pollMaxOptions,
    this.maxAttachmentBytes,
    this.capabilities,
    this.identity,
    this.minClientVersion,
    this.buildId,
  });

  /// The product, always "slim-m"; [displayName] is what a member sees.
  final String name;
  final String version;
  final int protocol;

  /// The name an admin gave this Space; null from a server too old to have one.
  final String? spaceName;

  /// What the admin wrote about this Space; null when there is none.
  final String? spaceDescription;

  /// The Space's name, falling back to the product on an older server.
  String get displayName => spaceName ?? name;

  /// Whether the server can deliver push notifications at all. Null on
  /// servers too old to report it, which is "unknown", not "no": warning
  /// someone off a server that actually has push would be worse than
  /// staying quiet.
  final bool? pushEnabled;

  /// Whether the server is getting its push relay key right now, so
  /// [pushEnabled] may turn true within seconds.
  final bool pushPending;

  /// Whether creating an account here needs an invite code. Null on servers
  /// older than 0.14.2, which is "unknown": the sign-up screen stays quiet
  /// rather than promising either way.
  final bool? inviteRequired;

  /// Whether the first account has registered. False means the next
  /// registration claims the deployment as its admin. Null on a server older
  /// than this field, which is "unknown": the client treats it as claimed and
  /// opens on sign-in.
  final bool? claimed;

  /// Whether this deployment can search and attach GIFs at all. Null on a
  /// server too old to report it, and a client treats that the same as
  /// `false`: unlike push or invites there is nothing to warn anyone about
  /// either way, so the picker is simply absent - no button, no request.
  final bool? gifSearchEnabled;

  /// When the space icon was set, or null for none.
  final int? iconUpdatedAt;

  /// Whether this deployment unfurls pasted links into preview cards. Null on
  /// a server too old to report it, and a client treats that the same as
  /// `false`: the same "no button, no request" fallback [gifSearchEnabled]
  /// gets, for the same reason.
  final bool? linkPreviewsEnabled;

  /// Whether members can link a Discord account here; null on older servers,
  /// read as false.
  final bool? discordLinkEnabled;

  /// Whether members can link Slack here; null on older servers, read as false.
  final bool? slackLinkEnabled;

  /// Whether members can link Steam here; null on older servers, read as false.
  final bool? steamLinkEnabled;

  /// Whether somebody else runs the server's machine, so hints only an operator can act on are left out.
  final bool managed;

  /// The host's page where the owner gets back in without a password. Null where it has none.
  final String? ownerResetUrl;

  /// Whether calls work here; a server too old to say is taken to have them.
  final bool voiceEnabled;

  /// Whether everything can be read and nothing changed for now.
  final bool readOnly;

  /// Whether registering needs the operator's claim token, because nobody owns the server yet.
  final bool claimTokenRequired;

  /// What a new account has to expect here. Null on an older server, which has the rules alone and no `/join` routes.
  final JoinChecksAhead? joinChecks;

  /// The tallest resolution a screen share may publish at. Null on servers
  /// older than this field, which a client must treat as no ceiling: this
  /// rides on `/version`, unauthenticated, so every client can cap its own
  /// screen-share capture before starting a share, not only one that could
  /// reach the MANAGE_SERVER-gated `GET /space/screen-share`.
  final int? screenShareMaxHeight;

  /// The space's codec preference and bitrate cap for outgoing video; automatic
  /// on a server older than these fields. On `/version` so every sender reads it.
  final SpaceVideoLimits videoLimits;

  /// Whether members' microphones use the stronger noise suppression when
  /// they leave Voice settings on "Space default". False on a server older
  /// than this field.
  final bool strongNoiseSuppression;

  /// Whether calls here have a soundboard; null from a server older than the switch, where they always do.
  final bool? soundboardEnabled;

  /// Whether the Space lets people raise a hand in calls; null from a server older than the switch.
  final bool? raisedHandsEnabled;

  /// Whether any member may create invites; absent on older servers.
  final bool membersCanInvite;

  /// Whether the space lets an invite create passwordless trial accounts; absent on older servers.
  final bool trialAccounts;

  /// Whether the member list leaves bots out; absent on older servers, which list them.
  final bool hideBotsInMemberList;

  /// Whether module badges show beside names in the member list; an admin's Space-wide choice.
  final bool moduleMemberBadges;

  /// Whether module sections show on profile cards; an admin's Space-wide choice.
  final bool moduleProfileSections;

  /// Whether voice messages show their transcripts; true on an older server, which strips hidden ones itself.
  final bool transcribeVoiceMessages;

  /// The space's server log mode; the app keeps a longer debug log of its own while it is not off.
  final ServerLogMode debugLogging;

  /// Whether the canvas accepts a scoped clear. Null on a server older than this field, which [supportsPartialClear] answers from the version number.
  final bool? canvasScopedClear;

  /// Whether the canvas accepts `edge` objects; false on a server older than this field, so the Connect tool stays hidden.
  final bool canvasEdges;

  /// Whether the canvas accepts `frame` objects; false on a server older than this field, so the Frame tool stays hidden.
  final bool canvasFrames;

  /// Whether a note edit merges its props, so the note style bar can send one key; false on an older server, which replaces them.
  final bool canvasNoteStyle;

  /// Whether the server accepts the `canvas` kind and the two channel toggles; false on an older server.
  final bool canvasChannels;

  /// The most options a poll may have, on a server whose polls also take several votes. Null on an older one: four options, one vote each.
  final int? pollMaxOptions;

  /// The largest single attachment the server accepts, in bytes. Null on a
  /// server older than this field, which a client treats as no known limit
  /// and lets the server refuse.
  final int? maxAttachmentBytes;

  /// The optional features the server serves, by name. Null on servers older
  /// than 0.17.0, which is "unknown", not "none".
  final List<String>? capabilities;

  /// The server's trust-on-first-use identity. Null on servers too old to
  /// report it, the same "unknown" treatment [pushEnabled] gets.
  final ServerIdentity? identity;

  /// The oldest client this deployment still serves, as `X.Y.Z`, or null for
  /// no floor - which is the default, and what every server older than this
  /// field reports by saying nothing. A client below it should stop and
  /// offer to update rather than run against a server it cannot speak to;
  /// see decision 0025.
  final String? minClientVersion;

  /// Short git SHA the server was built from. Null for a build without one or
  /// a server older than this field.
  final String? buildId;

  /// Whether this server offers reporting and blocking at all.
  SafetyTools get safetyTools {
    if (capabilities == null) return SafetyTools.unknown;
    return missingSafetyTools.isEmpty
        ? SafetyTools.present
        : SafetyTools.missing;
  }

  /// The names in [safetyCapabilities] this server does not advertise, in that
  /// list's order. Also empty on a server that advertised nothing at all, so
  /// read [safetyTools] before this to tell those apart.
  List<String> get missingSafetyTools {
    final advertised = capabilities;
    if (advertised == null) return const [];
    return safetyCapabilities
        .where((name) => !advertised.contains(name))
        .toList(growable: false);
  }

  /// Whether viewers can stamp emoji and pictures on a share, and the board
  /// takes the `emoji` object kind (decision 0121). False on older servers.
  bool get supportsScreenStamps =>
      capabilities?.contains('screen_stamps') ?? false;

  /// Whether people in a call can raise a hand. False on older servers and where the Space switched hands off.
  bool get supportsRaisedHands =>
      (raisedHandsEnabled ?? true) &&
      (capabilities?.contains('raised_hands') ?? false);

  /// Whether the server reports who is viewing a board. False on older servers.
  bool get supportsCanvasViewers =>
      capabilities?.contains('canvas_viewers') ?? false;

  /// Whether a canvas can be exported to a canvas channel. False on older servers.
  bool get supportsCanvasExport =>
      capabilities?.contains('canvas_export') ?? false;

  /// Whether canvas objects take comment threads. False on older servers.
  bool get supportsCanvasComments =>
      capabilities?.contains('canvas_comments') ?? false;

  /// Whether the audit log takes filters. False on older servers, which ignore them.
  bool get supportsAuditLogFilters =>
      capabilities?.contains('audit_log_filters') ?? false;

  /// Whether a removal can let the member come back. An older server ignores the field and bans, so never send it there.
  bool get supportsMemberKick => capabilities?.contains('member_kick') ?? false;

  /// Whether a shared theme's picture may carry `focus`, `panelDim` and `fade`. An older server refuses them, so leave them out there.
  bool get supportsThemePlacement =>
      capabilities?.contains('theme_picture_placement') ?? false;

  /// Whether `POST /auth/username/check` exists. False on older servers.
  bool get usernameCheck => capabilities?.contains('username_check') ?? false;

  /// Whether this server supports partial (scoped) clear ops on the canvas.
  /// The server says so itself; one that predates the field is judged by its version, 0.98.0 being where the op arrived.
  bool get supportsPartialClear {
    final advertised = canvasScopedClear;
    if (advertised != null) return advertised;
    final numbers = _parseVersion(version);
    if (numbers == null) return false;
    const floor = [0, 98, 0];
    for (var i = 0; i < 3; i++) {
      if (numbers[i] != floor[i]) return numbers[i] > floor[i];
    }
    return true;
  }

  factory Version.fromJson(Map<String, dynamic> json) => Version(
        name: json['name'] as String,
        spaceName: json['space_name'] as String?,
        spaceDescription: json['space_description'] as String?,
        version: json['version'] as String,
        protocol: json['protocol'] as int,
        pushEnabled: json['push_enabled'] as bool?,
        pushPending: json['push_pending'] as bool? ?? false,
        inviteRequired: json['invite_required'] as bool?,
        claimed: json['claimed'] as bool?,
        gifSearchEnabled: json['gif_search_enabled'] as bool?,
        iconUpdatedAt: json['icon_updated_at'] as int?,
        linkPreviewsEnabled: json['link_previews_enabled'] as bool?,
        discordLinkEnabled: json['discord_link_enabled'] as bool?,
        slackLinkEnabled: json['slack_link_enabled'] as bool?,
        steamLinkEnabled: json['steam_link_enabled'] as bool?,
        managed: json['managed'] as bool? ?? false,
        voiceEnabled: json['voice_enabled'] as bool? ?? true,
        readOnly: json['read_only'] as bool? ?? false,
        ownerResetUrl: json['owner_reset_url'] as String?,
        claimTokenRequired: json['claim_token_required'] as bool? ?? false,
        joinChecks: switch (json['join_checks']) {
          final Map<String, dynamic> ahead => JoinChecksAhead.fromJson(ahead),
          _ => null,
        },
        screenShareMaxHeight: json['screen_share_max_height'] as int?,
        videoLimits: SpaceVideoLimits(
          codec: json['video_codec_preference'] as String? ?? 'auto',
          maxBitrateKbps: json['video_max_bitrate_kbps'] as int? ?? 0,
        ),
        strongNoiseSuppression:
            json['strong_noise_suppression'] as bool? ?? false,
        soundboardEnabled: json['soundboard_enabled'] as bool?,
        raisedHandsEnabled: json['raised_hands_enabled'] as bool?,
        membersCanInvite: json['members_can_invite'] as bool? ?? false,
        trialAccounts: json['trial_accounts'] as bool? ?? false,
        hideBotsInMemberList:
            json['hide_bots_in_member_list'] as bool? ?? false,
        moduleMemberBadges: json['module_member_badges'] as bool? ?? false,
        moduleProfileSections: json['module_profile_sections'] as bool? ?? true,
        transcribeVoiceMessages:
            json['transcribe_voice_messages'] as bool? ?? true,
        debugLogging: ServerLogMode.parse(json['debug_logging'] as String?),
        canvasScopedClear: json['canvas_scoped_clear'] as bool?,
        canvasEdges: json['canvas_edges'] as bool? ?? false,
        canvasFrames: json['canvas_frames'] as bool? ?? false,
        canvasNoteStyle: json['canvas_note_style'] as bool? ?? false,
        canvasChannels: json['canvas_channels'] as bool? ?? false,
        pollMaxOptions: json['poll_max_options'] as int?,
        // A non-list here is a foreign or broken server, which is unknown
        // rather than a reason to crash sign-in.
        maxAttachmentBytes: json['max_attachment_bytes'] as int?,
        capabilities: switch (json['capabilities']) {
          final List<dynamic> names => names.whereType<String>().toList(
                growable: false,
              ),
          _ => null,
        },
        identity: json['identity'] == null
            ? null
            : ServerIdentity.fromJson(json['identity'] as Map<String, dynamic>),
        minClientVersion: json['min_client_version'] as String?,
        buildId: json['build_id'] as String?,
      );
}

List<int>? _parseVersion(String raw) {
  final parts = raw.split(RegExp('[-+]')).first.split('.');
  if (parts.length != 3) return null;
  final numbers = <int>[];
  for (final part in parts) {
    final value = int.tryParse(part);
    if (value == null) return null;
    numbers.add(value);
  }
  return numbers;
}
