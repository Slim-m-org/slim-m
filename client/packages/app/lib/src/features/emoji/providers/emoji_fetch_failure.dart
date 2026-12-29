// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which failures of an emoji read are worth asking again about.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

/// Whether [error] passes by itself: a rate limit, a dropped connection or a server that is
/// briefly down or faulty. A refusal or a missing emoji would only fail the same way again.
bool isPassingEmojiFailure(api.ApiException error) => switch (error) {
  api.RateLimitedException() ||
  api.TransportException() ||
  api.UnavailableException() => true,
  api.ServerException(:final statusCode) => statusCode >= 500,
  _ => false,
};

/// Invalidates [ref] after [wait], as long as somebody watches it: with nobody there the wait is
/// dropped, and whoever watches next asks at once.
void askAgainWhileWatched(Ref ref, Duration wait) {
  final retry = Timer(wait, ref.invalidateSelf);
  var isDropped = false;
  ref.onDispose(retry.cancel);
  ref.onCancel(() {
    isDropped = retry.isActive;
    retry.cancel();
  });
  ref.onResume(() {
    if (isDropped) ref.invalidateSelf();
  });
}
