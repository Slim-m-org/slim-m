// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Space copied from Discord, Slack or both, as its server answers a member
/// who may have been there.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' show claimRequests, discordClaimCodes;

import 'link_modal_rig.dart' show linkedAccountJson;

class OldPlace {
  OldPlace(this.service, this.name, {this.brings, this.claimable = true});

  final String service;
  final String name;

  /// What linking an account brings; null for an account that was not there.
  int? brings;
  bool claimable;
  bool isClaimed = false;
}

class OldPlacesServer {
  OldPlacesServer(
    this.places, {
    this.linking = const {'discord', 'slack'},
    this.capabilities = const [claimRequests, discordClaimCodes],
    this.namesPlaces = true,
  });

  final List<OldPlace> places;
  final Set<String> linking;
  final List<String> capabilities;

  /// False for a server older than the one that names its copies.
  final bool namesPlaces;
  final links = <String>{};
  Map<String, Object?>? request;
  bool fails = false;

  static OldPlacesServer discord({int? brings = 1204}) =>
      OldPlacesServer([OldPlace('discord', 'Night Owls', brings: brings)]);

  http.Response? answer(http.Request request) => switch (request.url.path) {
    '/version' => _json({
      'name': 'slim-m',
      'version': '1',
      'protocol': 1,
      'space_name': 'Lamplight',
      'capabilities': capabilities,
      'discord_link_enabled': linking.contains('discord'),
      'slack_link_enabled': linking.contains('slack'),
    }),
    '/me/links' => _json([
      for (final service in links) linkedAccountJson(service),
    ]),
    '/me/claim-request' when fails => http.Response(
      '{"error":"internal"}',
      500,
    ),
    '/me/claim-request' => _json({
      'request': this.request,
      'claimable_from': [
        for (final place in places)
          if (place.claimable) place.service,
      ],
      if (namesPlaces)
        'copied_from': [
          for (final place in places)
            {
              'service': place.service,
              'name': place.name,
              'claimed': place.isClaimed ? {'messages': place.brings} : null,
            },
        ],
    }),
    final path when path.startsWith('/me/links/') => _link(path.split('/')),
    _ => null,
  };

  http.Response? _link(List<String> path) {
    if (path.last == 'start') {
      return _json({
        'url': 'https://example.test/${path[3]}',
        'expires_in_seconds': 60,
      });
    }
    if (path.last != 'complete') return null;
    link(path[3]);
    return _json(linkedAccountJson(path[3]));
  }

  void link(String service) {
    links.add(service);
    for (final place in places) {
      if (place.service == service && place.brings != null) {
        place.isClaimed = true;
      }
    }
  }
}

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);
