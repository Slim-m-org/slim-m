// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The environment a bot process needs, as one pasteable block.
library;

import '../providers/bot_compose_file.dart' show botAddress;
import 'settings_secret_reveal.dart';

/// Uses the variable names the bot templates read; see docs/bots/building-bots.md.
String botEnvBlock({required Uri url, required String token}) =>
    'SLIMM_URL=${botAddress(url)}\nSLIMM_BOT_TOKEN=$token\n';

/// [botEnvBlock] as a row of the one-time card, which already shows the token itself.
SecretField botEnvField({required Uri url, required String token}) =>
    SecretField(
      label: '.env',
      value: botEnvBlock(url: url, token: token),
      copyLabel: 'Copy .env lines',
      summary: 'SLIMM_URL, SLIMM_BOT_TOKEN',
    );
