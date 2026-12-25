// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether rows that need the call listener are left out altogether.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/server_info.dart';
import 'space_settings.dart';

/// True on a managed server without the listener. Nobody there can start one, so
/// a row that says it is missing would only promise what cannot be had; a
/// self-hosted server keeps the row and its reason.
final listenerLeftOutProvider = Provider.autoDispose<bool>((ref) {
  if (!ref.watch(managedServerProvider)) return false;
  final settings = ref.watch(spaceSettingsProvider).valueOrNull;
  return settings?.callTranscriptionAvailable != true;
});
