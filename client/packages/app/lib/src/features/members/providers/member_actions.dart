// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile, member-moderation and report writes the member widgets make, so none of them talks to REST.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import 'member_channel_access.dart';

class MemberActions {
  const MemberActions(this._api);

  final SlimmApi _api;

  Future<UserProfile> updateMe({
    String? displayName,
    String? statusText,
    String? pronouns,
    String? about,
    int? profileColor,
    int? profileColorRgb,
    bool? profileRing,
    CallTileGround? callTile,
    int? callTileRgb,
  }) => _api.updateMe(
    displayName: displayName,
    statusText: statusText,
    pronouns: pronouns,
    about: about,
    profileColor: profileColor,
    profileColorRgb: profileColorRgb,
    profileRing: profileRing,
    callTile: callTile,
    callTileRgb: callTileRgb,
  );

  Future<UserProfile> uploadAvatar(List<int> bytes, {String? botId}) =>
      botId == null
      ? _api.uploadAvatar(bytes)
      : _api.uploadBotAvatar(botId, bytes);

  Future<void> deleteAvatar({String? botId}) =>
      botId == null ? _api.deleteAvatar() : _api.deleteBotAvatar(botId);

  Future<UserProfile> uploadBanner(List<int> bytes, {String? botId}) =>
      botId == null
      ? _api.uploadBanner(bytes)
      : _api.uploadBotBanner(botId, bytes);

  Future<void> deleteBanner({String? botId}) =>
      botId == null ? _api.deleteBanner() : _api.deleteBotBanner(botId);

  Future<UserProfile> uploadCallTilePicture(List<int> bytes, {String? botId}) =>
      botId == null
      ? _api.uploadCallTilePicture(bytes)
      : _api.uploadBotCallTilePicture(botId, bytes);

  Future<void> deleteCallTilePicture({String? botId}) => botId == null
      ? _api.deleteCallTilePicture()
      : _api.deleteBotCallTilePicture(botId);

  Future<void> clearMemberTotp(String userId, {required String password}) =>
      _api.clearMemberTotp(userId, password: password);

  Future<Invite> createInvite({
    int? maxUses,
    int? expiresAt,
    String? roleGrant,
    bool reuse = false,
  }) => _api.createInvite(
    maxUses: maxUses,
    expiresAt: expiresAt,
    roleGrant: roleGrant,
    reuse: reuse,
  );

  Future<int> uploadSpaceBanner(List<int> bytes) =>
      _api.uploadSpaceBanner(bytes);

  Future<int> uploadSpaceIcon(List<int> bytes) => _api.uploadSpaceIcon(bytes);

  Future<void> deleteSpaceIcon() => _api.deleteSpaceIcon();

  Future<void> deleteSpaceBanner() => _api.deleteSpaceBanner();

  Future<void> removeMember({
    required String userId,
    String? reason,
    bool mayReturn = false,
  }) => _api.removeMember(userId: userId, reason: reason, mayReturn: mayReturn);

  Future<void> bulkRemoveMembers({
    required List<String> userIds,
    String? reason,
  }) => _api.bulkRemoveMembers(userIds: userIds, reason: reason);

  Future<void> bulkTimeoutMembers({
    required List<String> userIds,
    required Duration duration,
    String? reason,
  }) => _api.bulkTimeoutMembers(
    userIds: userIds,
    duration: duration,
    reason: reason,
  );

  Future<int> timeOutMember({
    required String userId,
    required Duration duration,
    String? reason,
    bool onlyIfNone = false,
  }) => _api.timeOutMember(
    userId: userId,
    duration: duration,
    reason: reason,
    onlyIfNone: onlyIfNone,
  );

  Future<void> liftMemberTimeout(String userId) =>
      _api.liftMemberTimeout(userId);

  Future<void> liftVoiceSilence(String userId) =>
      _api.setMemberVoiceSilence(userId: userId, muted: false, deafened: false);

  Future<void> removeChannelAccess(ChannelMember key) =>
      denyMemberChannel(_api, key);

  Future<void> restoreChannelAccess(ChannelMember key) =>
      restoreMemberChannel(_api, key);

  Future<bool> viewsChannel(ChannelMember key) => memberViewsChannel(_api, key);

  Future<bool> lacksConnect(
    UserProfile member,
    String channelId,
    List<Role>? roles,
  ) => memberLacksConnect(_api, member, channelId, roles);

  Future<bool> allow(ChannelMember key, int bit) => allowMember(_api, key, bit);

  Future<bool> channelFollowsCategory(String channelId) async =>
      (await _api.getChannelOverwriteSet(channelId)).synced;

  Future<void> kickVoiceParticipant(String channelId, String userId) =>
      _api.kickVoiceParticipant(channelId, userId);

  Future<UserNote> setUserNote(String userId, String body) =>
      _api.setUserNote(userId, body);

  Future<void> setMemberNickname({
    required String userId,
    required String nickname,
  }) => _api.setMemberNickname(userId: userId, nickname: nickname);

  Future<void> clearMemberNickname(String userId) =>
      _api.clearMemberNickname(userId);

  Future<void> setMyNickname(String nickname) => _api.setMyNickname(nickname);

  Future<void> clearMyNickname() => _api.clearMyNickname();

  Future<PresenceVisibility> setPresenceVisibility(
    PresenceVisibility visibility,
  ) => _api.setPresenceVisibility(visibility);

  Future<MyReportStatus> myReportStatus(String reportId) =>
      _api.myReportStatus(reportId);

  Future<ResetCodeIssued> issueResetCode(
    String userId, {
    required String password,
  }) => _api.issueResetCode(userId, password: password);

  Future<String> report({
    required ReportSubject subject,
    required String subjectId,
    required String reason,
    String? id,
    String? channelId,
    String? authorId,
    String? snapshot,
  }) => _api.report(
    subject: subject,
    subjectId: subjectId,
    reason: reason,
    id: id,
    channelId: channelId,
    authorId: authorId,
    snapshot: snapshot,
  );

  Future<void> assignRole({required String userId, required String roleId}) =>
      _api.assignRole(userId: userId, roleId: roleId);

  Future<void> unassignRole({required String userId, required String roleId}) =>
      _api.unassignRole(userId: userId, roleId: roleId);
}

final memberActionsProvider = Provider(
  (ref) => MemberActions(ref.watch(apiProvider)),
);
