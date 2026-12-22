// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "gl_context_guard.h"

#include <gdk/gdk.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#include <epoxy/egl.h>

#include "draw_destroy_guard.h"

namespace {

void (*g_view_realize)(GtkWidget*) = nullptr;

void ReleaseEngine() {
  if (eglGetCurrentContext() != EGL_NO_CONTEXT) {
    eglMakeCurrent(eglGetCurrentDisplay(), EGL_NO_SURFACE, EGL_NO_SURFACE,
                   EGL_NO_CONTEXT);
  }
}

gboolean ReleaseEngineContext(GSignalInvocationHint* hint, guint n_values,
                              const GValue* values, gpointer data) {
  ReleaseEngine();
  return TRUE;
}

// A GLX context GTK leaves behind makes the engine's setup for the next window fail.
gboolean ReleaseGtkContext(GSignalInvocationHint* hint, guint n_values,
                           const GValue* values, gpointer data) {
  gdk_gl_context_clear_current();
  return TRUE;
}

// FlView's draw runs Flutter tasks while it waits for a frame, and one of those can open a window.
void RealizeView(GtkWidget* view) {
  const bool in_draw = draw_destroy_guard_drawing();
  // Outside a draw this is only what the last one left behind, perhaps of a window that is hidden by now.
  g_autoptr(GdkGLContext) drawing =
      in_draw ? gdk_gl_context_get_current() : nullptr;
  if (drawing != nullptr) g_object_ref(drawing);
  gdk_gl_context_clear_current();
  g_view_realize(view);
  if (!in_draw) return;
  ReleaseEngine();
  if (drawing != nullptr) gdk_gl_context_make_current(drawing);
}

void HookFrameClock(const char* signal, GSignalEmissionHook hook) {
  g_signal_add_emission_hook(g_signal_lookup(signal, GDK_TYPE_FRAME_CLOCK), 0,
                             hook, nullptr, nullptr);
}

}  // namespace

void gl_context_guard_install(GType view_type) {
  auto* view_class = GTK_WIDGET_CLASS(g_type_class_ref(view_type));
  g_view_realize = view_class->realize;
  view_class->realize = RealizeView;
#ifdef GDK_WINDOWING_X11
  if (!GDK_IS_X11_DISPLAY(gdk_display_get_default())) return;
  // g_signal_lookup only finds the signals of a class that has been loaded.
  g_type_class_unref(g_type_class_ref(GDK_TYPE_FRAME_CLOCK));
  HookFrameClock("paint", ReleaseEngineContext);
  HookFrameClock("after-paint", ReleaseGtkContext);
#endif
}
