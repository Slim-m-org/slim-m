// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Starts a compositor-driven move or resize on an undecorated GTK window, and
/// keeps KWin from framing it.
///
/// The framework's window controller hides its GTK handle behind `windowHandle`
/// and offers no drag call, and an undecorated window has no border to grab, so
/// this calls the same two GTK functions window_manager uses for the main window.
library;

import 'dart:async' show Timer;
import 'dart:ffi' as ffi;
import 'dart:ui' show Size;

import '../desktop_window_port.dart' show ResizeEdge;

typedef _Ptr = ffi.Pointer<ffi.Void>;
typedef _IntOut = ffi.Pointer<ffi.Int32>;
typedef _DoubleOut = ffi.Pointer<ffi.Double>;

class GtkWindowDrag {
  /// [view] is the `FlView` that hears this window's pointer.
  GtkWindowDrag(this._window, {required ffi.Pointer<ffi.Void> view})
    : _view = view;

  final _Ptr _window;
  final _Ptr _view;
  bool _gone = false;

  /// Called as the window goes, after which its handles must not be used.
  void dispose() => _gone = true;

  void move() {
    final at = _PointerState.read();
    _beginMove(_window, 1, at.x, at.y, at.time);
    _releaseButtonSoon();
  }

  /// The window manager keeps the release to itself once it has the pointer,
  /// and Flutter drops the next press while it thinks the button is down.
  void _releaseButtonSoon() => Timer.run(() {
    if (!_gone) _releaseButton(_view, _widgetWindow(_window));
  });

  /// Tells a Wayland compositor the app draws its own frame; must run before the
  /// window first maps, since GTK only announces the mode then.
  void claimFrame() {
    if (!_gdk.providesSymbol('gdk_wayland_window_announce_csd')) return;
    if (!onWayland) return;
    _announceCsd(_widgetWindow(_window));
  }

  /// Asks the window manager to keep the window above others, or no longer; X11 honours it, Wayland ignores it.
  void keepAbove(bool above) => _setKeepAbove(_window, above ? 1 : 0);

  /// Whether this session runs on Wayland, where [keepAbove] does nothing.
  bool get onWayland =>
      _gdk.providesSymbol('gdk_wayland_display_get_type') &&
      _isInstanceOf(_defaultDisplay(), _waylandDisplayType()) != 0;

  /// Locks the window's shape to [aspect] and snaps it there now, keeping its width.
  void fitAspect(double aspect, {required Size min}) {
    limitShape(min: min, aspect: aspect);
    final now = size;
    resizeTo(Size(now.width, now.width / aspect));
  }

  /// Whether the window is as large as the screen it is on.
  bool get fillsScreen {
    final monitor = _monitorAt(_defaultDisplay(), _widgetWindow(_window));
    if (monitor == ffi.nullptr) return true;
    final area = _gMalloc(4 * ffi.sizeOf<ffi.Int32>()).cast<ffi.Int32>();
    try {
      _monitorGeometry(monitor, area);
      return size == Size(area[2].toDouble(), area[3].toDouble());
    } finally {
      _gFree(area.cast());
    }
  }

  /// Holds later resizes to at least [min] and, when given, to the shape [aspect].
  void limitShape({required Size min, double? aspect}) =>
      _withHints(min, aspect, (hints, mask) {
        _setGeometryHints(_window, ffi.nullptr, hints, mask);
      });

  /// Lets go of the shape at once. GTK passes hints on only with its next
  /// layout, which can be after the compositor has answered a full screen request.
  void freeShape({required Size min}) => _withHints(min, null, (hints, mask) {
    _setGeometryHints(_window, ffi.nullptr, hints, mask);
    _setSurfaceHints(_widgetWindow(_window), hints, mask);
  });

  void _withHints(
    Size min,
    double? aspect,
    void Function(_Ptr hints, int mask) use,
  ) {
    final hints = _gMalloc(_geometryBytes);
    try {
      final ints = hints.cast<ffi.Int32>();
      for (var i = 0; i < _geometryInts; i++) {
        ints[i] = 0;
      }
      ints[0] = min.width.round();
      ints[1] = min.height.round();
      final aspects = (hints.cast<ffi.Uint8>() + _aspectOffset)
          .cast<ffi.Double>();
      aspects[0] = aspect ?? 0;
      aspects[1] = aspect ?? 0;
      // Without a base size of its own, an X11 window manager may take the shape from what is left above the minimum.
      const sizes = _hintMinSize | _hintBaseSize;
      use(hints, aspect == null ? sizes : sizes | _hintAspect);
    } finally {
      _gFree(hints);
    }
  }

