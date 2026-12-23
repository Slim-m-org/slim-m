// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/// Run by scripts/lib/test_linux_runner_gl_guard.py under a private Xvfb, and
/// under a private weston for the cases that Wayland shares.
/// Plays the engine's part: it leaves an EGL context current on the main thread,
/// as closing or opening a pop-out does, while GTK draws with GL. An argument
/// names a case to run without the guard. Exits 77 where there is no GL driver.
#include <epoxy/egl.h>
#include <epoxy/gl.h>
#include <gdk/gdkwayland.h>
#include <gdk/gdkx.h>
#include <gtk/gtk.h>

#include <cstdio>

#include "../draw_destroy_guard.h"
#include "../gl_context_guard.h"

namespace {

constexpr int kNoDriver = 77;
constexpr int kSide = 64;

EGLDisplay g_display = EGL_NO_DISPLAY;
EGLContext g_engine = EGL_NO_CONTEXT;
GdkGLContext* g_context = nullptr;
GtkWidget* g_opens_in_draw = nullptr;
bool g_opens_before_gl = false;
bool g_view_got_its_context = false;
bool g_context_given_back = false;
EGLContext g_seen_while_painting = EGL_NO_CONTEXT;
GLenum g_paint_error = GL_NO_ERROR;
int g_frames = 0;

// Stands in for FlView, whose realize sets up its compositor in the engine's context and leaves that current.
typedef GtkDrawingArea StandInView;
typedef GtkDrawingAreaClass StandInViewClass;
G_DEFINE_TYPE(StandInView, stand_in_view, GTK_TYPE_DRAWING_AREA)
void stand_in_view_realize(GtkWidget* widget) {
  GTK_WIDGET_CLASS(stand_in_view_parent_class)->realize(widget);
  g_view_got_its_context =
      eglMakeCurrent(g_display, EGL_NO_SURFACE, EGL_NO_SURFACE, g_engine);
}
void stand_in_view_class_init(StandInViewClass* klass) {
  GTK_WIDGET_CLASS(klass)->realize = stand_in_view_realize;
}
void stand_in_view_init(StandInView* self) {}

GtkWidget* NewView() {
  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  GtkWidget* view = GTK_WIDGET(g_object_new(stand_in_view_get_type(), nullptr));
  gtk_container_add(GTK_CONTAINER(window), view);
  return view;
}

void OpenTheViewInTheDraw() {
  if (g_opens_in_draw == nullptr) return;
  GdkGLContext* const before = gdk_gl_context_get_current();
  const EGLContext before_egl = eglGetCurrentContext();
  gtk_widget_realize(g_opens_in_draw);
  g_opens_in_draw = nullptr;
  g_context_given_back = gdk_gl_context_get_current() == before &&
                         eglGetCurrentContext() == before_egl;
}

// Shows a texture through GTK as FlView's draw does, with room for a Flutter task before it.
gboolean Draw(GtkWidget* area, cairo_t* cr, gpointer data) {
  g_seen_while_painting = eglGetCurrentContext();
  if (g_opens_before_gl) {
    gdk_gl_context_clear_current();
    OpenTheViewInTheDraw();
  }
  gdk_gl_context_make_current(g_context);
  OpenTheViewInTheDraw();
  GLuint texture = 0;
  glGenTextures(1, &texture);
  glBindTexture(GL_TEXTURE_2D, texture);
  glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, kSide, kSide, 0, GL_RGBA,
               GL_UNSIGNED_BYTE, nullptr);
  gdk_cairo_draw_from_gl(cr, gtk_widget_get_window(area), texture, GL_TEXTURE, 1,
                         0, 0, kSide, kSide);
  g_paint_error = glGetError();
  glDeleteTextures(1, &texture);
  gdk_gl_context_clear_current();
  ++g_frames;
  return TRUE;
}

void PumpFrame(GtkWidget* window) {
  const int before = g_frames;
  gtk_widget_queue_draw(window);
  while (g_frames == before) gtk_main_iteration();
  while (gtk_events_pending()) gtk_main_iteration();
}

