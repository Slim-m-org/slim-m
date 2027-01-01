#ifndef RUNNER_SCREEN_OVERLAY_WIN_MARKS_H_
#define RUNNER_SCREEN_OVERLAY_WIN_MARKS_H_

#include <vector>

#include "screen_overlay_win_png.h"
#include "screen_overlay_win.h"

namespace slimm_overlay {

// Paints the viewers' marks into a width by height surface, in device pixels; scale is the window's DPI over 96.
void DrawShapes(Gdiplus::Graphics& g, const std::vector<Shape>& shapes, int width,
                int height, double scale);

}  // namespace slimm_overlay

#endif  // RUNNER_SCREEN_OVERLAY_WIN_MARKS_H_
