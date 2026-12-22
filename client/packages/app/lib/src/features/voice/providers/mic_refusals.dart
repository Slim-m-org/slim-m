// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The person's own asks for the microphone that were refused.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Grows with each refusal, also where the failure behind it is the same as before.
/// The call's own retries do not count, so they never bring back a closed notice.
final micRefusalsProvider = StateProvider<int>((ref) => 0);

void noteMicRefused(Ref ref) => ref.read(micRefusalsProvider.notifier).state++;
