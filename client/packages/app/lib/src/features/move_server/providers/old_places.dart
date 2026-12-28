// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the signed-in member stands with the places their Space was copied from.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../discord_link_callback.dart' show LinkService;
import '../../settings/providers/link_service.dart';
import '../../settings/providers/linked_accounts.dart';
import 'claim_requests.dart';
import 'move_server.dart' show linkingOfferedProvider;

LinkService serviceOf(ImportOrigin origin) => switch (origin) {
  ImportOrigin.discord => LinkService.discord,
  ImportOrigin.slack => LinkService.slack,
};

enum OldPlaceStanding {
  /// Somebody from there can still be claimed.
  open,

  /// An account is linked, and what it brings is being asked.
  checking,

  /// An account is linked that brought nothing.
  inVain,
  claimed,
}

class MyOldPlace {
  const MyOldPlace({
    required this.place,
    required this.standing,
    required this.isLinkable,
    this.account,
  });

  final OldPlace place;
  final OldPlaceStanding standing;

  /// Whether this server can link accounts from there.
  final bool isLinkable;

  /// The caller's linked account from there.
  final LinkedAccount? account;

  ImportOrigin get origin => place.origin;
}

/// Places with nobody left to claim are left out, unless the caller has a part in them.
List<MyOldPlace> myOldPlaces(
  MyClaims claims,
  List<LinkedAccount> links, {
  required bool isAsking,
  required bool Function(ImportOrigin origin) isLinkable,
}) {
  final claimable = claims.claimableFrom ?? const {};
  // A server that names no places cannot tell what a link brought either.
  final saysClaimed = claims.copiedFrom != null;
  final copied =
      claims.copiedFrom ??
      [for (final origin in claimable) OldPlace(origin: origin)];
  return [
    for (final place in copied)
      if (links.where((l) => l.provider == place.origin.name).firstOrNull
          case final account
          when place.isClaimed ||
              account != null ||
              claimable.contains(place.origin))
        MyOldPlace(
          place: place,
          account: account,
          isLinkable: isLinkable(place.origin),
          standing: switch (account) {
            _ when place.isClaimed => OldPlaceStanding.claimed,
            null => OldPlaceStanding.open,
            _ when !saysClaimed => OldPlaceStanding.claimed,
            _ => isAsking ? OldPlaceStanding.checking : OldPlaceStanding.inVain,
          },
        ),
  ];
}

/// Whether to tell somebody about their old messages: nothing is linked,
/// claimed or asked for, and there is somebody they could have been.
bool owesOldMessages(MyClaims claims, List<MyOldPlace> places) =>
    claims.request == null &&
    places.isNotEmpty &&
    places.every((place) => place.standing == OldPlaceStanding.open);

final myOldPlacesProvider = Provider.autoDispose<AsyncValue<List<MyOldPlace>>>((
  ref,
) {
  final claims = ref.watch(myClaimsProvider);
  final links = ref.watch(myLinkedAccountsProvider);
  final linkable = {
    for (final origin in ImportOrigin.values)
      if (ref.watch(linkingOfferedProvider(origin)) &&
          !ref.watch(serviceOf(origin).unavailable))
        origin,
  };
  if (claims.hasValue && links.hasValue) {
    return AsyncData(switch (claims.value) {
      final known? => myOldPlaces(
        known,
        links.requireValue,
        isAsking: claims.isLoading || links.isLoading,
        isLinkable: linkable.contains,
      ),
      null => const [],
    });
  }
  final failed = claims.hasError ? claims : links;
  return failed.hasError && !failed.isLoading
      ? AsyncError(failed.error!, failed.stackTrace ?? StackTrace.empty)
      : const AsyncLoading();
});

/// `Discord`, or `Discord and Slack`.
String servicesOf(List<MyOldPlace> places) =>
    places.map((place) => place.origin.label).join(' and ');
