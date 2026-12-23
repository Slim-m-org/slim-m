// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/// Run by scripts/lib/test_linux_runner_webviews.py under a private Xvfb.
/// Includes the channel itself, to see its view and capture timer.
#include "webkit_stand_in.h"

#include "../youtube_player_channel.cc"

namespace {

// Plays the engine's registrar, which holds a texture while it is registered.
struct StandInRegistrar {
  GObject parent;
};
struct StandInRegistrarClass {
  GObjectClass parent;
};
void stand_in_registrar_iface_init(FlTextureRegistrarInterface* iface) {
  iface->register_texture = [](FlTextureRegistrar*, FlTexture* texture) -> gboolean {
    g_object_ref(texture);
    return TRUE;
  };
  iface->mark_texture_frame_available =
      [](FlTextureRegistrar*, FlTexture*) -> gboolean { return TRUE; };
  iface->unregister_texture = [](FlTextureRegistrar*, FlTexture* texture) -> gboolean {
    g_object_unref(texture);
    return TRUE;
  };
}
G_DEFINE_TYPE_WITH_CODE(StandInRegistrar, stand_in_registrar, G_TYPE_OBJECT,
                        G_IMPLEMENT_INTERFACE(fl_texture_registrar_get_type(),
                                              stand_in_registrar_iface_init))
void stand_in_registrar_class_init(StandInRegistrarClass* klass) {}
void stand_in_registrar_init(StandInRegistrar* self) {}

GtkWidget* g_new_view = nullptr;
int g_old_views_gone = 0;

void ScheduleACapture() {
  if (g_player.capture == 0) OnInvalidate(nullptr, nullptr);
  CHECK(g_player.capture != 0);
}

void OnOldViewGone(GtkWidget* view, gpointer data) {
  ++g_old_views_gone;
  CHECK(g_player.view == g_new_view);
  CHECK(g_player.capture != 0);
}

void ReplaceTheView() {
  g_signal_connect(g_player.view, "destroy", G_CALLBACK(OnOldViewGone), nullptr);
  CHECK(Create("next") >= 0);
  g_new_view = g_player.view;
  ScheduleACapture();
}

void AViewPutOffInADrawLeavesTheNextOneAlone(MainWindow* main) {
  CHECK(Create("first") >= 0);
  MainWindow::Settle();
  main->RunInADraw(ReplaceTheView);
  CHECK(g_old_views_gone == 1);
  CHECK(g_player.view == g_new_view);
}

void TheMainWindowTakesTheViewAndItsCaptureWithIt(MainWindow* main) {
  CHECK(g_player.view != nullptr);
  ScheduleACapture();
  gtk_widget_destroy(main->window);
  CHECK(g_player.view == nullptr);
  CHECK(g_player.capture == 0);
}

}  // namespace

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);
  draw_destroy_guard_install();
  MainWindow main;
  g_player.overlay = GTK_OVERLAY(main.overlay);
  g_player.registrar = FL_TEXTURE_REGISTRAR(
      g_object_new(stand_in_registrar_get_type(), nullptr));
  AViewPutOffInADrawLeavesTheNextOneAlone(&main);
  TheMainWindowTakesTheViewAndItsCaptureWithIt(&main);
  if (g_failures == 0) std::printf("youtube_player_channel_test: ok\n");
  return g_failures == 0 ? 0 : 1;
}
