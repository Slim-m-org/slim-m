// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Marks a floating surface that is not a route, such as a menu or the title
/// bar's menu, so a page showing a native view steps aside while it is mounted.
///
/// Without a provider scope above it, as in a bare widget test, it marks nothing.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/chrome_cover.dart';

class CoversPage extends StatefulWidget {
  const CoversPage({super.key, required this.child});

  final Widget child;

  @override
  State<CoversPage> createState() => _CoversPageState();
}

class _CoversPageState extends State<CoversPage> {
  StateController<int>? _covers;

  @override
  void initState() {
    super.initState();
    final scope = context
        .getElementForInheritedWidgetOfExactType<UncontrolledProviderScope>()
        ?.widget;
    if (scope is UncontrolledProviderScope) {
      _covers = scope.container.read(pageCoversProvider.notifier);
      _add(1);
    }
  }

  @override
  void dispose() {
    if (_covers != null) _add(-1);
    super.dispose();
  }

  // A provider may not change during a build, and the account may be gone after it.
  void _add(int by) {
    final covers = _covers!;
    scheduleMicrotask(() {
      if (covers.mounted) covers.state += by;
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
