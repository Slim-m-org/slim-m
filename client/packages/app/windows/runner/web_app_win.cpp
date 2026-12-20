// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "web_app_win.h"

#include <shlobj.h>
#include <wrl.h>

#include <WebView2.h>

#include <cwchar>
#include <memory>
#include <utility>

#include "web_app_geometry.h"

namespace slimm_web_app {
namespace {

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

constexpr wchar_t kHostClass[] = L"SlimmWebAppHost";
// Posted to the host once the main window is active again, after Flutter has taken the keyboard for itself.
constexpr UINT kRestoreFocus = WM_APP + 0x57;
// A little over what Dart reads (an 8 MB picture in base64 and its JSON).
constexpr size_t kMaxPageMessage = 12 * 1024 * 1024;
constexpr const wchar_t* kExitPointerLock =
    L"document.exitPointerLock&&document.exitPointerLock()";

struct State {
  HWND window = nullptr;
  HWND view = nullptr;
  HWND host = nullptr;
  ComPtr<ICoreWebView2Environment> environment;
  ComPtr<ICoreWebView2Controller> controller;
  ComPtr<ICoreWebView2> webview;
  std::string url;
  EventHandler on_event;
  slimm::PixelRect rect;
  bool visible = true;
  bool loaded = false;
  bool focus_wanted = false;
  // Bumped on every Open and Close, so a late callback for an old view does nothing.
  int generation = 0;
};

State g;
MessageHandler g_on_message;

std::wstring Wide(const std::string& text) {
  if (text.empty()) return std::wstring();
  int size = MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                 static_cast<int>(text.size()), nullptr, 0);
  std::wstring out(size, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      out.data(), size);
  return out;
}

std::string Narrow(const wchar_t* text) {
  if (text == nullptr || *text == L'\0') return std::string();
  int size = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr,
                                 nullptr);
  std::string out(size > 0 ? size - 1 : 0, '\0');
  WideCharToMultiByte(CP_UTF8, 0, text, -1, out.data(), size, nullptr,
                      nullptr);
  return out;
}

// Apart from the YouTube player's folder, which opens its environment with other browser arguments that WebView2 refuses to share.
std::wstring UserDataFolder() {
  PWSTR local = nullptr;
  std::wstring folder;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr,
                                     &local))) {
    folder = std::wstring(local) + L"\\slim-m\\WebView2App";
  }
  CoTaskMemFree(local);
  return folder;
}

void Emit(int generation, const char* event) {
  if (generation == g.generation && g.on_event) g.on_event(event);
}

void MoveFocusIn() {
  if (g.controller) {
    g.controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
  }
}

bool Showing() {
  return g.visible && g.rect.width > 0 && g.rect.height > 0;
}

// The keyboard returns to Flutter whenever the page is hidden or closed, since a hidden window keeps nothing.
void ReturnFocusToFlutter() {
  g.focus_wanted = false;
  if (g.view != nullptr && IsWindow(g.view)) SetFocus(g.view);
}

LRESULT CALLBACK HostProc(HWND window, UINT message, WPARAM wparam,
                          LPARAM lparam) {
  switch (message) {
    case WM_ERASEBKGND:
      return 1;
    case WM_SETFOCUS:
    case kRestoreFocus:
      if (Showing()) MoveFocusIn();
      return 0;
    default:
      return DefWindowProcW(window, message, wparam, lparam);
  }
}

bool EnsureHostClass() {
  static const bool registered = [] {
    WNDCLASSW cls = {};
    cls.lpfnWndProc = HostProc;
    cls.hInstance = GetModuleHandleW(nullptr);
    cls.lpszClassName = kHostClass;
    cls.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    return RegisterClassW(&cls) != 0;
  }();
  return registered;
}

