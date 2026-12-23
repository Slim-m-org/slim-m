// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_GL_CONTEXT_GUARD_H_
#define RUNNER_GL_CONTEXT_GUARD_H_

#include <gtk/gtk.h>

/// Gives a paint its GL context back when a [view_type] (FlView) is set up in
/// the middle of it. The engine leaves its own EGL context current, and the paint
/// then showed the wrong picture on Wayland and ended the process on X11.
///
/// On X11 it also keeps the engine's EGL context and GTK's GLX context off the
/// main thread at the same time: closing a pop-out left EGL current, and the next
/// GTK paint then failed with BadAccess, which ends the process.
///
/// Needs draw_destroy_guard_install to know when a paint is going on. Drop this
/// once the pinned Flutter's fl_opengl_manager.cc has no
/// fl_opengl_manager_make_platform_current, as its master branch already does.
void gl_context_guard_install(GType view_type);

#endif  // RUNNER_GL_CONTEXT_GUARD_H_
