// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Access": the host capabilities a module asks for, each with a
/// switch, so the admin decides what a module may do before it runs
/// (docs/decisions/0023-mediated-host-capabilities.md).
///
/// A capability the module declares but this client cannot describe is not
/// offered here: the host implements only the ones named below, so a switch for
/// anything else would approve nothing.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../widgets/settings_info_line.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_toggle_row.dart';

/// One grantable capability: its switch copy and the consent sentence. The
/// sentence takes the manifest's details for it (a host list), so a capability
/// that names targets states them.
typedef DockCapability = ({
  String label,
  String description,
  String Function(List<String> details) warning,
});

/// The capability that lets a module hear voice calls as text (decision 0105).
const dockCallAudioCapability = 'call.audio';

/// The capability that lets a module open a web app page in the client (decision 0149).
const dockWebAppCapability = 'web.app';

/// The host capabilities the server can grant, in the order they are listed.
/// Adding one is one entry here.
final dockHostCapabilities = <String, DockCapability>{
  'kv.store': (
    label: 'Remember data',
    description: 'A small private store for this module.',
    warning: (_) => 'Can keep its own private data on your server.',
  ),
  'message.post': (
    label: 'Post messages',
    description: 'Posts as whoever runs it, marked "via" this module.',
    warning: (_) =>
        'Can post messages in your space as whoever runs it, marked as '
        'this module.',
  ),
  api.kNetFetchCapability: (
    label: 'Reach the internet',
    description: 'Sends requests to the sites it names.',
    warning: _networkWarning,
  ),
  'schedule': (
    label: 'Run on its own',
    description: 'Runs on a timer and posts as itself.',
    warning: (_) =>
        'Can run on a timer with nobody asking, and post as itself in a '
        'channel you choose.',
  ),
  'events': (
    label: 'Hear about events',
    description: 'Is told when things happen in your space.',
    warning: _eventsWarning,
  ),
  'data.store': (
    label: 'Keep its own data',
    description: 'A private database for this module.',
    warning: _dataStoreWarning,
  ),
  'log.read': (
    label: 'See call history',
    description: 'Reads when members join and leave voice calls.',
    warning: (_) => 'Can see when members join and leave voice calls.',
  ),
  dockCallAudioCapability: (
    label: 'Hear voice calls',
    description: 'Turns speech in calls into text for this module.',
    warning: (_) =>
        'Can hear voice calls in the channels you choose and turn what '
        'people say into text it keeps. Everyone in a call is asked first.',
  ),
  dockWebAppCapability: (
    label: 'Open its own page',
    description: 'Shows its own page, such as a game, in the app.',
    warning: _webAppWarning,
  ),
  'interceptors': (
    label: 'Check messages',
    description: 'Can block, tag or change a message before it is posted.',
    warning: _interceptorsWarning,
  ),
  'permission.hook': (
    label: 'Restrict actions',
    description: 'Can stop members from sending, uploading or reacting.',
    warning: _permissionHookWarning,
  ),
  'room.state': (
    label: 'Share a live state',
    description: 'Keeps a small state everyone in a call or channel sees.',
    warning: (_) =>
        'Can keep a small state in calls and channels, such as a game board, '
        'that everyone there can see.',
  ),
};

String _webAppWarning(List<String> sharing) =>
    'Open its own page inside the app. The page runs on each member\'s '
    'device, sees the display names of the people using it, can pass messages '
    'between them, and can keep data for each member. '
    '${sharing.isEmpty ? '' : 'Some of that data, such as scores, can be read by everyone who can open it, next to the name of who it belongs to. '}'
    'It cannot see messages or accounts.';

String _interceptorsWarning(List<String> reads) => reads.contains('content')
    ? 'Can read the messages members send, and block, tag or change them '
          'before they are posted.'
    : 'Can block, tag or change messages before they are posted, without '
          'reading their text.';

const _actionPhrases = {
  'message.send': 'sending messages',
  'attachment.upload': 'uploading files',
  'reaction.add': 'adding reactions',
  'voice.join': 'joining voice channels',
};

String _permissionHookWarning(List<String> actions) {
  final phrases = [
    for (final action in actions) _actionPhrases[action] ?? action,
  ];
  return 'Can stop members from ${_andList(phrases, fallback: 'acting')}. '
      'It can only take permission away, never add it.';
}

const _eventPhrases = {
  'message.created': 'messages are posted',
  'message.deleted': 'messages are deleted',
  'reaction.changed': 'reactions change',
  'voice.session.closed': 'voice calls end',
};

String _eventsWarning(List<String> events) {
  final phrases = [
    for (final event in events)
      if (event != 'member.joined' && event != 'member.left')
        _eventPhrases[event] ?? event,
  ];
  final joined = events.contains('member.joined');
  final left = events.contains('member.left');
  if (joined && left) {
    phrases.insert(phrases.isEmpty ? 0 : 1, 'members join or leave');
  } else if (joined || left) {
    phrases.insert(
      phrases.isEmpty ? 0 : 1,
      joined ? 'members join' : 'members leave',
    );
  }
  return 'Can be told when ${_andList(phrases, fallback: 'things happen', oxford: true)}.';
}