EGLDisplay EngineDisplay() {
  GdkDisplay* display = gdk_display_get_default();
  if (GDK_IS_WAYLAND_DISPLAY(display)) {
    return eglGetPlatformDisplayEXT(EGL_PLATFORM_WAYLAND_EXT,
                                    gdk_wayland_display_get_wl_display(display),
                                    nullptr);
  }
  return eglGetPlatformDisplayEXT(
      EGL_PLATFORM_X11_EXT, gdk_x11_display_get_xdisplay(display), nullptr);
}

EGLContext EngineContext(EGLDisplay display) {
  const EGLint attributes[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
                               EGL_NONE};
  EGLConfig config = nullptr;
  EGLint count = 0;
  if (!eglChooseConfig(display, attributes, &config, 1, &count) || count == 0) {
    return EGL_NO_CONTEXT;
  }
  const EGLint version[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
  return eglCreateContext(display, config, EGL_NO_CONTEXT, version);
}

int LeavesTheEngineContextWhereGtkPaints(GtkWidget* window) {
  for (int closed = 0; closed < 20; ++closed) {
    if (!eglMakeCurrent(g_display, EGL_NO_SURFACE, EGL_NO_SURFACE, g_engine)) {
      std::fprintf(stderr, "GTK's context was still current after a frame\n");
      return 1;
    }
    PumpFrame(window);
    if (g_seen_while_painting != EGL_NO_CONTEXT) {
      std::fprintf(stderr, "the engine's context was current as GTK painted\n");
      return 1;
    }
  }
  return 0;
}

int OpensAViewInAPaint(GtkWidget* window, bool before_gl) {
  g_opens_before_gl = before_gl;
  g_opens_in_draw = NewView();
  PumpFrame(window);
  if (!g_view_got_its_context) {
    std::fprintf(stderr, "a view opened in a paint had GTK's context in its way\n");
    return 1;
  }
  if (!g_context_given_back || g_paint_error != GL_NO_ERROR) {
    std::fprintf(stderr, "the paint a view was opened in lost its context: %x\n",
                 g_paint_error);
    return 1;
  }
  return 0;
}

int OpensAViewWhileTheLastPaintedWindowIsHidden(GtkWidget* window) {
  PumpFrame(window);
  gtk_widget_hide(window);
  gtk_widget_realize(NewView());
  const bool kept_its_context = eglGetCurrentContext() == g_engine;
  while (gtk_events_pending()) gtk_main_iteration();
  if (!g_view_got_its_context || !kept_its_context) {
    std::fprintf(stderr, "a view opened between paints lost its context\n");
    return 1;
  }
  return 0;
}

}  // namespace

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);
  const char* only = argc > 1 ? argv[1] : nullptr;
  if (only == nullptr) {
    draw_destroy_guard_install();
    gl_context_guard_install(stand_in_view_get_type());
  }

  g_display = EngineDisplay();
  if (!eglInitialize(g_display, nullptr, nullptr)) return kNoDriver;
  g_engine = EngineContext(g_display);
  if (g_engine == EGL_NO_CONTEXT) return kNoDriver;

  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  GtkWidget* area = gtk_drawing_area_new();
  gtk_widget_set_size_request(area, kSide, kSide);
  gtk_container_add(GTK_CONTAINER(window), area);
  gtk_widget_realize(area);
  g_autoptr(GError) error = nullptr;
  g_context = gdk_window_create_gl_context(gtk_widget_get_window(area), &error);
  if (g_context == nullptr || !gdk_gl_context_realize(g_context, &error)) {
    std::fprintf(stderr, "no GTK GL: %s\n", error->message);
    return kNoDriver;
  }
  g_signal_connect(area, "draw", G_CALLBACK(Draw), nullptr);
  gtk_widget_show_all(window);
  PumpFrame(window);

  int failed = 0;
  const bool x11 = GDK_IS_X11_DISPLAY(gdk_display_get_default());
  if (x11 && (only == nullptr || g_str_equal(only, "between-paints"))) {
    failed = LeavesTheEngineContextWhereGtkPaints(window);
  }
  if (failed == 0 && (only == nullptr || g_str_equal(only, "in-a-paint"))) {
    failed = OpensAViewInAPaint(window, false);
  }
  if (failed == 0 && only == nullptr) {
    failed = OpensAViewInAPaint(window, true);
  }
  if (failed == 0 && only == nullptr) {
    failed = OpensAViewWhileTheLastPaintedWindowIsHidden(window);
  }
  if (failed == 0) std::printf("gl_context_guard_test: ok\n");
  return failed;
}
