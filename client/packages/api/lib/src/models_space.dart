// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Deployment-wide space settings models.
library;

import 'models_call_transcript.dart';
import 'models_server_logs.dart';
import 'models_totp.dart';

/// Who may create an account on this deployment.
enum JoinPolicy {
  /// A valid invite code is required. The default, and what every deployment
  /// keeps unless somebody changes it.
  invite,

  /// Anyone who can reach the server may register. A code is still accepted,
  /// so an invite granting a role keeps working.
  open;

  String get wire => name;

  /// An unrecognised policy reads as [invite]. A server that grows a third
  /// value must not read as open to a client that has never heard of it.
  static JoinPolicy parse(String value) =>
      value == 'open' ? JoinPolicy.open : JoinPolicy.invite;
}

/// What a Space is for, which picks the values its settings start with.
enum SpacePurpose {
  friends,
  work;

  /// Null for a Space never asked, or an answer this build does not know.
  static SpacePurpose? parse(String? value) =>
      values.where((purpose) => purpose.name == value).firstOrNull;
}

/// Deployment-wide settings, as `/space/settings` reports them.
///
/// Declared here rather than in `models_totp.dart` because [JoinPolicy] is
/// declared here, and that file is a separate library which cannot see it.
class SpaceSettings {
  const SpaceSettings({
    this.name = 'slim-m',
    required this.joinPolicy,
    required this.totpPolicy,
    this.description = '',
    this.bannerUpdatedAt,
    this.iconUpdatedAt,
    this.strongNoiseSuppression = false,
    this.membersCanInvite = false,
    this.trialAccounts = false,
    this.hideBotsInMemberList = false,
    this.moduleMemberBadges = false,
    this.moduleProfileSections = true,
    this.welcomeEnabled = false,
    this.welcomeChannelId,
    this.welcomeMessage = '',
    this.welcomeDefaultMessage,
    this.callTranscription = CallTranscriptionMode.off,
    this.callTranscriptRetentionDays = 30,
    this.callTranscriptionAvailable = true,
    this.transcribeVoiceMessages = false,
    this.transcribeVoiceMessagesAvailable = true,
    this.debugLogging = ServerLogMode.off,
    this.voiceCommands = false,
    this.voiceCommandPhrase = 'hey space',
    this.newAccountLimitSeconds,
    this.newAccountLimitAutomatic = false,
    this.soundboardEnabled = true,
    this.purpose,
  });

  /// The Space's name, shown in the channel list header and on invites.
  final String name;

  final JoinPolicy joinPolicy;
  final TotpPolicy totpPolicy;

  /// Shown on the invite landing card; empty when none is set.
  final String description;

  /// When the banner was set, or null for none.
  final int? bannerUpdatedAt;

  /// When the icon was set, or null for none.
  final int? iconUpdatedAt;

  /// What "Space default" means for members' noise suppression.
  final bool strongNoiseSuppression;

  /// Whether every member may create invites, not only holders of CREATE_INVITE.
  final bool membersCanInvite;

  /// Whether invites that allow it may create passwordless trial accounts.
  final bool trialAccounts;

  /// Whether the member list leaves bots out, for everyone.
  final bool hideBotsInMemberList;

  /// Whether module badges show beside names in the member list, for everyone.
  final bool moduleMemberBadges;

  /// Whether module sections show on profile cards, for everyone.
  final bool moduleProfileSections;

  /// Whether a welcome message is posted when someone joins.
  final bool welcomeEnabled;

  /// The text channel the welcome is posted in, or null for none.
  final String? welcomeChannelId;

  /// The welcome template, with `{user}` and `{space}` placeholders.
  final String welcomeMessage;

  /// What an empty [welcomeMessage] posts; null from a server that requires one.
  final String? welcomeDefaultMessage;

  /// Whether the server transcribes calls, and how it starts (decision 0113).
  final CallTranscriptionMode callTranscription;

  /// Days a finished transcript is kept; null keeps them forever.
  final int? callTranscriptRetentionDays;

  /// False when the server has no listener configured, so the mode cannot work.
  final bool callTranscriptionAvailable;

  /// Whether the server turns voice messages into text.
  final bool transcribeVoiceMessages;

  /// False when the server has no speech listener, so it cannot be turned on.
  final bool transcribeVoiceMessagesAvailable;

  /// How much the server logs (decision 0129).
  final ServerLogMode debugLogging;

  /// Whether a transcribed call acts on [voiceCommandPhrase], as in "hey space, mark that".
  final bool voiceCommands;
  final String voiceCommandPhrase;

  /// How long a new account is limited, 0 for off; null from a server
  /// without the limits.
  final int? newAccountLimitSeconds;

  /// Nothing was chosen, so the limit follows who may join.
  final bool newAccountLimitAutomatic;

