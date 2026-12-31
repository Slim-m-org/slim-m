// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Outside a browser the app or the portal knows what was picked.
library;

import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStream;

import 'screen_share.dart';

ShareSurface? browserShareSurface(MediaStream stream) => null;