  Size get size {
    final out = _gMalloc(ffi.sizeOf<ffi.Int32>() * 2).cast<ffi.Int32>();
    try {
      _getSize(_window, out, out + 1);
      return Size(out[0].toDouble(), out[1].toDouble());
    } finally {
      _gFree(out.cast());
    }
  }

  void resizeTo(Size size) =>
      _resizeWindow(_window, size.width.round(), size.height.round());

  void resize(ResizeEdge edge) {
    final at = _PointerState.read();
    _beginResize(_window, gdkWindowEdge(edge), 1, at.x, at.y, at.time);
    _releaseButtonSoon();
  }
}

/// Sends the box in which [view] hears the pointer a release, as window_manager
/// does for the main window after a drag.
void _releaseButton(_Ptr view, _Ptr surface) {
  final children = _containerChildren(view);
  if (children == ffi.nullptr) return;
  final eventBox = children.cast<_Ptr>().value;
  _listFree(children);
  final pointer = _seatPointer(_defaultSeat(_defaultDisplay()));
  final event = _newEvent(_buttonRelease);
  final signal = _strdup(_releaseSignal);
  final handled = _gMalloc(ffi.sizeOf<ffi.Int32>());
  try {
    final bytes = event.cast<ffi.Uint8>();
    final at = (bytes + _eventXOffset).cast<ffi.Double>();
    _positionInWindow(surface, pointer, at, at + 1, ffi.nullptr);
    (bytes + _eventButtonOffset).cast<ffi.Uint32>().value = 1;
    _setEventDevice(event, pointer);
    _emitByName(eventBox, signal, event, handled);
  } finally {
    _gFree(handled);
    _gFree(signal);
    _freeEvent(event);
  }
}

_Ptr _strdup(String ascii) {
  final units = [...ascii.codeUnits, 0];
  final out = _gMalloc(units.length);
  out.cast<ffi.Uint8>().asTypedList(units.length).setAll(0, units);
  return out;
}

/// `GDK_BUTTON_RELEASE`, and where a `GdkEventButton` keeps x, then y, and its button.
const _buttonRelease = 7;
const _eventXOffset = 24;
const _eventButtonOffset = 52;
const _releaseSignal = 'button-release-event';

/// The `GdkWindowEdge` value GTK expects for [edge].
int gdkWindowEdge(ResizeEdge edge) => switch (edge) {
  ResizeEdge.topLeft => 0,
  ResizeEdge.top => 1,
  ResizeEdge.topRight => 2,
  ResizeEdge.left => 3,
  ResizeEdge.right => 4,
  ResizeEdge.bottomLeft => 5,
  ResizeEdge.bottom => 6,
  ResizeEdge.bottomRight => 7,
};

/// `GdkGeometry`: eight `gint` fields, then `min_aspect` and `max_aspect` as doubles, then `win_gravity`.
const _geometryInts = 8;
const _aspectOffset = _geometryInts * 4;
const _geometryBytes = _aspectOffset + 2 * 8 + 8;
const _hintMinSize = 1 << 1;
const _hintBaseSize = 1 << 3;
const _hintAspect = 1 << 4;

class _PointerState {
  _PointerState(this.x, this.y, this.time);

  final int x;
  final int y;
  final int time;

  static _PointerState read() {
    final device = _seatPointer(_defaultSeat(_defaultDisplay()));
    final out = _gMalloc(ffi.sizeOf<ffi.Int32>() * 2).cast<ffi.Int32>();
    try {
      _devicePosition(device, ffi.nullptr, out, out + 1);
      return _PointerState(out[0], out[1], _monotonicMicros() & 0xFFFFFFFF);
    } finally {
      _gFree(out.cast());
    }
  }
}

final _gtk = ffi.DynamicLibrary.open('libgtk-3.so.0');
final _gdk = ffi.DynamicLibrary.open('libgdk-3.so.0');
final _glib = ffi.DynamicLibrary.open('libglib-2.0.so.0');
final _gobject = ffi.DynamicLibrary.open('libgobject-2.0.so.0');

final _beginMove = _gtk
    .lookupFunction<
      ffi.Void Function(_Ptr, ffi.Int32, ffi.Int32, ffi.Int32, ffi.Uint32),
      void Function(_Ptr, int, int, int, int)
    >('gtk_window_begin_move_drag');
final _beginResize = _gtk
    .lookupFunction<
      ffi.Void Function(
        _Ptr,
        ffi.Int32,
        ffi.Int32,
        ffi.Int32,
        ffi.Int32,
        ffi.Uint32,
      ),
      void Function(_Ptr, int, int, int, int, int)
    >('gtk_window_begin_resize_drag');
final _setKeepAbove = _gtk
    .lookupFunction<
      ffi.Void Function(_Ptr, ffi.Int32),
      void Function(_Ptr, int)
    >('gtk_window_set_keep_above');
