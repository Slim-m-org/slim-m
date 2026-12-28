// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a failed join is remembered as.
library;

import 'package:livekit_client/livekit_client.dart' as lk;

/// The SFU's own words where it gave some, such as why a call is off: the
/// exception's `toString` puts a class name before them, which a release web
/// build turns into noise.
Object joinFailureCause(Object error) =>
    error is lk.LiveKitException && error.message.isNotEmpty
        ? error.message
        : error;
