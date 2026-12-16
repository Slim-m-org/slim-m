// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_YOUTUBE_PLAYER_SANDBOX_H_
#define RUNNER_YOUTUBE_PLAYER_SANDBOX_H_

#include <gtk/gtk.h>

#include "webkit_loader.h"

/// What the embedded player's WebKit may do: grant no permission. The shared
/// sandbox and download rules are slimm_webkit::ConfigureContext.
namespace slimm_youtube {

/// Denies every permission request [view], a WebKitWebView, raises.
void DenyPermissions(GtkWidget* view);

}  // namespace slimm_youtube

#endif  // RUNNER_YOUTUBE_PLAYER_SANDBOX_H_
