// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What each member is listening to or playing, as this connection is told.
///
/// Kept apart from [PresenceController]'s status map so a track change
/// rebuilds only the rows and cards that show one. An absent id means no
/// activity is visible, which is also what a hidden or offline member reads
/// as: the server never sends one for them.
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart' show IconData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart' show AppIcons;

class PresenceActivityController
    extends StateNotifier<Map<String, List<api.PresenceActivity>>> {
  PresenceActivityController() : super(const {});

  /// Sets or clears one member's activities. `PresenceController` feeds this
  /// from the live socket, so this holds no subscription of its own.
  void apply(String userId, List<api.PresenceActivity> activities) {
    if (!mounted || listEquals(state[userId] ?? const [], activities)) return;
    final next = {...state};
    if (activities.isEmpty) {
      next.remove(userId);
    } else {
      next[userId] = activities;
    }
    state = next;
  }

  /// Applies a batch lookup: every id it names is now exactly as told.
  void applyBatch(Iterable<api.PresenceStatus> statuses) {
    for (final status in statuses) {
      apply(status.userId, status.activities);
    }
  }

  /// Forgets everything, for a session ending.
  void clear() {
    if (mounted) state = const {};
  }
}

final presenceActivityProvider =
    StateNotifierProvider<
      PresenceActivityController,
      Map<String, List<api.PresenceActivity>>
    >((ref) => PresenceActivityController());

/// One member's visible activities, the game first, scoped so other members'
/// changes do not rebuild the watcher.
final memberActivityProvider = Provider.autoDispose
    .family<List<api.PresenceActivity>, String>(
      (ref, userId) => ref.watch(
        presenceActivityProvider.select((m) => m[userId] ?? const []),
      ),
    );

/// "Listening to Title - Artist", or "Playing Title".
String describeActivity(api.PresenceActivity activity) {
  final verb = switch (activity.kind) {
    api.ActivityKind.listening => 'Listening to',
    api.ActivityKind.playing => 'Playing',
  };
  final subtitle = activity.subtitle;
  return subtitle == null
      ? '$verb ${activity.title}'
      : '$verb ${activity.title} - $subtitle';
}

/// "Listening on Spotify", "Listening", or "Playing": the line above the
/// title, naming the reporting player when it said so.
String activityHeading(api.PresenceActivity activity) {
  final verb = switch (activity.kind) {
    api.ActivityKind.listening => 'Listening',
    api.ActivityKind.playing => 'Playing',
  };
  final source = activitySource(activity);
  return source == null ? verb : '$verb on $source';
}

/// The player or store that reported it, as people know it.
String? activitySource(api.PresenceActivity activity) =>
    activity.source == 'steam' ? 'Steam' : activity.source;

/// The Lucide glyph for a kind of activity.
IconData activityIcon(api.ActivityKind kind) => switch (kind) {
  api.ActivityKind.listening => AppIcons.listening,
  api.ActivityKind.playing => AppIcons.playing,
};

/// What "now" is for a game's elapsed time; replaced in tests.
final activityClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// "12 min", "2 h 5 min", or "Just started".
String formatPlayTime(Duration elapsed) {
  final minutes = elapsed.inMinutes;
  if (minutes < 1) return 'Just started';
  if (minutes < 60) return '$minutes min';
  final rest = minutes % 60;
  final hours = minutes ~/ 60;
  return rest == 0 ? '$hours h' : '$hours h $rest min';
}
