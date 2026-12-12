// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The join flow's invite entry: [InviteDialog] redeems a code (or a
/// pasted/tapped invite link) and shows the Space's landing card before Join.
/// It only gathers and verifies; identity confirmation and the final choice
/// stay with the screen that opened it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../invite_link.dart';
import '../../settings/providers/display_preferences.dart';
import '../../../providers/providers.dart';
import '../../../routing/page_transitions.dart';
import '../../../server_address_input.dart';
import '../../../server_address_reduction.dart';
import '../../../server_scheme_policy.dart';
import '../../members/widgets/invite_landing_card.dart';
import '../../members/widgets/invite_landing_view.dart';
import '../../../widgets/image_decode.dart';
import '../../../widgets/space_icon.dart';
import '../widgets/invite_preview_image.dart';
import 'invite_code_check.dart';

const double _bannerDecodeWidth = 520;

/// The checked pair the landing card shows, and Join hands back.
typedef _Landing = ({
  api.InviteCommunity community,
  Uri server,
  String code,
  bool trial,
});

/// The address a landing card names, with its port when one was given.
String _hostLabel(Uri server) =>
    server.hasPort ? '${server.host}:${server.port}' : server.host;

/// Which part of the invite form a failure is about; [form] is for one neither field owns.
enum _InviteField { server, code, form }

/// Redeeming an invite: check the code against the server before asking anyone
/// to fill in a signup form, and accept the terms at the point of joining.
class InviteDialog extends ConsumerStatefulWidget {
  const InviteDialog({this.initial, this.fullScreen = false, super.key});

  /// Prefill from a tapped invite link. Fills the fields exactly the way a
  /// paste does - every check a typed address clears still runs on it.
  final ({Uri server, String code})? initial;

  /// Draws its own page with a close in the app bar; see [showInviteDialog].
  final bool fullScreen;

  @override
  ConsumerState<InviteDialog> createState() => InviteDialogState();
}

class InviteDialogState extends ConsumerState<InviteDialog> {
  late final _server = TextEditingController(
    text: widget.initial?.server.toString() ?? '',
  );
  late final _code = TextEditingController(text: widget.initial?.code ?? '');
  bool _accepted = false;
  bool _busy = false;

  /// Shown under the field it is about, the way sign-in shows its own.
  ({_InviteField field, String message})? _error;

  /// Set once the code checks out; the sheet then shows the landing card
  /// instead of the form, and Join hands the verified pair back.
  _Landing? _landing;

  /// True once a link has named the server, so the address is not asked for
  /// again; "Use a different server" brings the field back.
  late bool _serverFromLink = widget.initial != null;

  String? _errorFor(_InviteField field) =>
      _error?.field == field ? _error?.message : null;

  void _fail(_InviteField field, String message) =>
      setState(() => _error = (field: field, message: message));

  /// An edit answers the error on that field and any the form had.
  void _edited(_InviteField field, String text) {
    final shown = _error?.field;
    if (shown == field || shown == _InviteField.form) {
      setState(() => _error = null);
    }
    _absorbPastedLink(text);
  }

