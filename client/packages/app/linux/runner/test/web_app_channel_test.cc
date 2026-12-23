// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/// Run by scripts/lib/test_linux_runner_webviews.py under a private Xvfb.
/// Includes the channel itself, to see its view.
#include "webkit_stand_in.h"

#include "../web_app_channel.cc"

namespace {

GtkWidget* g_new_view = nullptr;
int g_old_views_gone = 0;

void OnOldViewGone(GtkWidget* view, gpointer data) {
  ++g_old_views_gone;
  CHECK(g_app.view == g_new_view);
}

void ReplaceTheView() {
  g_signal_connect(g_app.view, "destroy", G_CALLBACK(OnOldViewGone), nullptr);
  CHECK(Open("https://example.invalid/next"));
  g_new_view = g_app.view;
}

void AViewPutOffInADrawLeavesTheNextOneAlone(MainWindow* main) {
  CHECK(Open("https://example.invalid/first"));
  MainWindow::Settle();
  main->RunInADraw(ReplaceTheView);
  CHECK(g_old_views_gone == 1);
  CHECK(g_app.view == g_new_view);
}

void TheMainWindowTakesTheViewWithIt(MainWindow* main) {
  CHECK(g_app.view != nullptr);
  gtk_widget_destroy(main->window);
  CHECK(g_app.view == nullptr);
}

}  // namespace

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);
  draw_destroy_guard_install();
  MainWindow main;
  g_app.overlay = GTK_OVERLAY(main.overlay);
  AViewPutOffInADrawLeavesTheNextOneAlone(&main);
  TheMainWindowTakesTheViewWithIt(&main);
  if (g_failures == 0) std::printf("web_app_channel_test: ok\n");
  return g_failures == 0 ? 0 : 1;
}
