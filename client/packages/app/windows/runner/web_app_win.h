// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_WEB_APP_WIN_H_
#define RUNNER_WEB_APP_WIN_H_

#include <windows.h>

#include <functional>
#include <string>

/// The WebView2 side of a module's web app (decision 0149): a normal windowed
/// controller in a child window over the Flutter view, so the page has native
/// keyboard focus, mouse input, pointer lock and the GPU. Its own library
/// because WebView2.h is not clean under the runner's warnings-as-errors.
/// Everything runs on the UI thread.
namespace slimm_web_app {

// "loaded", "failed", "crashed" or "left".
using EventHandler = std::function<void(const std::string& event)>;

// What the page posted with chrome.webview.postMessage(text), from the opened page only.
using MessageHandler = std::function<void(const std::string& text)>;

// Where page messages go; set once, kept across views.
void SetMessageHandler(MessageHandler on_message);

// Hands the page [json] as the data of a window message event.
void Post(const std::string& json);

// Whether the Evergreen WebView2 runtime is installed.
bool RuntimeAvailable();

// Loads [url] in a view inside [window]; [view] is the Flutter view it sits above. [done] says whether the view exists, [on_event] reports the page.
void Open(HWND window, HWND view, const std::string& url,
          EventHandler on_event, std::function<void(bool)> done);

// Logical window pixels, as Dart's layout has them; [ratio] is the device pixel ratio.
void SetBounds(double x, double y, double width, double height, double ratio);
void SetVisible(bool on);
void Focus();

// Gives the keyboard back to Flutter, as a click into its text field must.
void Release();
// Closes the view and gives the keyboard back to the Flutter view.
void Close();

// The main window moved, resized or changed DPI.
void OnWindowMoved();
// The main window was activated or deactivated; a page that had the keyboard gets it back.
void OnWindowActivation(bool active);

}  // namespace slimm_web_app

#endif  // RUNNER_WEB_APP_WIN_H_