  @override
  void initState() {
    super.initState();
    // A link already names both halves, so it goes straight to the Space's card; the form shows only if the check fails.
    if (widget.initial != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_verify());
      });
    }
  }

  @override
  void dispose() {
    _server.dispose();
    _code.dispose();
    super.dispose();
  }

  /// Splits a pasted invite link across both fields, so somebody handed one
  /// string does not have to pull it apart by hand.
  ///
  /// Only fills the fields in. The server it names is exactly as untrusted as
  /// one typed here, so [_verify]'s scheme check, address reduction and live
  /// probe all still run on it - a link must not become a way past guards
  /// that typing has to clear. Anything that is not a link is left alone,
  /// since a bare code pasted into the code field is already correct.
  void _absorbPastedLink(String text) {
    final invite = parseInviteLink(text);
    if (invite == null) return;
    setState(() {
      _server.text = invite.server.toString();
      _code.text = invite.code;
      _serverFromLink = true;
      _error = null;
    });
  }

  String _joiningHost() {
    final host = parseServerAddress(_server.text)?.host ?? '';
    return host.isEmpty ? _server.text.trim() : host;
  }

  Future<void> _verify() async {
    if (localInviteCodeProblem(_code.text) case final problem?) {
      return _fail(_InviteField.code, problem);
    }
    final address = parseServerAddress(_server.text);
    if (address == null) {
      return _fail(_InviteField.server, serverAddressError(_server.text));
    }
    if (requireSecureScheme(address) case final schemeError?) {
      return _fail(_InviteField.server, schemeError);
    }
    setState(() {
      _busy = true;
      _error = null;
    });

    // Userinfo must never ride along on the probe or persist; see reduceServerAddress.
    final reduced = reduceServerAddress(address);
    final code = _code.text.trim();
    final serverText = _server.text;
    // The probe seam confirmServerIdentity uses, so a test can fake this untrusted transport the same way.
    final client = ref.read(probeApiProvider)(reduced);
    try {
      final check = await client.checkInvite(code);
      if (!mounted) return;
      // An edit while the check was out makes its answer about another invite.
      if (_code.text.trim() != code || _server.text != serverText) return;
      if (check is api.InviteUnusable) {
        return _fail(_InviteField.code, inviteUnusable);
      }
      if (check is api.InviteUsable) {
        final trial =
            check.community.allowTrial && await _spaceAllowsTrial(client);
        if (!mounted) return;
        setState(
          () => _landing = (
            community: check.community,
            server: reduced,
            code: code,
            trial: trial,
          ),
        );
      }
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.auth, 'verify the server', e, stack);
      if (!mounted) return;
      final field = e is api.TransportException
          ? _InviteField.server
          : _InviteField.form;
      _fail(field, inviteCheckFailure(e));
    } catch (e, stack) {
      api.reportFailure(api.LogTag.auth, 'verify the server', e, stack);
      if (mounted) _fail(_InviteField.form, inviteNotFromASpace);
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The invite's say is not enough: the Space's own switch has to be on too.
  Future<bool> _spaceAllowsTrial(api.SlimmApi client) async {
    try {
      return (await client.version()).trialAccounts;
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.auth, 'read the trial setting', e, stack);
      return false;
    }
  }

  void _finish(_Landing landing, {bool? trial}) {
    ref.read(pendingTrialChoiceProvider.notifier).state = landing.trial
        ? trial
        : null;
    Navigator.of(context).pop((landing.server, landing.code));
  }

  /// Terms are accepted at the point of joining - where the decision actually is, not buried in settings.
  Widget _termsTile() => CheckboxListTile(
    value: _accepted,
    onChanged: (v) => setState(() => _accepted = v ?? false),
    contentPadding: EdgeInsets.zero,
    controlAffinity: ListTileControlAffinity.leading,
    title: Text(
      'I accept the terms of use for this Space.',
      style: AppText.caption.copyWith(
        color: Theme.of(context).extension<AppTokens>()!.textSecondary,
      ),
    ),
  );

  Widget _buildLanding(_Landing landing) {
    final community = landing.community;
    return InviteLandingView(
      fill: widget.fullScreen,
      onBack: () => setState(() => _landing = null),
      onJoin: () => _finish(landing, trial: false),
      onTry: landing.trial ? () => _finish(landing, trial: true) : null,
      terms: _termsTile(),
      actionsEnabled: _accepted,
      card: InviteLandingCard(
        name: community.name,
        memberCount: community.memberCount,
        description: community.description,
        invitedBy: community.invitedBy,
        expiresAt: community.expiresAt,
        use24Hour: watchUse24Hour(ref, context),
        host: _hostLabel(landing.server),
        icon: community.iconUpdatedAt == null
            ? null
            : SpaceIconFrame(
                size: kInviteIconSize,
                child: InvitePreviewImage(
                  server: landing.server,
                  fetch: (client, maxBytes) =>
                      client.fetchInviteIcon(landing.code, maxBytes: maxBytes),
                  maxSide: decodeEdge(
                    context,
                    kInviteIconSize,
                    minRatio: 2,
                    oversample: 3,
                  ),
                ),
              ),
        banner: community.bannerUpdatedAt == null
            ? null
            : InvitePreviewImage(
                server: landing.server,
                fetch: (client, maxBytes) =>
                    client.fetchInviteBanner(landing.code, maxBytes: maxBytes),
                maxSide: decodeEdge(context, _bannerDecodeWidth),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final landing = _landing;
    final body = landing != null ? _buildLanding(landing) : _buildForm();
    return widget.fullScreen ? _FullScreenFrame(child: body) : body;
  }

  Widget _buildForm() {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final fields = [
      // A full-screen page carries the title in its app bar instead.
      if (!widget.fullScreen) ...[
        Text(
          'Redeem an invite',
          style: AppText.body.copyWith(
            color: tokens.textPrimary,
            fontWeight: AppWeights.semi,
          ),
        ),
        const SizedBox(height: AppSpacing.s12),
      ],
      if (_serverFromLink) ...[
        Text(
          'Joining ${_joiningHost()}',
          style: AppText.code.copyWith(color: tokens.textSecondary),
        ),
        if (_errorFor(_InviteField.server) case final error?) ...[
          const SizedBox(height: AppSpacing.s4),
          _InlineError(error),
        ],
        const SizedBox(height: AppSpacing.s12),
      ] else ...[
        AppInput(
          controller: _server,
          placeholder: 'chat.example',
          mono: true,
          keyboardType: TextInputType.url,
          semanticLabel: 'Server',
          errorText: _errorFor(_InviteField.server),
          onChanged: (text) => _edited(_InviteField.server, text),
        ),
        const SizedBox(height: AppSpacing.s12),
      ],
      AppInput(
        controller: _code,
        // Either field takes a whole link, because somebody pasting one has no reason to know which half it is.
        placeholder: 'Invite code, or paste an invite link',
        semanticLabel: 'Invite code',
        errorText: _errorFor(_InviteField.code),
        onChanged: (text) => _edited(_InviteField.code, text),
      ),
      const SizedBox(height: AppSpacing.s12),
      if (_errorFor(_InviteField.form) case final error?) ...[
        const SizedBox(height: AppSpacing.s4),
        _InlineError(error),
      ],
      const SizedBox(height: AppSpacing.s12),
      if (_serverFromLink) ...[
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton(
            label: 'Use a different server',
            variant: AppButtonVariant.ghost,
            onPressed: () => setState(() => _serverFromLink = false),
          ),
        ),
        const SizedBox(height: AppSpacing.s8),
      ],
    ];
    final proceed = AppButton(
      label: 'Continue',
      variant: AppButtonVariant.primary,
      full: widget.fullScreen,
      busy: _busy,
      onPressed: _verify,
    );
    if (widget.fullScreen) {
      // The app bar's close is the way out, so Continue stands alone at the thumb's edge.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.s16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: fields,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s16,
              0,
              AppSpacing.s16,
              AppSpacing.s16,
            ),
            child: proceed,
          ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...fields,
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.ghost,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.s8),
              Expanded(child: proceed),
            ],
          ),
        ],
      ),
    );
  }
}

