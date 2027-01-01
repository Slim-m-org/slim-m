// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The browser's half of `repairing_binding.dart`, which its `dart:ui` cannot compile.
library;

import 'package:flutter/widgets.dart';

WidgetsBinding ensureAppBinding() => WidgetsFlutterBinding.ensureInitialized();
