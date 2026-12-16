// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Marks a floating surface that is not a route, such as the title bar's menu,
/// so a page showing a native view steps aside while it is mounted.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/chrome_cover.dart';

class CoversPage extends ConsumerStatefulWidget {
  const CoversPage({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<CoversPage> createState() => _CoversPageState();
}

class _CoversPageState extends ConsumerState<CoversPage> {
  late final StateController<int> _covers;

  @override
  void initState() {
    super.initState();
    _covers = ref.read(pageCoversProvider.notifier);
    _add(1);
  }

  @override
  void dispose() {
    _add(-1);
    super.dispose();
  }

  // A provider may not change during a build, and the account may be gone after it.
  void _add(int by) => scheduleMicrotask(() {
    if (_covers.mounted) _covers.state += by;
  });

  @override
  Widget build(BuildContext context) => widget.child;
}
