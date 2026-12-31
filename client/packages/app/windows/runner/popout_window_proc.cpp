// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "popout_window_proc.h"

#include "popout_full_screen.h"

namespace {

// The pop-out's smallest content in logical pixels, as _minSize in popout_windowing_win32.dart.
constexpr double kMinWidth = 240;
constexpr double kMinHeight = 160;

// The engine's view window class; window_manager looks it up by the same name.
constexpr wchar_t kViewWindowClass[] = L"FLUTTERVIEW";

/// Sizes the Flutter view to the client area, as the engine's own window
/// does; empty when there is no view to size, so the engine handles it.
std::optional<LRESULT> FitContentToClient(HWND window) {
  const HWND content =
      ::FindWindowExW(window, nullptr, kViewWindowClass, nullptr);
  if (content == nullptr) return std::nullopt;
  RECT client;
  ::GetClientRect(window, &client);
  ::MoveWindow(content, client.left, client.top, client.right - client.left,
               client.bottom - client.top, TRUE);
  return 0;
}

LRESULT FollowDpiChange(HWND window, LPARAM lparam) {
  const auto* suggested = reinterpret_cast<const RECT*>(lparam);
  ::SetWindowPos(window, nullptr, suggested->left, suggested->top,
                 suggested->right - suggested->left,
                 suggested->bottom - suggested->top,
                 SWP_NOZORDER | SWP_NOACTIVATE);
  return 0;
}

uint32_t StyleOf(HWND window) {
  return static_cast<uint32_t>(::GetWindowLongPtrW(window, GWL_STYLE));
}

slimm::MonitorArea AreaOf(const RECT& rect) {
  return {rect.left, rect.top, rect.right, rect.bottom};
}

/// The whole of the screen nearest to `rect`, taskbar included.
std::optional<slimm::MonitorArea> MonitorAt(const RECT& rect) {
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!::GetMonitorInfoW(::MonitorFromRect(&rect, MONITOR_DEFAULTTONEAREST),
                         &info)) {
    return std::nullopt;
  }
  return AreaOf(info.rcMonitor);
}

void HoldFullScreen(HWND window, LPARAM lparam) {
  auto* change = reinterpret_cast<WINDOWPOS*>(lparam);
  RECT now;
  ::GetWindowRect(window, &now);
  slimm::WindowStep step{change->x,
                         change->y,
                         change->cx,
                         change->cy,
                         (change->flags & SWP_NOMOVE) == 0,
                         (change->flags & SWP_NOSIZE) == 0};
  RECT target;
  target.left = step.moves ? step.x : now.left;
  target.top = step.moves ? step.y : now.top;
  target.right = target.left + (step.sizes ? step.width : now.right - now.left);
  target.bottom = target.top + (step.sizes ? step.height : now.bottom - now.top);
  const auto monitor = MonitorAt(target);
  if (!monitor ||
      !slimm::HoldPopOutToMonitor(StyleOf(window), *monitor, &step)) {
    return;
  }
  change->x = static_cast<int>(step.x);
  change->y = static_cast<int>(step.y);
  change->cx = static_cast<int>(step.width);
  change->cy = static_cast<int>(step.height);
  change->flags &= ~static_cast<UINT>(SWP_NOMOVE | SWP_NOSIZE);
}

/// Has a full screen window placed again, since its screen may be gone or have
/// another size; HoldFullScreen gives it the one it is on now.
void FollowScreens(HWND window) {
  if (!slimm::PopOutFillsScreen(StyleOf(window))) return;
  RECT now;
  ::GetWindowRect(window, &now);
  ::SetWindowPos(window, nullptr, now.left, now.top, now.right - now.left,
                 now.bottom - now.top, SWP_NOZORDER | SWP_NOACTIVATE);
}

LRESULT KeepMinimumSize(HWND window, LPARAM lparam) {
  RECT frame;
  RECT client;
  ::GetWindowRect(window, &frame);
  ::GetClientRect(window, &client);
  const double scale =
      static_cast<double>(::GetDpiForWindow(window)) / USER_DEFAULT_SCREEN_DPI;
  auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
  info->ptMinTrackSize.x = static_cast<LONG>(kMinWidth * scale) +
                           (frame.right - frame.left) -
                           (client.right - client.left);
  info->ptMinTrackSize.y = static_cast<LONG>(kMinHeight * scale) +
                           (frame.bottom - frame.top) -
                           (client.bottom - client.top);
  return 0;
}

/// Makes the whole window client area, so the OS draws no title bar or border
/// while WS_THICKFRAME keeps snapping, the shadow and SC_SIZE. A maximized
/// window overhangs the screen by its frame, so that overhang is kept out.
LRESULT DropFrame(HWND window, WPARAM wparam, LPARAM lparam) {
  if (wparam == FALSE) {
    return ::DefWindowProcW(window, WM_NCCALCSIZE, wparam, lparam);
  }
  auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
  const auto monitor = MonitorAt(params->rgrc[0]);
  if (::IsZoomed(window) &&
      (!monitor ||
       slimm::OverhangsMonitor(AreaOf(params->rgrc[0]), *monitor))) {
    const UINT dpi = ::GetDpiForWindow(window);
    const int frame = ::GetSystemMetricsForDpi(SM_CXFRAME, dpi) +
                      ::GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
    params->rgrc[0].left += frame;
    params->rgrc[0].top += frame;
    params->rgrc[0].right -= frame;
    params->rgrc[0].bottom -= frame;
  }
  return 0;
}

}  // namespace

std::optional<LRESULT> HandlePopOutMessage(HWND window, UINT message,
                                           WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_WINDOWPOSCHANGING:
      HoldFullScreen(window, lparam);
      return std::nullopt;
    case WM_DISPLAYCHANGE:
      FollowScreens(window);
      return std::nullopt;
    case WM_STYLECHANGING:
      if (static_cast<int>(wparam) == GWL_STYLE) {
        auto* styles = reinterpret_cast<STYLESTRUCT*>(lparam);
        styles->styleNew = slimm::PopOutStyle(styles->styleNew);
      }
      return std::nullopt;
    case WM_SIZE:
      return FitContentToClient(window);
    case WM_DPICHANGED:
      return FollowDpiChange(window, lparam);
    case WM_GETMINMAXINFO:
      return KeepMinimumSize(window, lparam);
    case WM_NCCALCSIZE:
      return DropFrame(window, wparam, lparam);
    case WM_NCHITTEST:
    case WM_NCACTIVATE:
    case WM_SIZING:
    case WM_MOVING:
    case WM_EXITSIZEMOVE:
    case WM_SHOWWINDOW:
      return ::DefWindowProcW(window, message, wparam, lparam);
    default:
      return std::nullopt;
  }
}