// Flutter's view must not paint over a sibling above it, and this window must not paint over the siblings it covers.
bool CreateHost() {
  if (!EnsureHostClass() || g.window == nullptr) return false;
  if (g.view != nullptr) {
    SetWindowLongPtrW(g.view, GWL_STYLE,
                      GetWindowLongPtrW(g.view, GWL_STYLE) | WS_CLIPSIBLINGS);
  }
  g.host = CreateWindowExW(
      0, kHostClass, L"", WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS, 0, 0, 0,
      0, g.window, nullptr, GetModuleHandleW(nullptr), nullptr);
  return g.host != nullptr;
}

// Dart's origin is the Flutter view's; the host is placed in the main window's client area.
void Apply() {
  if (g.host == nullptr) return;
  if (Showing()) {
    POINT origin = {0, 0};
    if (g.view != nullptr) MapWindowPoints(g.view, g.window, &origin, 1);
    SetWindowPos(g.host, HWND_TOP, origin.x + g.rect.x, origin.y + g.rect.y,
                 g.rect.width, g.rect.height, SWP_NOACTIVATE | SWP_SHOWWINDOW);
  } else {
    SetWindowPos(g.host, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                     SWP_HIDEWINDOW);
  }
  if (!g.controller) return;
  RECT bounds = {0, 0, static_cast<LONG>(g.rect.width),
                 static_cast<LONG>(g.rect.height)};
  g.controller->put_Bounds(bounds);
  g.controller->put_IsVisible(Showing() ? TRUE : FALSE);
  g.controller->NotifyParentWindowPositionChanged();
}

// A page may show only itself: no browser chrome, no saved data, no second window and no saved file.
void Configure(ICoreWebView2* webview) {
  ComPtr<ICoreWebView2Settings> settings;
  if (FAILED(webview->get_Settings(&settings))) return;
  settings->put_AreDevToolsEnabled(FALSE);
  settings->put_AreDefaultContextMenusEnabled(FALSE);
  settings->put_AreDefaultScriptDialogsEnabled(FALSE);
  settings->put_IsStatusBarEnabled(FALSE);
  settings->put_IsZoomControlEnabled(FALSE);
  // Only the opened page's text messages are heard, in WireMessages; nothing else crosses.
  settings->put_IsWebMessageEnabled(TRUE);
  settings->put_AreHostObjectsAllowed(FALSE);
  ComPtr<ICoreWebView2Settings3> settings3;
  if (SUCCEEDED(settings.As(&settings3))) {
    settings3->put_AreBrowserAcceleratorKeysEnabled(FALSE);
  }
  ComPtr<ICoreWebView2Settings4> settings4;
  if (SUCCEEDED(settings.As(&settings4))) {
    settings4->put_IsPasswordAutosaveEnabled(FALSE);
    settings4->put_IsGeneralAutofillEnabled(FALSE);
  }
  ComPtr<ICoreWebView2Settings5> settings5;
  if (SUCCEEDED(settings.As(&settings5))) settings5->put_IsPinchZoomEnabled(FALSE);
  ComPtr<ICoreWebView2Settings6> settings6;
  if (SUCCEEDED(settings.As(&settings6))) {
    settings6->put_IsSwipeNavigationEnabled(FALSE);
  }
}

// A page may post text to the app; the app decides what it means and checks it.
void WireMessages(ICoreWebView2* webview) {
  EventRegistrationToken token;
  webview->add_WebMessageReceived(
      Callback<ICoreWebView2WebMessageReceivedEventHandler>(
          [](ICoreWebView2*, ICoreWebView2WebMessageReceivedEventArgs* args) {
            LPWSTR source = nullptr;
            LPWSTR text = nullptr;
            const bool ours = SUCCEEDED(args->get_Source(&source)) &&
                              slimm::IsOpenedWebAppUrl(g.url, Narrow(source));
            if (ours && g_on_message && SUCCEEDED(args->TryGetWebMessageAsString(&text)) &&
                text != nullptr && wcslen(text) <= kMaxPageMessage) {
              g_on_message(Narrow(text));
            }
            CoTaskMemFree(source);
            CoTaskMemFree(text);
            return S_OK;
          })
          .Get(),
      &token);
}

