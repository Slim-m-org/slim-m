// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a read the server refused for asking too often is asked again by itself.
library;

import 'dart:math';

import 'exceptions.dart';

/// How often one read is asked again before its refusal reaches the caller.
const refusedReadRetries = 3;

/// The longest wait taken here; a refusal that names a longer one is no passing burst.
const refusedReadMaxWait = Duration(seconds: 5);

/// The wait the server named and a spread, which grows so that a burst refused together does not return together.
///
/// Null when the refusal belongs to the caller: it named no wait or too long a one, or [refusals] earlier ones used up the tries.
Duration? waitOutRefusal(RateLimitedException refused, int refusals) {
  final named = refused.retryAfter;
  if (named == null || named > refusedReadMaxWait) return null;
  if (refusals >= refusedReadRetries) return null;
  return named +
      Duration(milliseconds: refusalSpread.nextInt(1000 * (refusals + 1)));
}

/// Where the spread comes from; a test that must repeat itself puts a seeded one here.
Random refusalSpread = Random();
