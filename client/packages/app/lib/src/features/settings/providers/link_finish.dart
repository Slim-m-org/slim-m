// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Finishing an account link in the app with the handoff code the browser page
/// shows. It arrives as a tapped link, a web redirect or a paste; the server
/// links only for the account that started the link. Every service shares it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../link_query.dart';
import '../../../providers/session_scope.dart';

/// The query key the `slimm://` and web forms carry the code under.
const linkCodeQuery = 'code';

const _maxCodeChars = 64;

/// The server's refusal of a code, the same wording for every service.
const linkCodeRefused =
    'That code did not work. It may have expired, or belong to another account.';

/// The code in [raw], which may be the whole link, or a code with dashes,
/// spaces or lower case from being read off the page; null when none is there.
String? parseLinkCode(String raw) {
  final trimmed = raw.trim();
  final parsed = Uri.tryParse(trimmed);
  if (parsed != null && parsed.hasQuery && queryOrNull(parsed) == null) {
    return null;
  }
  final linked = parsed == null ? null : queryParam(parsed, linkCodeQuery);
  final code = (linked ?? trimmed).toUpperCase().replaceAll(
    RegExp('[^A-Z0-9]'),
    '',
  );
  return code.isEmpty || code.length > _maxCodeChars ? null : code;
}

/// Why a link did not finish; [aboutCode] when the code itself was the problem.
class LinkFailure {
  const LinkFailure(this.message, {this.aboutCode = false});

  final String message;
  final bool aboutCode;
}

/// Where one service's link stands, for the link dialog to show.
sealed class LinkStatus {
  const LinkStatus();
}

class LinkIdle extends LinkStatus {
  const LinkIdle();
}

/// The server is being asked where the browser should go.
class LinkStarting extends LinkStatus {
  const LinkStarting();
}

/// The sign-in page at [url] is out and nothing has come back yet.
class LinkWaiting extends LinkStatus {
  const LinkWaiting(this.url, {this.failedToOpen = false});

  /// Reopened as it is, because every new start is rate limited.
  final String url;

  /// No browser took [url].
  final bool failedToOpen;
}

/// The visit is older than the server holds it for. A code already shown can still work.
class LinkExpired extends LinkStatus {
  const LinkExpired();
}

class LinkFinishing extends LinkStatus {
  const LinkFinishing();
}

class LinkDone extends LinkStatus {
  const LinkDone();
}

/// The attempt ended without a link.
class LinkFailed extends LinkStatus {
  const LinkFailed(this.message);

  final String message;
}

/// What a server that does not say holds a visit for.
const linkVisitLifetime = Duration(minutes: 10);

class LinkStatusController extends Notifier<LinkStatus> {
  Timer? _expiry;
  int _attempt = 0;
  bool _disposed = false;

  @override
  LinkStatus build() {
    followSession(ref);
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _expiry?.cancel();
    });
    return const LinkIdle();
  }

  LinkStatus get current => state;

  void set(LinkStatus next) {
    _expiry?.cancel();
    state = next;
  }

  /// Marks a new start, answering the number [isStarting] knows it by.
  int begin() {
    set(const LinkStarting());
    return ++_attempt;
  }

  /// Whether [attempt] is still wanted: not closed, replaced or torn down.
  bool isStarting(int attempt) =>
      !_disposed && attempt == _attempt && state is LinkStarting;

  void waitFor(String url, Duration lifetime) {
    set(LinkWaiting(url));
    _expiry = Timer(lifetime, () => set(const LinkExpired()));
  }

  /// Whether a browser took the page, without touching its expiry.
  void opened(bool opened) {
    if (_disposed) return;
    if (state case LinkWaiting(:final url)) {
      state = LinkWaiting(url, failedToOpen: !opened);
    }
  }

  /// The dialog is gone; an answer already on its way still counts.
  void close() {
    if (!_disposed && state is! LinkFinishing) set(const LinkIdle());
  }
}

class LinkFinisher {
  LinkFinisher({
    required this.service,
    required this.completeLink,
    required this.status,
    required this.onLinked,
  });

  /// The service's display name, for the sentences shown to the person.
  final String service;

  /// Sends the cleaned code to the server.
  final Future<void> Function(String code) completeLink;
  final LinkStatusController status;
  final void Function() onLinked;
  String? _lastDelivered;
  String? _refused;
  bool _closed = false;

  void close() => _closed = true;

  /// Links with [raw], answering why it did not work, or null once it did.
  Future<LinkFailure?> complete(String raw) async {
    final code = parseLinkCode(raw);
    if (code == null) {
      return LinkFailure(
        'Paste the code from the $service page.',
        aboutCode: true,
      );
    }
    try {
      await completeLink(code);
      if (!_closed) {
        _lastDelivered = code;
        onLinked();
        status.set(const LinkDone());
      }
      return null;
    } on api.NotFoundException {
      _refused = code;
      return const LinkFailure(linkCodeRefused, aboutCode: true);
    } on api.ApiException catch (error, stack) {
      return LinkFailure(
        reportFailureSentence(
          api.LogTag.ui,
          'finish linking $service',
          error,
          stack,
        ),
      );
    }
  }

  /// [complete] for a code that arrived as a link, reporting through [status].
  /// A code that linked is ignored from then on, a refused one is told about
  /// again without asking, and any other failure can be tried again.
  Future<void> completeDelivered(String raw) async {
    final code = parseLinkCode(raw);
    if (code == null) return;
    if (code == _refused) {
      status.set(const LinkFailed(linkCodeRefused));
      return;
    }
    if (code == _lastDelivered) return;
    _lastDelivered = code;
    status.set(const LinkFinishing());
    final failure = await complete(code);
    if (_closed) return;
    // A pasted code may have linked while this one was on its way.
    if (failure == null || status.current is LinkDone) return;
    if (!failure.aboutCode) _lastDelivered = null;
    status.set(LinkFailed(failure.message));
  }
}