/// A failure no input field carries, in the same red line a field's own error uses.
class _InlineError extends StatelessWidget {
  const _InlineError(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      liveRegion: true,
      child: Text(
        message,
        style: AppText.caption.copyWith(color: tokens.dangerText),
      ),
    );
  }
}

/// The page the redeem flow fills below [kCompactWidth]: a close in the app
/// bar, and Escape does the same for a narrow desktop window.
class _FullScreenFrame extends StatelessWidget {
  const _FullScreenFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    void close() => Navigator.of(context).maybePop();
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            leading: AppIconButton(
              icon: AppIcons.dismiss,
              semanticLabel: 'Close',
              onPressed: close,
            ),
            title: const Text('Redeem an invite'),
          ),
          // A window widened past a phone keeps the form at the dialog's width.
          body: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: kSheetMaxWidth),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shows [InviteDialog]: a dialog or sheet from [showAppSheet] at or above
/// [kCompactWidth], and below it a focused full-screen page rather than a
/// sheet (desktop-vs-mobile.md rule 7's compact shape: an invite expires and
/// asks for a decision).
Future<(Uri, String)?> showInviteDialog(
  BuildContext context, {
  ({Uri server, String code})? initial,
}) {
  if (MediaQuery.sizeOf(context).width >= kCompactWidth) {
    return showAppSheet<(Uri, String)>(
      context,
      builder: (context) => InviteDialog(initial: initial),
    );
  }
  return Navigator.of(context, rootNavigator: true).push<(Uri, String)>(
    fadeThroughRoute(
      context,
      (context) => InviteDialog(initial: initial, fullScreen: true),
    ),
  );
}
