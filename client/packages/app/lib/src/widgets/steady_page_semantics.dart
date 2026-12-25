// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps a navigator's page at one place in the semantics tree.
library;

import 'package:flutter/widgets.dart';

/// Goes around a navigator. Without it the page's node moves whenever a
/// tooltip comes up beside the page, and a browser drops the focus of an
/// element that is moved, which sent Tab back to the top of the shell.
class SteadyPageSemantics extends StatelessWidget {
  const SteadyPageSemantics({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Semantics(container: true, explicitChildNodes: true, child: child);
}
