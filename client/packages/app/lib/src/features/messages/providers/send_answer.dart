// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the server's answer to a send leaves on this device, however it was
/// sent: a message, a forward, a poll or an app.
library;

import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

import 'message_extras.dart';

/// A retry of a send whose first answer was lost can find its message deleted
/// since; that one must not come back.
Future<void> applySendAnswer(
  api.Message sent, {
  required MessageStore store,
  required MessageExtrasController extras,
}) async {
  if (sent.deleted) return store.discard(sent.id);
  await store.applyMessage(sent);
  extras.applyMessage(sent);
}