void DenyDownloadsAndSchemes(ICoreWebView2* webview) {
  EventRegistrationToken token;
  ComPtr<ICoreWebView2_4> webview4;
  if (SUCCEEDED(webview->QueryInterface(IID_PPV_ARGS(&webview4)))) {
    webview4->add_DownloadStarting(
        Callback<ICoreWebView2DownloadStartingEventHandler>(
            [](ICoreWebView2*, ICoreWebView2DownloadStartingEventArgs* args) {
              args->put_Cancel(TRUE);
              args->put_Handled(TRUE);
              return S_OK;
            })
            .Get(),
        &token);
  }
  ComPtr<ICoreWebView2_18> webview18;
  if (SUCCEEDED(webview->QueryInterface(IID_PPV_ARGS(&webview18)))) {
    webview18->add_LaunchingExternalUriScheme(
        Callback<ICoreWebView2LaunchingExternalUriSchemeEventHandler>(
            [](ICoreWebView2*,
               ICoreWebView2LaunchingExternalUriSchemeEventArgs* args) {
              args->put_Cancel(TRUE);
              return S_OK;
            })
            .Get(),
        &token);
  }
}

// Pointer lock is not a WebView2 permission kind, so the page gets it without asking; every kind that is asked about is denied.
void WireNavigation(ICoreWebView2* webview, int generation) {
  EventRegistrationToken token;
  webview->add_NavigationStarting(
      Callback<ICoreWebView2NavigationStartingEventHandler>(
          [](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args) {
            LPWSTR uri = nullptr;
            if (FAILED(args->get_Uri(&uri)) ||
                !slimm::IsOpenedWebAppUrl(g.url, Narrow(uri))) {
              args->put_Cancel(TRUE);
            }
            CoTaskMemFree(uri);
            return S_OK;
          })
          .Get(),
      &token);
  webview->add_NewWindowRequested(
      Callback<ICoreWebView2NewWindowRequestedEventHandler>(
          [](ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs* args) {
            args->put_Handled(TRUE);
            return S_OK;
          })
          .Get(),
      &token);
  webview->add_PermissionRequested(
      Callback<ICoreWebView2PermissionRequestedEventHandler>(
          [](ICoreWebView2*, ICoreWebView2PermissionRequestedEventArgs* args) {
            args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
            return S_OK;
          })
          .Get(),
      &token);
  webview->add_NavigationCompleted(
      Callback<ICoreWebView2NavigationCompletedEventHandler>(
          [generation](ICoreWebView2* sender,
                       ICoreWebView2NavigationCompletedEventArgs* args) {
            BOOL success = FALSE;
            args->get_IsSuccess(&success);
            if (success) {
              LPWSTR source = nullptr;
              sender->get_Source(&source);
              const bool ours = slimm::IsOpenedWebAppUrl(g.url, Narrow(source));
              CoTaskMemFree(source);
              if (ours && !g.loaded) {
                g.loaded = true;
                Emit(generation, "loaded");
              }
              return S_OK;
            }
            // A navigation this view cancelled itself is not the page failing.
            COREWEBVIEW2_WEB_ERROR_STATUS status =
                COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
            args->get_WebErrorStatus(&status);
            if (status != COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED) {
              Emit(generation, "failed");
            }
            return S_OK;
          })
          .Get(),
      &token);
  // The page asked to be left, with window.close(); Dart decides, and closes the view with its route.
  webview->add_WindowCloseRequested(
      Callback<ICoreWebView2WindowCloseRequestedEventHandler>(
          [generation](ICoreWebView2*, IUnknown*) {
            Emit(generation, "left");
            return S_OK;
          })
          .Get(),
      &token);
  webview->add_ProcessFailed(
      Callback<ICoreWebView2ProcessFailedEventHandler>(
          [generation](ICoreWebView2*, ICoreWebView2ProcessFailedEventArgs* args) {
            COREWEBVIEW2_PROCESS_FAILED_KIND kind =
                COREWEBVIEW2_PROCESS_FAILED_KIND_UNKNOWN_PROCESS_EXITED;
            args->get_ProcessFailedKind(&kind);
            if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED ||
                kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED) {
              Emit(generation, "crashed");
            }
            return S_OK;
          })
          .Get(),
      &token);
  DenyDownloadsAndSchemes(webview);
}

