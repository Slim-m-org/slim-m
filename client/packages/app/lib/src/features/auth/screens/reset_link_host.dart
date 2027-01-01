// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opens the form for a new password once, when the page was opened with a
/// `#reset=` link of its own server.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/web_session.dart';
import '../providers/claim_token.dart';
import 'sign_in_failures.dart';

class ResetLinkHost extends ConsumerStatefulWidget {
  const ResetLinkHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ResetLinkHost> createState() => _ResetLinkHostState();
}

class _ResetLinkHostState extends ConsumerState<ResetLinkHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_open()));
  }

  Future<void> _open() async {
    if (!mounted) return;
    final link = ref.read(resetLinkProvider.notifier);
    final code = link.state;
    final page = ref.read(webPageProvider);
    if (code == null || page == null) return;
    link.state = null;
    await recoverAccount(context, ref, Uri.parse(page.origin), code: code);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
