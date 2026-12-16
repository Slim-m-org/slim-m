// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'exceptions.dart';
import 'client_transport.dart';
import 'models.dart';

/// The two web app routes of decision 0149.
extension SlimmApiWebApps on SlimmApi {
  /// The web apps [channelId] offers this person, each with how many play it.
  Future<List<WebApp>> channelWebApps(String channelId) async =>
      WebApp.listFrom(
        await send('GET', '/channels/$channelId/web-apps'),
      );

  /// Opens [moduleId]'s web app in [channelId]: a page to load and a one-use ticket.
  Future<WebAppSession> openWebAppSession(
    String channelId,
    String moduleId,
  ) async {
    final session = WebAppSession.tryParse(
      await send('POST', '/channels/$channelId/web-apps/$moduleId/sessions'),
    );
    if (session == null) {
      throw const TransportException('The web app answer was unreadable.');
    }
    return session;
  }
}