// Alt+F4 closes the window as it would anywhere else, and Escape always releases pointer lock.
void WireKeyboard(ICoreWebView2Controller* controller) {
  EventRegistrationToken token;
  controller->add_AcceleratorKeyPressed(
      Callback<ICoreWebView2AcceleratorKeyPressedEventHandler>(
          [](ICoreWebView2Controller*,
             ICoreWebView2AcceleratorKeyPressedEventArgs* args) {
            COREWEBVIEW2_KEY_EVENT_KIND kind = COREWEBVIEW2_KEY_EVENT_KIND_KEY_UP;
            UINT key = 0;
            args->get_KeyEventKind(&kind);
            args->get_VirtualKey(&key);
            if (key == VK_F4 &&
                kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN) {
              args->put_Handled(TRUE);
              PostMessageW(g.window, WM_SYSCOMMAND, SC_CLOSE, 0);
            } else if (key == VK_ESCAPE &&
                       kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN &&
                       g.webview) {
              g.webview->ExecuteScript(kExitPointerLock, nullptr);
            }
            return S_OK;
          })
          .Get(),
      &token);
  controller->add_GotFocus(
      Callback<ICoreWebView2FocusChangedEventHandler>(
          [](ICoreWebView2Controller*, IUnknown*) {
            g.focus_wanted = true;
            return S_OK;
          })
          .Get(),
      &token);
  // Focus lost while another window is active is the user leaving, not asking for Flutter.
  controller->add_LostFocus(
      Callback<ICoreWebView2FocusChangedEventHandler>(
          [](ICoreWebView2Controller*, IUnknown*) {
            if (GetActiveWindow() == g.window) g.focus_wanted = false;
            return S_OK;
          })
          .Get(),
      &token);
  // Tab inside a game is the game's.
  controller->add_MoveFocusRequested(
      Callback<ICoreWebView2MoveFocusRequestedEventHandler>(
          [](ICoreWebView2Controller*, ICoreWebView2MoveFocusRequestedEventArgs* args) {
            args->put_Handled(TRUE);
            return S_OK;
          })
          .Get(),
      &token);
}

// Chromium ignores the page policy's webrtc directive, which would leave peer connections as a way past connect-src.
constexpr const wchar_t* kNoWebRtc =
    L"for (const n of ['RTCPeerConnection', 'webkitRTCPeerConnection',"
    L" 'RTCDataChannel', 'WebTransport'])"
    L" Object.defineProperty(globalThis, n, {value: undefined});";

// The page loads only once the script is in place, and not at all without it.
void OpenWithoutWebRtc(int generation) {
  g.webview->AddScriptToExecuteOnDocumentCreated(
      kNoWebRtc,
      Callback<ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler>(
          [generation](HRESULT result, LPCWSTR) {
            if (generation != g.generation || !g.webview) return S_OK;
            if (FAILED(result)) {
              Emit(generation, "failed");
            } else {
              g.webview->Navigate(Wide(g.url).c_str());
            }
            return S_OK;
          })
          .Get());
}

void OnController(int generation, ICoreWebView2Controller* controller,
                  const std::function<void(bool)>& done) {
  if (generation != g.generation || controller == nullptr) {
    if (controller != nullptr) controller->Close();
    done(false);
    return;
  }
  g.controller = controller;
  g.controller->get_CoreWebView2(&g.webview);
  ComPtr<ICoreWebView2Controller4> controller4;
  if (SUCCEEDED(g.controller.As(&controller4))) {
    controller4->put_AllowExternalDrop(FALSE);
  }
  Configure(g.webview.Get());
  WireNavigation(g.webview.Get(), generation);
  WireMessages(g.webview.Get());
  WireKeyboard(g.controller.Get());
  Apply();
  OpenWithoutWebRtc(generation);
  done(true);
}

