// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "screen_overlay_win_target.h"

#include <dwmapi.h>
#include <wchar.h>

namespace slimm_overlay {
namespace {

// As in application_windows.cc of the flutter_webrtc fork, whose canvas this has to match.
constexpr long kSmallestWindow = 16;

// The window as the capturer sees it: the visible frame, without the invisible resize border.
bool BoundsOf(HWND window, Box* box) {
  RECT r = {};
  if (FAILED(DwmGetWindowAttribute(window, DWMWA_EXTENDED_FRAME_BOUNDS, &r, sizeof(r))) &&
      !GetWindowRect(window, &r)) {
    return false;
  }
  *box = Box{r.left, r.top, r.right, r.bottom};
  return !box->empty();
}

// Cloaked: on another virtual desktop, or a suspended store app.
bool OnScreen(HWND window) {
  DWORD cloaked = 0;
  if (SUCCEEDED(DwmGetWindowAttribute(window, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) &&
      cloaked != 0) {
    return false;
  }
  return IsWindowVisible(window) && !IsIconic(window);
}

LONG_PTR ExStyle(HWND window) { return GetWindowLongPtrW(window, GWL_EXSTYLE); }

bool IsShellWindow(HWND window) {
  wchar_t name[64] = {};
  GetClassNameW(window, name, 64);
  for (const wchar_t* shell : {L"Progman", L"WorkerW", L"Shell_TrayWnd",
                               L"Shell_SecondaryTrayWnd", L"Button"}) {
    if (wcscmp(name, shell) == 0) return true;
  }
  return false;
}

// Whether an application share paints [window]: the fork's own rules, and those of the capturer's window list.
bool InApplicationShare(HWND window, const Box& box) {
  const RECT rect = {box.left, box.top, box.right, box.bottom};
  const LONG_PTR style = ExStyle(window);
  const bool listed =
      GetWindow(window, GW_OWNER) == nullptr || (style & WS_EX_APPWINDOW) != 0;
  return listed && (style & WS_EX_TRANSPARENT) == 0 &&
         GetWindowTextLengthW(window) > 0 && !IsShellWindow(window) &&
         box.right - box.left >= kSmallestWindow &&
         box.bottom - box.top >= kSmallestWindow &&
         MonitorFromRect(&rect, MONITOR_DEFAULTTONULL) != nullptr;
}

struct Search {
  Target target;
  DWORD target_process = 0;
  std::vector<DesktopWindow> windows;
};

// A see-through layer, like a game overlay, hides nothing; nor does a menu or dialog of the shared program.
bool CoversOthers(HWND window, DWORD process, const Search& search) {
  if ((ExStyle(window) & (WS_EX_TRANSPARENT | WS_EX_LAYERED)) != 0) return false;
  return process != search.target_process || GetWindow(window, GW_OWNER) == nullptr;
}

BOOL CALLBACK Collect(HWND window, LPARAM data) {
  Search& search = *reinterpret_cast<Search*>(data);
  Box box;
  if (!OnScreen(window) || !BoundsOf(window, &box)) return TRUE;
  DWORD process = 0;
  GetWindowThreadProcessId(window, &process);
  const bool shared = search.target.window != nullptr
                          ? window == search.target.window
                          : process == search.target.process && InApplicationShare(window, box);
  if (shared || CoversOthers(window, process, search)) {
    search.windows.push_back({box, shared});
  }
  return TRUE;
}

}  // namespace

Placement Locate(const Target& target, bool with_cover) {
  Placement placement;
  if (target.window != nullptr && !with_cover) {
    Box box;
    if (IsWindow(target.window) && OnScreen(target.window) && BoundsOf(target.window, &box)) {
      placement.area = box;
    }
    return placement;
  }
  Search search;
  search.target = target;
  search.target_process = target.process;
  if (target.window != nullptr) {
    GetWindowThreadProcessId(target.window, &search.target_process);
  }
  // EnumWindows runs from the front window to the back one.
  EnumWindows(Collect, reinterpret_cast<LPARAM>(&search));
  placement.area = SharedBounds(search.windows);
  if (target.window == nullptr) placement.area = WithShareBars(placement.area);
  if (with_cover) placement.covered = CoveredParts(search.windows);
  return placement;
}

}  // namespace slimm_overlay
