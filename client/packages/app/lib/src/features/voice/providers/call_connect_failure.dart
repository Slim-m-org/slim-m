// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sentence for a call that would not connect.
library;

import 'package:slimm_rtc/rtc.dart' show readableFailure;

String callConnectFailure(Object? cause) =>
    'Could not connect to the call. '
    '${readableFailure(cause) ?? 'Check your connection and try again.'}';
