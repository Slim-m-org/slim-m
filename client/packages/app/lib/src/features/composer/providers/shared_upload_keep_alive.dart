// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One system hold on the process for every account's uploads.
library;

import 'package:slimm_platform/platform.dart';

/// Lets go of the process only once no account still has an upload running.
///
/// The native hold is one per process, so a second account finishing must not end the first one's.
/// On iOS each account holds its own background task instead, since the system ends one without telling Dart.
class SharedUploadKeepAlive {
  SharedUploadKeepAlive(
    this._base, {
    bool? isIOS,
    UploadKeepAlive Function()? ownForIos,
  }) : _isIOS = isIOS ?? isIOSHost,
       _ownForIos = ownForIos;

  final UploadKeepAlive _base;
  final bool _isIOS;
  final UploadKeepAlive Function()? _ownForIos;
  final Set<_AccountKeepAlive> _showing = {};

  /// The keep-alive one account's container reads.
  UploadKeepAlive forAccount() =>
      (_isIOS ? _ownForIos?.call() : null) ?? _AccountKeepAlive(this);

  Future<void> _show(_AccountKeepAlive from, String text, int? percent) {
    _showing.add(from);
    return _base.show(text: text, percent: percent);
  }

  Future<void> _hide(_AccountKeepAlive from) async {
    if (!_showing.remove(from) || _showing.isNotEmpty) return;
    await _base.hide();
  }
}

class _AccountKeepAlive implements UploadKeepAlive {
  _AccountKeepAlive(this._hub);

  final SharedUploadKeepAlive _hub;

  @override
  Future<void> show({required String text, int? percent}) =>
      _hub._show(this, text, percent);

  @override
  Future<void> hide() => _hub._hide(this);
}