final _setGeometryHints = _gtk
    .lookupFunction<
      ffi.Void Function(_Ptr, _Ptr, _Ptr, ffi.Int32),
      void Function(_Ptr, _Ptr, _Ptr, int)
    >('gtk_window_set_geometry_hints');
final _setSurfaceHints = _gdk
    .lookupFunction<
      ffi.Void Function(_Ptr, _Ptr, ffi.Int32),
      void Function(_Ptr, _Ptr, int)
    >('gdk_window_set_geometry_hints');
final _monitorAt = _gdk
    .lookupFunction<_Ptr Function(_Ptr, _Ptr), _Ptr Function(_Ptr, _Ptr)>(
      'gdk_display_get_monitor_at_window',
    );
final _monitorGeometry = _gdk
    .lookupFunction<
      ffi.Void Function(_Ptr, _IntOut),
      void Function(_Ptr, _IntOut)
    >('gdk_monitor_get_geometry');
final _containerChildren = _gtk
    .lookupFunction<_Ptr Function(_Ptr), _Ptr Function(_Ptr)>(
      'gtk_container_get_children',
    );
final _listFree = _glib
    .lookupFunction<ffi.Void Function(_Ptr), void Function(_Ptr)>(
      'g_list_free',
    );
final _newEvent = _gdk
    .lookupFunction<_Ptr Function(ffi.Int32), _Ptr Function(int)>(
      'gdk_event_new',
    );
final _freeEvent = _gdk
    .lookupFunction<ffi.Void Function(_Ptr), void Function(_Ptr)>(
      'gdk_event_free',
    );
final _setEventDevice = _gdk
    .lookupFunction<ffi.Void Function(_Ptr, _Ptr), void Function(_Ptr, _Ptr)>(
      'gdk_event_set_device',
    );
final _positionInWindow = _gdk
    .lookupFunction<
      _Ptr Function(_Ptr, _Ptr, _DoubleOut, _DoubleOut, _Ptr),
      _Ptr Function(_Ptr, _Ptr, _DoubleOut, _DoubleOut, _Ptr)
    >('gdk_window_get_device_position_double');
final _emitByName = _gobject
    .lookupFunction<
      ffi.Void Function(_Ptr, _Ptr, ffi.VarArgs<(_Ptr, _Ptr)>),
      void Function(_Ptr, _Ptr, _Ptr, _Ptr)
    >('g_signal_emit_by_name');
final _getSize = _gtk
    .lookupFunction<
      ffi.Void Function(_Ptr, _IntOut, _IntOut),
      void Function(_Ptr, _IntOut, _IntOut)
    >('gtk_window_get_size');
final _resizeWindow = _gtk
    .lookupFunction<
      ffi.Void Function(_Ptr, ffi.Int32, ffi.Int32),
      void Function(_Ptr, int, int)
    >('gtk_window_resize');
final _widgetWindow = _gtk
    .lookupFunction<_Ptr Function(_Ptr), _Ptr Function(_Ptr)>(
      'gtk_widget_get_window',
    );
final _waylandDisplayType = _gdk
    .lookupFunction<ffi.Size Function(), int Function()>(
      'gdk_wayland_display_get_type',
    );
final _announceCsd = _gdk
    .lookupFunction<ffi.Void Function(_Ptr), void Function(_Ptr)>(
      'gdk_wayland_window_announce_csd',
    );
final _isInstanceOf = _gobject
    .lookupFunction<
      ffi.Int32 Function(_Ptr, ffi.Size),
      int Function(_Ptr, int)
    >('g_type_check_instance_is_a');
final _defaultDisplay = _gdk.lookupFunction<_Ptr Function(), _Ptr Function()>(
  'gdk_display_get_default',
);
final _defaultSeat = _gdk
    .lookupFunction<_Ptr Function(_Ptr), _Ptr Function(_Ptr)>(
      'gdk_display_get_default_seat',
    );
final _seatPointer = _gdk
    .lookupFunction<_Ptr Function(_Ptr), _Ptr Function(_Ptr)>(
      'gdk_seat_get_pointer',
    );
final _devicePosition = _gdk
    .lookupFunction<
      ffi.Void Function(_Ptr, _Ptr, _IntOut, _IntOut),
      void Function(_Ptr, _Ptr, _IntOut, _IntOut)
    >('gdk_device_get_position');
final _monotonicMicros = _glib
    .lookupFunction<ffi.Int64 Function(), int Function()>(
      'g_get_monotonic_time',
    );
final _gMalloc = _glib
    .lookupFunction<_Ptr Function(ffi.Size), _Ptr Function(int)>('g_malloc');
final _gFree = _glib
    .lookupFunction<ffi.Void Function(_Ptr), void Function(_Ptr)>('g_free');
