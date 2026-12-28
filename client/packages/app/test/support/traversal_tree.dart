// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a screen reader is given to walk through, which is not what
/// `find.bySemanticsLabel` looks at: an overlay left out of it is still found there.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every node the platform can reach, as text.
String traversalTree(WidgetTester tester) => tester
    .binding
    .renderViews
    .first
    .owner!
    .semanticsOwner!
    .rootSemanticsNode!
    .toStringDeep(childOrder: DebugSemanticsDumpOrder.traversalOrder);
