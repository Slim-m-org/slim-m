// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which screens are reachable right now, and what makes the router ask again.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show TokenPair;

import '../features/join_wait/providers/join_wait_controller.dart';
import '../features/share/providers/incoming_share.dart';
import '../providers/providers.dart';
import 'routes.dart';

/// Bridges what the redirect depends on to a Listenable, which is what
/// GoRouter's refresh hook takes: the session, and a share arriving.
///
/// A share being cleared does not refresh: the caller navigates on right
/// after, and a refresh in between would race that navigation.
class RedirectListenable extends ChangeNotifier {
  RedirectListenable(Ref ref) {
    _subscription = ref.read(sessionProvider).changes.listen((_) {
      notifyListeners();
    });
    ref.onDispose(() => _subscription.cancel());
    ref.listen<PendingShare?>(pendingShareProvider, (_, next) {
      if (next != null) notifyListeners();
    });
    ref.listen(
      joinWaitProvider.select((wait) => wait.holds),
      (_, _) => notifyListeners(),
    );
  }

  late final StreamSubscription<TokenPair?> _subscription;
}

String? sessionRedirect({
  required bool signedIn,
  required String location,
  required String signedOutHome,
  required bool sharePending,
  required bool waitsToJoin,
}) {
  final onJoinFlow = location == Routes.signIn || location == Routes.onboarding;
  // Left alone in the join flow, so a signed-out person can go back and pick another server.
  if (!signedIn) return onJoinFlow ? null : signedOutHome;
  if (waitsToJoin) return location == Routes.joinWait ? null : Routes.joinWait;
  // A share from the OS sheet outranks wherever the person was, and signing in resumes it.
  if (sharePending) return location == Routes.share ? null : Routes.share;
  if (location == Routes.share) return Routes.channels;
  if (onJoinFlow || location == Routes.joinWait) return Routes.channels;
  return null;
}
