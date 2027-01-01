// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Spaces a profile can come from, and what of one did not come over yet.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import '../../../providers/toasts.dart';
import '../../accounts/providers/account_providers.dart';
import '../../accounts/providers/account_slot.dart';
import '../../composer/providers/new_account.dart' show newAccountUntilProvider;
import '../../join_wait/providers/join_wait_controller.dart';
import 'profile_copy.dart';

/// Another signed-in Space on this device.
@immutable
class ProfileSource {
  const ProfileSource(this.origin, this.container);

  final String origin;
  final ProviderContainer container;

  Future<ProfileSnapshot> read() => readOwnProfile(container.read(apiProvider));

  /// The person as that Space's account already holds them, or null while it has not been told.
  Me? get known => container.read(effectiveMeProvider);

  @override
  bool operator ==(Object other) =>
      other is ProfileSource &&
      other.origin == origin &&
      identical(other.container, container);

  @override
  int get hashCode => Object.hash(origin, identityHashCode(container));
}

/// Every other Space somebody is signed in to here, in the order of the switcher.
final profileSourcesProvider = Provider.autoDispose<List<ProfileSource>>((ref) {
  final own = ref.watch(accountSlotProvider)?.account?.origin;
  return [
    for (final entry in ref.watch(accountsSnapshotProvider).entries)
      if (entry.signedIn && entry.account.origin != own)
        ProfileSource(entry.account.origin, entry.container),
  ];
});

/// The profile in one of them, for a preview and for the copy after it.
final sourceProfileProvider = FutureProvider.autoDispose
    .family<ProfileSnapshot, ProfileSource>((ref, source) => source.read());

/// What did not come over, and from where; kept on this device only.
@immutable
class ProfileCopyLeft {
  const ProfileCopyLeft(this.origin, this.parts, {this.held});

  static ProfileCopyLeft? tryParse(String? saved) {
    if (saved == null) return null;
    try {
      final json = jsonDecode(saved) as Map<String, dynamic>;
      final names = json['parts'] as List<dynamic>;
      final parts = {
        for (final part in ProfilePart.values)
          if (names.contains(part.name)) part,
      };
      return parts.isEmpty
          ? null
          : ProfileCopyLeft(
              json['from'] as String,
              parts,
              held: HeldPictures.tryFromJson(json['held']),
            );
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.ui, 'Could not read a copy note', error, stack);
      return null;
    }
  }

  final String origin;
  final Set<ProfilePart> parts;

  /// Set while pictures among [parts] were refused only because the account is new.
  final HeldPictures? held;

  String encode() => jsonEncode({
    'from': origin,
    'parts': [for (final part in parts) part.name],
    'held': ?held?.toJson(),
  });
}

/// Whose pictures a new account could not send yet, and which ones: what the person agreed to, and nothing else.
@immutable
class HeldPictures {
  const HeldPictures(this.userId, this.versions);

  static HeldPictures? tryFromJson(Object? json) {
    if (json is! Map || json['user'] is! String) return null;
    return HeldPictures(json['user'] as String, {
      for (final part in profilePictures)
        if (json[part.name] case final int version) part: version,
    });
  }

  /// Their account in the Space the pictures come from.
  final String userId;
  final Map<ProfilePart, int> versions;

  Map<String, Object?> toJson() => {
    'user': userId,
    for (final MapEntry(:key, :value) in versions.entries) key.name: value,
  };

  /// The pictures [profile] still has exactly as they were then.
  Set<ProfilePart> stillIn(ProfileSnapshot profile) => {
    if (profile.userId == userId)
      for (final MapEntry(:key, :value) in versions.entries)
        if (profile.versions[key] == value) key,
  };
}

String profileCopyLeftKey(String userId) => 'slimm.profile_copy.$userId';

class ProfileCopyController extends Notifier<ProfileCopyLeft?> {
  /// Asked instead of [ref], which may not be read while a sign-in has this waiting to be built again.
  late ProviderContainer _here;

  @override
  ProfileCopyLeft? build() {
    _here = ref.container;
    followSession(ref);
    final userId = _person;
    final prefs = ref.watch(preferencesProvider).valueOrNull;
    if (userId == null || prefs == null) return null;
    return ProfileCopyLeft.tryParse(
      prefs.getString(profileCopyLeftKey(userId)),
    );
  }

  String? get _person => _here.read(sessionProvider).tokens?.userId;

  /// Copies [profile] from [source] into this account. True when all of it went over.
  ///
  /// Noted before the first write, so a copy cut short is offered again.
  Future<bool> copy(
    ProfileSource source,
    ProfileSnapshot profile, {
    Set<ProfilePart>? only,
  }) async {
    final person = _person;
    final parts = profile.parts.intersection(only ?? profile.parts);
    await _note(person, ProfileCopyLeft(source.origin, parts));
    final left = await writeOwnProfile(_here.read(apiProvider), profile, parts);
    await _note(
      person,
      left.isEmpty
          ? null
          : ProfileCopyLeft(
              source.origin,
              left,
              held: left.any(profilePictures.contains) && await _isNew()
                  ? HeldPictures(profile.userId, profile.versions)
                  : null,
            ),
    );
    _here.invalidate(meProvider);
    return left.isEmpty;
  }