String _dataStoreWarning(List<String> details) => details.isEmpty
    ? 'Can keep its own data on your server.'
    : 'Can keep its own data on your server, up to ${details.single} MB.';

String _andList(
  List<String> items, {
  required String fallback,
  bool oxford = false,
}) => switch (items.length) {
  0 => fallback,
  1 => items.single,
  _ =>
    '${items.take(items.length - 1).join(', ')}'
        '${oxford && items.length > 2 ? ',' : ''} and ${items.last}',
};

/// The second, separate yes for `net.fetch` to reach private addresses.
const dockLocalNetworkLabel = 'Private network';
const dockLocalNetworkWarning =
    'Can also reach devices on your private network, like a NAS or media '
    'server. Never this server, its host or anything you block.';

String _networkWarning(List<String> hosts) {
  final names = _andList(hosts, fallback: 'the sites it names');
  return 'Can send data from your server to $names.';
}

/// What [capability]'s sentence names for [manifest]: the hosts of `net.fetch`, or that a web app shares data.
List<String> dockCapabilityDetails(
  api.DockManifest manifest,
  String capability,
) => capability == api.kNetFetchCapability
    ? manifest.network?.hosts ?? const []
    : switch (capability) {
        'events' => manifest.subscriptions,
        dockWebAppCapability => [if (manifest.webAppSharesData) 'shared'],
        'data.store' => [if (manifest.dataMaxMb case final mb?) '$mb'],
        'interceptors' => {
          for (final hook in manifest.interceptors) ...hook.reads,
        }.toList(),
        'permission.hook' => [
          for (final hook in manifest.permissionHooks) hook.hook,
        ],
        _ => const [],
      };

/// The consent sentence for [capability], or null when this client has none.
String? dockCapabilityWarning(
  String capability, {
  List<String> details = const [],
}) => dockHostCapabilities[capability]?.warning(details);

/// The capabilities among [declared] the host can grant, in listed order.
List<String> grantableHostCapabilities(Iterable<String> declared) => [
  for (final capability in dockHostCapabilities.keys)
    if (declared.contains(capability)) capability,
];

class DockHostAccessCard extends StatelessWidget {
  const DockHostAccessCard({
    super.key,
    required this.manifest,
    required this.approved,
    required this.onChanged,
    required this.moduleName,
    this.localNetworkApproved = false,
    this.onLocalNetworkChanged,
    this.reapprove = const [],
    this.onApproveAgain,
    this.enabled = true,
  });

  final api.DockManifest manifest;
  final Set<String> approved;
  final void Function(String capability, bool approved) onChanged;
  final String moduleName;

  /// Whether the second, local network yes is on.
  final bool localNetworkApproved;
  final ValueChanged<bool>? onLocalNetworkChanged;

  /// Capabilities this version needs approved again.
  final List<String> reapprove;

  /// Approves [reapprove] in one press, shown beside the notice.
  final VoidCallback? onApproveAgain;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final grantable = grantableHostCapabilities(manifest.capabilities);
    if (grantable.isEmpty) return const SizedBox.shrink();
    return SettingsSectionCard(
      title: 'Access',
      children: [
        if (reapprove.isNotEmpty) ...[
          SettingsInfoLine(
            'This version needs ${_labels(reapprove)} approved again.',
            warn: true,
          ),
          if (onApproveAgain != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s16,
                0,
                AppSpacing.s16,
                AppSpacing.s12,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: AppButton(
                  label: 'Approve',
                  onPressed: enabled ? onApproveAgain : null,
                ),
              ),
            ),
        ],
        for (final capability in grantable) ...[
          SettingsToggleRow(
            label: dockHostCapabilities[capability]!.label,
            description: _description(capability),
            value: approved.contains(capability),
            onChanged: enabled ? (v) => onChanged(capability, v) : null,
            semanticLabel:
                '${dockHostCapabilities[capability]!.label} for $moduleName',
          ),
          if (capability == api.kNetFetchCapability && showsLocalNetwork)
            SettingsToggleRow(
              label: dockLocalNetworkLabel,
              description: dockLocalNetworkWarning,
              value: localNetworkApproved,
              onChanged: enabled ? onLocalNetworkChanged : null,
              semanticLabel: '$dockLocalNetworkLabel for $moduleName',
            ),
        ],
      ],
    );
  }

  /// The local switch exists only while its parent switch is on.
  bool get showsLocalNetwork =>
      (manifest.network?.local ?? false) &&
      approved.contains(api.kNetFetchCapability);

  String _description(String capability) {
    final details = dockCapabilityDetails(manifest, capability);
    final entry = dockHostCapabilities[capability]!;
    return details.isEmpty ? entry.description : entry.warning(details);
  }

  static String _labels(List<String> capabilities) => capabilities
      .map((c) => dockHostCapabilities[c]?.label ?? c)
      .join(' and ');
}
