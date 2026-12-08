// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a pick asks the server before staging: its version, upload
/// capabilities and per-file ceiling, each read from the shared cache.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/server_info.dart';

/// The server's `/version` from the cache the rest of the app shares, or null
/// when it cannot be learned quickly, so a flaky link never holds a pick up.
///
/// The subscription keeps the provider alive across the wait; a failed fetch
/// is dropped so the next file asks again rather than reusing the error.
Future<api.Version?> serverVersionQuickly(Ref ref, String whatFailed) async {
  final hold = ref.listen(serverInfoProvider, (_, _) {});
  try {
    return await ref
        .read(serverInfoProvider.future)
        .timeout(const Duration(seconds: 3));
  } on Object catch (error, stack) {
    api.reportFailure(api.LogTag.media, whatFailed, error, stack);
    if (error is! TimeoutException) ref.invalidate(serverInfoProvider);
    return null;
  } finally {
    hold.close();
  }
}

/// What the server advertises, asked only for a file a session could help,
/// and null when it cannot be learned quickly; the upload asks for itself then.
Future<List<String>?> serverUploadCapabilities(Ref ref, int length) async {
  if (length <= api.kUploadSessionFloor) return null;
  final version = await serverVersionQuickly(
    ref,
    "read the server's upload limits",
  );
  return version?.capabilities;
}

/// The server's per-file ceiling, or null when it cannot be learned quickly.
Future<int?> serverAttachmentLimit(Ref ref) async {
  final version = await serverVersionQuickly(
    ref,
    "read the server's attachment size limit",
  );
  return version?.maxAttachmentBytes;
}