// Private mode needs the options interface; an older runtime fails here so the page opens in the browser rather than keeping data.
void CreateController(int generation, std::function<void(bool)> done) {
  ComPtr<ICoreWebView2Environment10> environment10;
  ComPtr<ICoreWebView2ControllerOptions> options;
  if (FAILED(g.environment.As(&environment10)) ||
      FAILED(environment10->CreateCoreWebView2ControllerOptions(&options)) ||
      FAILED(options->put_IsInPrivateModeEnabled(TRUE))) {
    done(false);
    return;
  }
  HRESULT result = environment10->CreateCoreWebView2ControllerWithOptions(
      g.host, options.Get(),
      Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
          [generation, done](HRESULT created, ICoreWebView2Controller* controller) {
            OnController(generation, SUCCEEDED(created) ? controller : nullptr,
                         done);
            return S_OK;
          })
          .Get());
  if (FAILED(result)) done(false);
}

}  // namespace

bool RuntimeAvailable() {
  LPWSTR version = nullptr;
  HRESULT result = GetAvailableCoreWebView2BrowserVersionString(nullptr, &version);
  bool available = SUCCEEDED(result) && version != nullptr;
  CoTaskMemFree(version);
  return available;
}

void Open(HWND window, HWND view, const std::string& url,
          EventHandler on_event, std::function<void(bool)> done) {
  Close();
  if (!slimm::IsWebAppUrl(url) || window == nullptr) {
    done(false);
    return;
  }
  g.window = window;
  g.view = view;
  g.url = url;
  g.on_event = std::move(on_event);
  if (!CreateHost()) {
    done(false);
    return;
  }
  const int generation = g.generation;
  std::wstring folder = UserDataFolder();
  HRESULT result = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, folder.empty() ? nullptr : folder.c_str(), nullptr,
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [generation, done](HRESULT created, ICoreWebView2Environment* environment) {
            if (FAILED(created) || environment == nullptr ||
                generation != g.generation) {
              done(false);
              return S_OK;
            }
            g.environment = environment;
            CreateController(generation, done);
            return S_OK;
          })
          .Get());
  if (FAILED(result)) done(false);
}

void SetMessageHandler(MessageHandler on_message) {
  g_on_message = std::move(on_message);
}

void Post(const std::string& json) {
  if (!g.webview) return;
  const std::wstring script =
      L"window.dispatchEvent(new MessageEvent('message',{data:" + Wide(json) +
      L"}))";
  g.webview->ExecuteScript(script.c_str(), nullptr);
}

void SetBounds(double x, double y, double width, double height, double ratio) {
  g.rect = slimm::ScaleBounds(x, y, width, height, ratio);
  Apply();
}

void SetVisible(bool on) {
  g.visible = on;
  const bool had_focus = g.focus_wanted;
  Apply();
  if (!on && had_focus) ReturnFocusToFlutter();
}

void Focus() {
  g.focus_wanted = true;
  if (Showing()) MoveFocusIn();
}

// Only when the page holds the keyboard: a press elsewhere must not pull the window forward.
void Release() {
  if (g.focus_wanted) ReturnFocusToFlutter();
}

void Close() {
  g.generation++;
  const bool was_open = g.host != nullptr;
  g.webview.Reset();
  if (g.controller) {
    g.controller->Close();
    g.controller.Reset();
  }
  // A new view gets a new environment, so a crashed browser process or an updated runtime never leaves it dead.
  g.environment.Reset();
  if (g.host != nullptr) {
    DestroyWindow(g.host);
    g.host = nullptr;
  }
  g.loaded = false;
  g.visible = true;
  g.rect = slimm::PixelRect{};
  g.on_event = nullptr;
  g.url.clear();
  if (was_open) ReturnFocusToFlutter();
}

void OnWindowMoved() {
  if (g.controller) g.controller->NotifyParentWindowPositionChanged();
  Apply();
}

void OnWindowActivation(bool active) {
  if (active && g.focus_wanted && g.host != nullptr) {
    PostMessageW(g.host, kRestoreFocus, 0, 0);
  }
}

}  // namespace slimm_web_app
