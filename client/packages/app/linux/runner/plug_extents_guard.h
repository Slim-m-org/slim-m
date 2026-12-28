// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_PLUG_EXTENTS_GUARD_H_
#define RUNNER_PLUG_EXTENTS_GUARD_H_

#include <gtk/gtk.h>

/// Answers where a [view_type] (FlView) is on screen without asking over D-Bus.
///
/// The screen reader tree of a FlView hangs under a [plug_type] (FlViewAccessible),
/// an AtkPlug, which is meant for a socket in another process. Here both are in
/// this one, so a screen reader asking for the position of anything made the main
/// thread wait 25 s for an answer only it could give.
///
/// Call it once the first FlView exists, as that registers its plug's type. Drop
/// this once the pinned Flutter has flutter/flutter#196338 (3.52).
void plug_extents_guard_install(GType view_type, GType plug_type);

#endif  // RUNNER_PLUG_EXTENTS_GUARD_H_
