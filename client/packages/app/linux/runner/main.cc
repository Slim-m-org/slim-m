#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#include "my_application.h"

int main(int argc, char** argv) {
  // Set before any thread exists, since setenv is not safe against a concurrent getenv.
  setenv("SLIMM_SHARE_AUDIO_SOURCE", "slimm-share-mix.monitor", 1);
  setenv("SLIMM_WINDOW_SEE_THROUGH", "0", 1);
  g_autoptr(MyApplication) app = my_application_new();
  const int status = g_application_run(G_APPLICATION(app), argc, argv);
  // Flutter's raster thread still draws here, and the GL driver's exit handlers would free what it is using.
  fflush(nullptr);
  _exit(status);
}
