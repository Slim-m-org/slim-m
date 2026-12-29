// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one place that says what a person is called where their profile may be
/// gone, unanswered or there.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import 'user_profiles.dart';

/// Only for an account that is gone, never for one that left or is still loading.
const deletedUserName = 'Deleted user';

/// What a known account reads as until its profile has answered.
const unnamedPerson = 'Someone';

/// [userId]'s name. No id, or a lookup that answered nobody, is a gone account.
/// Until it answers, [cached] stands, else [unanswered].
String personName(
  String? userId,
  AuthorResolution resolution, {
  String? cached,
  String unanswered = unnamedPerson,
}) {
  if (userId == null) return deletedUserName;
  if (resolution.present) {
    return resolution.profile?.displayName ?? deletedUserName;
  }
  return cached ?? unanswered;
}

/// [personName] for a widget that holds only an id; asks for the profile.
String watchPersonName(
  WidgetRef ref,
  String? userId, {
  String? cached,
  String unanswered = unnamedPerson,
}) => personName(
  userId,
  userId == null
      ? (present: false, profile: null)
      : _resolved(ref.watch(userProfileProvider(userId))),
  cached: cached,
  unanswered: unanswered,
);

/// [personName] outside a build, from what has already answered.
String readPersonName(WidgetRef ref, String userId) =>
    personName(userId, _resolved(ref.read(userProfileProvider(userId))));

AuthorResolution _resolved(AsyncValue<api.UserProfile?> found) =>
    (present: found.hasValue, profile: found.valueOrNull);