  Future<bool> _isNew() async {
    try {
      final me = await _here.read(apiProvider).me();
      return (me.newAccountSecondsLeft ?? 0) > 0;
    } on ApiException catch (error, stack) {
      AppLog.swallowed(LogTag.ui, 'Could not ask how new', error, stack);
      return false;
    }
  }

  /// Sends the pictures a new account could not send once more, and says nothing either way.
  ///
  /// One set here since, or no longer the one that was agreed to, is not sent and not noted any more.
  Future<void> sendHeld(ProfileSource source) async {
    final person = _person;
    final left = state;
    final held = left?.held;
    if (left == null || held == null || left.origin != source.origin) return;
    final pictures = left.parts.intersection(profilePictures);
    final api = _here.read(apiProvider);
    final ProfileSnapshot profile;
    final Set<ProfilePart> setHere;
    try {
      profile = await source.read();
      final me = await api.me();
      setHere = {
        ...pictureVersions(me).keys,
        // A colour or a plain tile is a choice too, which the picture's upload would undo.
        if (me.callTile case CallTileGround.color || CallTileGround.plain)
          ProfilePart.tilePicture,
      };
    } on ApiException catch (error, stack) {
      AppLog.swallowed(LogTag.ui, 'Could not read them again', error, stack);
      return;
    }
    if (_person != person) return;
    final again = await writeOwnProfile(
      api,
      profile,
      pictures.intersection(held.stillIn(profile)).difference(setHere),
    );
    final parts = {...left.parts.difference(pictures), ...again};
    await _note(
      person,
      parts.isEmpty
          ? null
          : ProfileCopyLeft(
              left.origin,
              parts,
              held: again.isEmpty ? null : held,
            ),
    );
    _here.invalidate(meProvider);
  }

  /// The copy a person asked for while making this account.
  ///
  /// An account still waiting to be let in is refused everything, so it is done again once it is in.
  Future<void> copyAfterJoining(ProfileSource source) async {
    await _note(
      _person,
      ProfileCopyLeft(source.origin, ProfilePart.values.toSet()),
    );
    final ProfileSnapshot profile;
    try {
      profile = await source.read();
    } on ApiException catch (error, stack) {
      reportFailure(LogTag.ui, 'read the profile to copy', error, stack);
      return _tell();
    }
    if (await copy(source, profile)) return;
    if (!_here.read(joinWaitProvider).holds) return _tell();
    late final ProviderSubscription<bool> waiting;
    waiting = _here.listen(joinWaitProvider.select((wait) => wait.holds), (
      _,
      holds,
    ) {
      if (holds) return;
      waiting.close();
      unawaited(
        copy(source, profile, only: state?.parts).then((done) {
          if (!done) _tell();
        }),
      );
    });
  }

  void _tell() {
    final parts = state?.parts;
    if (parts == null) return;
    _here
        .read(toastsProvider.notifier)
        .show(
          'Your ${profilePartsText(parts)} could not be copied. Settings > '
          'Profile can try again.',
        );
  }

  /// Written for the account the copy is into, even when somebody else is signed in by then.
  Future<void> _note(String? person, ProfileCopyLeft? left) async {
    if (person == null) return;
    final prefs = await _here.read(preferencesProvider.future);
    final key = profileCopyLeftKey(person);
    if (left == null) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, left.encode());
    }
    if (_person == person) state = left;
  }
}

final profileCopyProvider =
    NotifierProvider<ProfileCopyController, ProfileCopyLeft?>(
      ProfileCopyController.new,
    );

/// Watches for the end of a new account's first hours, then sends its pictures; once per start.
final heldPicturesProvider = Provider<void>((ref) {
  followSession(ref);
  final here = ref.container;
  var tried = false;
  void look() {
    final left = here.read(profileCopyProvider);
    if (tried || left == null || left.held == null) return;
    final me = here.read(meProvider).valueOrNull;
    if (me == null || (me.newAccountSecondsLeft ?? 0) > 0) return;
    for (final source in here.read(profileSourcesProvider)) {
      if (source.origin != left.origin) continue;
      tried = true;
      unawaited(
        here
            .read(profileCopyProvider.notifier)
            .sendHeld(source)
            .catchError(
              ignoreError(LogTag.ui, 'Could not send the pictures again'),
            ),
      );
    }
  }

  ref.listen(profileCopyProvider, (_, left) => look());
  ref.listen(profileSourcesProvider, (_, _) => look());
  if (ref.watch(sessionProvider).isSignedIn) {
    ref.listen(meProvider, (_, _) => look());
    // Its timer is what asks again the moment the limit ends.
    ref.listen(newAccountUntilProvider, (_, _) {});
  }
});

/// Starts the copy a person asked for with the account just made in [container]; joining never waits on it.
void copyProfileOnJoining(ProviderContainer container, ProfileSource source) =>
    unawaited(
      container
          .read(profileCopyProvider.notifier)
          .copyAfterJoining(source)
          .catchError(
            ignoreError(LogTag.ui, 'Could not copy the profile while joining'),
          ),
    );