  /// Whether anybody can play clips into a call; the clips stay either way.
  final bool soundboardEnabled;

  /// What the owner said the Space is for; null when never asked.
  final SpacePurpose? purpose;

  /// `totp_policy` is absent from a server older than decision 0048, which
  /// reads as [TotpPolicy.optional] rather than failing the whole settings load
  /// over a field the rest of the screen does not need.
  factory SpaceSettings.fromJson(Map<String, dynamic> json) => SpaceSettings(
        name: json['name'] as String? ?? 'slim-m',
        joinPolicy: JoinPolicy.parse(json['join_policy'] as String),
        totpPolicy: TotpPolicy.parse(
          json['totp_policy'] as String? ?? TotpPolicy.optional.wire,
        ),
        description: json['description'] as String? ?? '',
        bannerUpdatedAt: json['banner_updated_at'] as int?,
        iconUpdatedAt: json['icon_updated_at'] as int?,
        strongNoiseSuppression:
            json['strong_noise_suppression'] as bool? ?? false,
        membersCanInvite: json['members_can_invite'] as bool? ?? false,
        trialAccounts: json['trial_accounts'] as bool? ?? false,
        hideBotsInMemberList:
            json['hide_bots_in_member_list'] as bool? ?? false,
        moduleMemberBadges: json['module_member_badges'] as bool? ?? false,
        moduleProfileSections: json['module_profile_sections'] as bool? ?? true,
        welcomeEnabled: json['welcome_enabled'] as bool? ?? false,
        welcomeChannelId: json['welcome_channel_id'] as String?,
        welcomeMessage: json['welcome_message'] as String? ?? '',
        welcomeDefaultMessage: json['welcome_default_message'] as String?,
        callTranscription: CallTranscriptionMode.parse(
          json['call_transcription'] as String?,
        ),
        callTranscriptRetentionDays:
            json.containsKey('call_transcript_retention_days')
                ? json['call_transcript_retention_days'] as int?
                : 30,
        callTranscriptionAvailable:
            json['call_transcription_available'] as bool? ?? true,
        transcribeVoiceMessages:
            json['transcribe_voice_messages'] as bool? ?? false,
        transcribeVoiceMessagesAvailable:
            json['transcribe_voice_messages_available'] as bool? ?? true,
        debugLogging: ServerLogMode.parse(json['debug_logging'] as String?),
        voiceCommands: json['voice_commands'] as bool? ?? false,
        voiceCommandPhrase:
            json['voice_command_phrase'] as String? ?? 'hey space',
        newAccountLimitSeconds: json['new_account_limit_seconds'] as int?,
        newAccountLimitAutomatic:
            json['new_account_limit_automatic'] as bool? ?? false,
        soundboardEnabled: json['soundboard_enabled'] as bool? ?? true,
        purpose: SpacePurpose.parse(json['purpose'] as String?),
      );
}

/// The space settings one [SlimmApiSpace.setSpaceSettings] call writes; a null
/// field is omitted. An empty [welcomeChannelId] clears the welcome channel.
class SpaceSettingsUpdate {
  const SpaceSettingsUpdate({
    this.name,
    this.joinPolicy,
    this.totpPolicy,
    this.description,
    this.strongNoiseSuppression,
    this.membersCanInvite,
    this.trialAccounts,
    this.hideBotsInMemberList,
    this.moduleMemberBadges,
    this.moduleProfileSections,
    this.welcomeEnabled,
    this.welcomeChannelId,
    this.welcomeMessage,
    this.callTranscription,
    this.callTranscriptRetentionDays,
    this.transcribeVoiceMessages,
    this.debugLogging,
    this.voiceCommands,
    this.voiceCommandPhrase,
    this.newAccountLimitSeconds,
    this.newAccountLimitAutomatic = false,
    this.soundboardEnabled,
    this.purpose,
  });

  final String? name;
  final JoinPolicy? joinPolicy;
  final TotpPolicy? totpPolicy;
  final String? description;
  final bool? strongNoiseSuppression;
  final bool? membersCanInvite;
  final bool? trialAccounts;
  final bool? hideBotsInMemberList;
  final bool? moduleMemberBadges;
  final bool? moduleProfileSections;
  final bool? welcomeEnabled;
  final String? welcomeChannelId;
  final String? welcomeMessage;
  final CallTranscriptionMode? callTranscription;

  /// Days to keep finished transcripts; `0` keeps them forever.
  final int? callTranscriptRetentionDays;
  final bool? transcribeVoiceMessages;
  final ServerLogMode? debugLogging;
  final bool? voiceCommands;
  final String? voiceCommandPhrase;
  final int? newAccountLimitSeconds;

  /// Sends null for the limit, which goes back to following who may join.
  final bool newAccountLimitAutomatic;
  final bool? soundboardEnabled;
  final SpacePurpose? purpose;
}
