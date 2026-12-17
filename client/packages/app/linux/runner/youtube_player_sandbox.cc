// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "youtube_player_sandbox.h"

namespace slimm_youtube {
namespace {

// The player asks for nothing but autoplay, which is a website policy and no prompt.
gboolean OnPermissionRequest(GtkWidget* view, void* request,
                             gpointer user_data) {
  const slimm_webkit::Api* api = slimm_webkit::Load();
  if (api->permission_request_deny != nullptr) {
    api->permission_request_deny(request);
  }
  return TRUE;
}

}  // namespace

void DenyPermissions(GtkWidget* view) {
  g_signal_connect(view, "permission-request", G_CALLBACK(OnPermissionRequest),
                   nullptr);
}

}  // namespace slimm_youtube
