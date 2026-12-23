// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The mutable transport state one [SlimmApi] shares with its endpoint libraries.
library;

import 'package:http/http.dart' as http;

import 'direct_route.dart';
import 'edge_route.dart';
import 'models.dart';
import 'upload_session_gate.dart';
import 'upload_session_ledger.dart';
import 'upload_uplink.dart';

class ApiLink {
  ApiLink({required this.client, required this.route});

  final http.Client client;

  /// The shortcut over the server's own network, when the client owns its
  /// transport; null when a caller handed in an [http.Client].
  final DirectRoute? route;

  /// The latest logout, which closing the client must not cut off.
  Future<void>? logout;

  /// Upload sessions a caller gave up on while they were still resumable,
  /// keyed by the caller's own resume key, so a retry carries on from there.
  final Map<String, String> resumableUploads = {};

  /// Keeps a message with many large files under the server's open session limit.
  final UploadSessionGate uploadSessions = UploadSessionGate();

  /// The sessions this client opened and has not closed, for the next run to
  /// discard should this one end mid-upload.
  final UploadSessionLedger uploadLedger = UploadSessionLedger();

  /// Counts the sign-outs that discarded the open uploads; an upload begun
  /// before one must not open a new session after it.
  int uploadEpoch = 0;

  /// How fast uploads to this server have recently gone, so a file that one
  /// request could not carry before a proxy's timeout goes in parts instead.
  final UplinkEstimate uplink = UplinkEstimate();

  Future<TokenPair>? refreshInFlight;

  /// Which data centre, if any, the API's own traffic passes through.
  final EdgeWatch edge = EdgeWatch();
}
