// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Everything above the sign-in form's account fields that is about the
/// address: the destination, why the screen is showing, the address field, and
/// the error with the way past it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart';

import '../widgets/foreign_answer_choice.dart';
import '../widgets/server_identity_chip.dart';
import 'sign_in_destination.dart';
import 'sign_in_form_parts.dart';
import 'sign_in_reason_notices.dart';

class SignInAddressSection extends StatelessWidget {
  const SignInAddressSection({
    super.key,
    required this.title,
    required this.host,
    required this.version,
    required this.status,
    required this.expanded,
    required this.controller,
    required this.focusNode,
    required this.server,
    required this.error,
    required this.onChanged,
    required this.onAccepted,
    this.invitedTo,
    this.line,
  });

  final String title;
  final String host;
  final Version? version;
  final ServerIdentityStatus status;

  /// Whether the address field is on screen.
  final bool expanded;
  final TextEditingController controller;
  final FocusNode focusNode;

  /// The address in the field, null while it does not parse.
  final Uri? server;

  /// Why the server cannot be used.
  final String? error;
  final ValueChanged<String> onChanged;

  /// The person chose to use [server] although something else answers there.
  final VoidCallback onAccepted;

  /// See [SignInDestination.invitedTo].
  final Widget? invitedTo;
  final String? line;

  @override
  Widget build(BuildContext context) {
    final wayOut = switch ((server, error)) {
      (final server?, _?) => ForeignAnswerWayOut(
        server: server,
        onAccepted: onAccepted,
      ),
      _ => null,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SignInDestination(
          title: title,
          host: host,
          version: version,
          // A match read earlier says nothing about an address now in error.
          status: error != null && status == ServerIdentityStatus.confirmed
              ? ServerIdentityStatus.unknown
              : status,
          error: expanded ? null : error,
          errorAction: expanded ? null : wayOut,
          invitedTo: invitedTo,
          line: line,
        ),
        SignInReasonNotices(server: server),
        if (expanded) ...[
          SignInServerField(
            controller: controller,
            focusNode: focusNode,
            error: error,
            onChanged: onChanged,
          ),
          ?wayOut,
        ],
      ],
    );
  }
}
