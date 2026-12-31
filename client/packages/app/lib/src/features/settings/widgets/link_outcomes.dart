// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../discord_link_callback.dart' show LinkService;
import '../../../providers/app_lifecycle.dart';
import '../providers/link_finish.dart';
import '../providers/link_service.dart';
import '../providers/linked_accounts.dart';
import 'link_modal.dart';

/// Shows the outcome of a link that came back while no dialog was up, such as
/// from a `slimm://` link or a web redirect. Coming back to the app asks for
/// links made elsewhere, such as in another tab.
class LinkOutcomes extends ConsumerStatefulWidget {
  const LinkOutcomes({super.key, required this.child, this.tellsDone = false});

  final Widget child;

  /// No row here shows the linked account, so a link that finished before this mounted opens its window.
  final bool tellsDone;

  @override
  ConsumerState<LinkOutcomes> createState() => _LinkOutcomesState();
}

class _LinkOutcomesState extends ConsumerState<LinkOutcomes> {
  @override
  void initState() {
    super.initState();
    // A link that finished while this page was away is already on its row.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.tellsDone) return;
      final open = ref.read(openLinkModalProvider);
      for (final service in LinkService.values) {
        if (service != open && ref.read(service.status) is LinkDone) {
          ref.read(service.status.notifier).close();
        }
      }
    });
    _showAfterFrame(
      (status) =>
          status is LinkFinishing ||
          status is LinkFailed ||
          (widget.tellsDone && status is LinkDone),
    );
  }

  void _showAfterFrame(bool Function(LinkStatus status) wants) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final service in LinkService.values) {
        if (wants(ref.read(service.status))) {
          unawaited(showLinkModal(context, service));
          return;
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(appFocusedProvider, (was, focused) {
      if (!focused || was != false) return;
      refreshMyLinks(ProviderScope.containerOf(context, listen: false));
    });
    for (final service in LinkService.values) {
      ref.listen(service.status, (previous, next) {
        if (ref.read(openLinkModalProvider) == service) return;
        if (next is LinkFinishing || next is LinkFailed) {
          unawaited(showLinkModal(context, service));
        } else if (next is LinkDone) {
          // Its dialog was closed while finishing; the row shows the account.
          ref.read(service.status.notifier).close();
        }
      });
    }
    // Another service's answer may have waited behind the dialog just closed.
    ref.listen(openLinkModalProvider, (_, open) {
      if (open == null) _showAfterFrame((status) => status is LinkFailed);
    });
    return widget.child;
  }
}
