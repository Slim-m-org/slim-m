// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "web_app_channel.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>
#include <utility>
#include <variant>

#include "web_app_win.h"

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

std::unique_ptr<flutter::MethodChannel<EncodableValue>> g_channel;
HWND g_window = nullptr;
HWND g_view = nullptr;

double Number(const EncodableMap& map, const char* key) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return 0;
  if (const double* d = std::get_if<double>(&it->second)) return *d;
  if (const int32_t* i = std::get_if<int32_t>(&it->second)) return *i;
  if (const int64_t* l = std::get_if<int64_t>(&it->second)) {
    return static_cast<double>(*l);
  }
  return 0;
}

std::string Text(const EncodableMap& map, const char* key) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return std::string();
  const std::string* text = std::get_if<std::string>(&it->second);
  return text == nullptr ? std::string() : *text;
}

bool Flag(const EncodableMap& map, const char* key) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return false;
  const bool* on = std::get_if<bool>(&it->second);
  return on != nullptr && *on;
}

void SendEvent(const std::string& event) {
  if (!g_channel) return;
  EncodableMap payload;
  payload[EncodableValue("event")] = EncodableValue(event);
  g_channel->InvokeMethod("event",
                          std::make_unique<EncodableValue>(std::move(payload)));
}

void ForwardPageMessage(const std::string& text) {
  if (!g_channel) return;
  EncodableMap payload;
  payload[EncodableValue("event")] = EncodableValue(std::string("message"));
  payload[EncodableValue("data")] = EncodableValue(text);
  g_channel->InvokeMethod("event",
                          std::make_unique<EncodableValue>(std::move(payload)));
}

void Open(const EncodableMap& args,
          std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  std::shared_ptr<flutter::MethodResult<EncodableValue>> pending(
      std::move(result));
  slimm_web_app::Open(g_window, g_view, Text(args, "url"), SendEvent,
                      [pending](bool opened) {
                        pending->Success(EncodableValue(opened));
                      });
}

void Handle(const flutter::MethodCall<EncodableValue>& call,
            std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const std::string& method = call.method_name();
  const EncodableMap* args = std::get_if<EncodableMap>(call.arguments());
  if (method == "probe") {
    result->Success(EncodableValue(slimm_web_app::RuntimeAvailable()));
  } else if (method == "open" && args != nullptr) {
    Open(*args, std::move(result));
  } else if (method == "bounds" && args != nullptr) {
    slimm_web_app::SetBounds(Number(*args, "x"), Number(*args, "y"),
                             Number(*args, "width"), Number(*args, "height"),
                             Number(*args, "pixelRatio"));
    result->Success();
  } else if (method == "visible" && args != nullptr) {
    slimm_web_app::SetVisible(Flag(*args, "on"));
    result->Success();
  } else if (method == "post" && args != nullptr) {
    slimm_web_app::Post(Text(*args, "data"));
    result->Success();
  } else if (method == "focus") {
    slimm_web_app::Focus();
    result->Success();
  } else if (method == "release") {
    slimm_web_app::Release();
    result->Success();
  } else if (method == "close") {
    slimm_web_app::Close();
    result->Success();
  } else {
    result->NotImplemented();
  }
}

}  // namespace

void RegisterWebAppChannel(flutter::BinaryMessenger* messenger, HWND window,
                           HWND view) {
  g_window = window;
  g_view = view;
  g_channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "top.npcserver.slimm/web_app",
      &flutter::StandardMethodCodec::GetInstance());
  g_channel->SetMethodCallHandler(Handle);
  slimm_web_app::SetMessageHandler(ForwardPageMessage);
}

void HandleWebAppWindowMessage(UINT message, WPARAM wparam) {
  switch (message) {
    case WM_MOVE:
    case WM_SIZE:
    case WM_DPICHANGED:
      slimm_web_app::OnWindowMoved();
      break;
    case WM_ACTIVATE:
      slimm_web_app::OnWindowActivation(LOWORD(wparam) != WA_INACTIVE);
      break;
    default:
      break;
  }
}

void ShutdownWebApp() {
  slimm_web_app::Close();
  slimm_web_app::SetMessageHandler(nullptr);
  g_channel.reset();
}
