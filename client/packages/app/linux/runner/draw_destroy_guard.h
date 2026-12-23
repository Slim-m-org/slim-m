// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_DRAW_DESTROY_GUARD_H_
#define RUNNER_DRAW_DESTROY_GUARD_H_

#include <gtk/gtk.h>

/// Puts off destroying a GTK window while any window is being drawn; it goes as
/// soon as the draw has returned. FlView's draw can wait up to 100 ms for a frame
/// and runs Flutter tasks meanwhile, so Dart could close a pop-out inside the
/// pop-out's own draw, which then went on with a freed GdkWindow.
///
/// The window is not hidden before that: on Wayland that would free the surface
/// the draw is using, and nothing reaches the screen until the draw is over.
/// A dialog run from inside a draw keeps closed windows up until it ends.
/// Dart's onWindowDestroyed never fires for a window that was put off.
///
/// Flutter's master branch still waits inside the draw, so an upgrade does not
/// make this unneeded; look for fl_task_runner_wait in the engine's renderers.
/// On Wayland its subsurface renderer waits in a size-allocate handler, outside
/// any draw, so this does not cover that wait and it needs its own cover.
void draw_destroy_guard_install();

/// Destroys [widget] once no window is being drawn, at once if none is. For a
/// widget inside a window, whose parent may be half way through drawing it.
void draw_destroy_guard_destroy(GtkWidget* widget);

/// Whether a window's draw is on the stack.
bool draw_destroy_guard_drawing();

#endif  // RUNNER_DRAW_DESTROY_GUARD_H_
