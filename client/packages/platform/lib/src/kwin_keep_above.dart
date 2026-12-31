// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps a window above the others on KDE Plasma's Wayland session, where a
/// client cannot ask for that itself: GTK's keep-above is X11 only.
///
/// KWin runs a short script that finds the window by process id and title and
/// sets its `keepAbove`, then the script is unloaded. Any other desktop has no
/// KWin on the session bus, so this answers false and nothing changes.
///
/// Keep-above still sits under a focused full screen window, and a script
/// cannot change a window's layer, so [kwinAboveFullScreen] adds a window rule
/// that puts the titled window in KWin's popup layer instead.
library;

import 'dart:io';

import 'package:dbus/dbus.dart';

import 'serial_queue.dart';

export 'kwin_window_rule.dart';

const _service = 'org.kde.KWin';
const _scripting = DBusObjectPath.unchecked('/Scripting');
const _scriptingInterface = 'org.kde.kwin.Scripting';
const _plugin = 'slimm-keep-above';

/// The KWin script that sets `keepAbove` to [above] on this process's windows titled [caption]; KWin adds a number, as in "title <2>", to all but one of them.
String keepAboveScript(
    {required int pid, required String caption, bool above = true}) {
  final title = caption.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
  return '''
const windows = workspace.windowList ? workspace.windowList() : workspace.clientList();
const title = '$title';
for (const w of windows) {
  const named = w.caption === title || w.caption.indexOf(title + ' <') === 0;
  if (w.pid === $pid && named) w.keepAbove = $above;
}
''';
}

// Pop-outs open close together; each load and unload must finish before the next one starts.
final _queue = SerialQueue();
var _loads = 0;

/// Asks KWin to keep this process's window titled [caption] above others, or with [above] false no longer to; false where KWin is not running, the script did not run, or KWin did not answer within [timeout].
Future<bool> kwinKeepAbove(
  String caption, {
  bool above = true,
  DBusClient? client,
  Duration timeout = const Duration(seconds: 10),
}) =>
    _queue.run(
      () => _keepAbove(caption, above, client)
          .timeout(timeout, onTimeout: () => false),
    );

Future<bool> _keepAbove(String caption, bool above, DBusClient? client) async {
  final bus = client ?? DBusClient.session();
  final plugin = '$_plugin-${_loads++}';
  final dir = await Directory.systemTemp.createTemp('slimm-kwin-');
  try {
    final file = File('${dir.path}/keep_above.js');
    await file.writeAsString(
        keepAboveScript(pid: pid, caption: caption, above: above));
    await _unload(bus, plugin);
    final loaded = await bus.callMethod(
      destination: _service,
      path: _scripting,
      interface: _scriptingInterface,
      name: 'loadScript',
      values: [DBusString(file.path), DBusString(plugin)],
      replySignature: DBusSignature('i'),
    );
    final id = (loaded.values.first as DBusInt32).value;
    if (id < 0) return false;
    try {
      return await _run(bus, id);
    } finally {
      await _unload(bus, plugin);
    }
  } on DBusMethodResponseException {
    return false;
  } finally {
    await dir.delete(recursive: true);
    if (client == null) await bus.close();
  }
}

/// Plasma 6 puts a loaded script at `/Scripting/Script<id>`, Plasma 5 at `/<id>`; true once one path ran it.
Future<bool> _run(DBusClient bus, int id) async {
  for (final path in ['/Scripting/Script$id', '/$id']) {
    try {
      await bus.callMethod(
        destination: _service,
        path: DBusObjectPath(path),
        interface: 'org.kde.kwin.Script',
        name: 'run',
        replySignature: DBusSignature(''),
      );
      return true;
    } on DBusMethodResponseException {
      continue;
    }
  }
  return false;
}

Future<void> _unload(DBusClient bus, String plugin) => bus.callMethod(
      destination: _service,
      path: _scripting,
      interface: _scriptingInterface,
      name: 'unloadScript',
      values: [DBusString(plugin)],
      replySignature: DBusSignature('b'),
    );
