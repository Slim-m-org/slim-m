// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the call stage's notice slot is handed.
library;

import 'package:flutter/widgets.dart';

/// A notice, and what tells it from the next one: a closed [id] stays closed until its cause ends or is hit again.
typedef CallNotice = ({String id, Widget child});

/// What the close button of the notice called [id] does.
typedef CloseCallNotice = VoidCallback Function(String id);
