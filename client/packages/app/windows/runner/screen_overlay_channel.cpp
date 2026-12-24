#include "screen_overlay_channel.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <string>
#include <vector>

#include "screen_overlay_win.h"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

double NumberOf(const EncodableValue* value, double fallback) {
  if (value == nullptr) return fallback;
  if (const auto* d = std::get_if<double>(value)) return *d;
  if (const auto* i = std::get_if<int32_t>(value)) return static_cast<double>(*i);
  if (const auto* l = std::get_if<int64_t>(value)) return static_cast<double>(*l);
  return fallback;
}

const EncodableValue* Field(const EncodableMap& map, const char* key) {
  auto found = map.find(EncodableValue(key));
  return found == map.end() ? nullptr : &found->second;
}

std::vector<double> NumbersOf(const EncodableValue* value) {
  std::vector<double> out;
  if (value == nullptr) return out;
  const auto* list = std::get_if<EncodableList>(value);
  if (list == nullptr) return out;
  for (const auto& item : *list) out.push_back(NumberOf(&item, 0));
  return out;
}

std::wstring WideFromUtf8(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  int length = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                   static_cast<int>(utf8.size()), nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring wide(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      &wide[0], length);
  return wide;
}

std::string TextOf(const EncodableValue* value) {
  if (value == nullptr) return std::string();
  const auto* s = std::get_if<std::string>(value);
  return s == nullptr ? std::string() : *s;
}

slimm_overlay::Shape ShapeOf(const EncodableMap& map) {
  slimm_overlay::Shape shape;
  std::string kind;
  if (const auto* t = Field(map, "t")) {
    if (const auto* s = std::get_if<std::string>(t)) kind = *s;
  }
  shape.argb = static_cast<uint32_t>(
      static_cast<int64_t>(NumberOf(Field(map, "color"), 4294901760.0)));
  shape.alpha = NumberOf(Field(map, "alpha"), 1);
  shape.width = NumberOf(Field(map, "width"), 4);
  if (kind == "ellipse") {
    shape.kind = slimm_overlay::Shape::Kind::kEllipse;
    shape.points = NumbersOf(Field(map, "rect"));
  } else if (kind == "note") {
    shape.kind = slimm_overlay::Shape::Kind::kNote;
    shape.points = {NumberOf(Field(map, "x"), 0), NumberOf(Field(map, "y"), 0)};
    if (const auto* text = Field(map, "text")) {
      if (const auto* s = std::get_if<std::string>(text)) {
        shape.text = WideFromUtf8(*s);
      }
    }
  } else if (kind == "stamp") {
    shape.kind = slimm_overlay::Shape::Kind::kStamp;
    shape.points = {NumberOf(Field(map, "x"), 0), NumberOf(Field(map, "y"), 0)};
    shape.image = TextOf(Field(map, "image"));
    shape.size = NumberOf(Field(map, "size"), 0);
    shape.scale = NumberOf(Field(map, "scale"), 1);
  } else {
    shape.kind = slimm_overlay::Shape::Kind::kStroke;
    shape.points = NumbersOf(Field(map, "points"));
  }
  return shape;
}

std::vector<uint8_t> BytesOf(const EncodableValue* value) {
  if (value == nullptr) return {};
  const auto* bytes = std::get_if<std::vector<uint8_t>>(value);
  return bytes == nullptr ? std::vector<uint8_t>() : *bytes;
}

bool FlagOf(const EncodableValue* value) {
  if (value == nullptr) return false;
  const auto* b = std::get_if<bool>(value);
  return b != nullptr && *b;
}

uint32_t ArgbOf(const EncodableMap& map, const char* key, uint32_t fallback) {
  const EncodableValue* value = Field(map, key);
  if (value == nullptr) return fallback;
  return static_cast<uint32_t>(
      static_cast<int64_t>(NumberOf(value, static_cast<double>(fallback))));
}

slimm_overlay::Panel PanelOf(const EncodableMap& map) {
  using slimm_overlay::Panel;
  Panel panel;
  panel.present = true;
  panel.monitor = static_cast<int>(NumberOf(Field(map, "monitor"), 0));
  panel.more = static_cast<int>(NumberOf(Field(map, "more"), 0));
  std::string corner = TextOf(Field(map, "corner"));
  if (corner == "topRight") panel.corner = Panel::Corner::kTopRight;
  else if (corner == "bottomLeft") panel.corner = Panel::Corner::kBottomLeft;
  else if (corner == "bottomRight") panel.corner = Panel::Corner::kBottomRight;
  panel.surface = ArgbOf(map, "surface", panel.surface);
  panel.border = ArgbOf(map, "border", panel.border);
  panel.text = ArgbOf(map, "text", panel.text);
  panel.text_muted = ArgbOf(map, "textMuted", panel.text_muted);
  panel.accent = ArgbOf(map, "accent", panel.accent);
  panel.danger = ArgbOf(map, "danger", panel.danger);
  panel.inset = NumberOf(Field(map, "inset"), panel.inset);
  const EncodableValue* rows = Field(map, "rows");
  const auto* list = rows == nullptr ? nullptr : std::get_if<EncodableList>(rows);
  if (list != nullptr) {
    for (const auto& item : *list) {
      const auto* row = std::get_if<EncodableMap>(&item);
      if (row == nullptr) continue;
      panel.rows.push_back({TextOf(Field(*row, "id")),
                            WideFromUtf8(TextOf(Field(*row, "name"))),
                            FlagOf(Field(*row, "speaking")),
                            FlagOf(Field(*row, "muted")),
                            FlagOf(Field(*row, "deafened")),
                            BytesOf(Field(*row, "avatar"))});
    }
  }
  return panel;
}

EncodableValue SupportReply() {
  std::vector<slimm_overlay::Monitor> monitors;
  bool supported = slimm_overlay::Supported(&monitors);
  EncodableList list;
  for (const auto& m : monitors) {
    EncodableMap entry;
    entry[EncodableValue("x")] = EncodableValue(m.x);
    entry[EncodableValue("y")] = EncodableValue(m.y);
    entry[EncodableValue("width")] = EncodableValue(m.width);
    entry[EncodableValue("height")] = EncodableValue(m.height);
    entry[EncodableValue("primary")] = EncodableValue(m.primary);
    entry[EncodableValue("deviceIndex")] = EncodableValue(m.device_index);
    entry[EncodableValue("capturePosition")] = EncodableValue(m.capture_position);
    list.push_back(EncodableValue(entry));
  }
  EncodableMap reply;
  reply[EncodableValue("supported")] = EncodableValue(supported);
  reply[EncodableValue("monitors")] = EncodableValue(list);
  return EncodableValue(reply);
}

}  // namespace

void RegisterScreenOverlayChannel(flutter::BinaryMessenger* messenger) {
  static std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel;
  channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "slimm/screen_overlay",
      &flutter::StandardMethodCodec::GetInstance());
  slimm_overlay::SetDisplaysChangedHandler(
      [] { channel->InvokeMethod("displaysChanged", nullptr); });
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const std::string& method = call.method_name();
        const auto* args = call.arguments() == nullptr
                               ? nullptr
                               : std::get_if<EncodableMap>(call.arguments());
        if (method == "support") {
          result->Success(SupportReply());
        } else if (method == "show") {
          int monitor = 0;
          const EncodableValue* window = nullptr;
          const EncodableValue* application = nullptr;
          if (args != nullptr) {
            monitor = static_cast<int>(NumberOf(Field(*args, "monitor"), 0));
            window = Field(*args, "window");
            application = Field(*args, "application");
          }
          bool shown = false;
          if (window != nullptr) {
            shown = slimm_overlay::ShowOverWindow(static_cast<int64_t>(NumberOf(window, 0)));
          } else if (application != nullptr) {
            shown = slimm_overlay::ShowOverApplication(
                static_cast<int64_t>(NumberOf(application, 0)));
          } else {
            shown = slimm_overlay::Show(monitor);
          }
          result->Success(EncodableValue(shown));
        } else if (method == "draw") {
          std::vector<slimm_overlay::Shape> shapes;
          const EncodableValue* raw = args == nullptr ? nullptr : Field(*args, "shapes");
          if (raw != nullptr) {
            if (const auto* list = std::get_if<EncodableList>(raw)) {
              for (const auto& item : *list) {
                if (const auto* map = std::get_if<EncodableMap>(&item)) {
                  shapes.push_back(ShapeOf(*map));
                }
              }
            }
          }
          slimm_overlay::Draw(std::move(shapes));
          result->Success();
        } else if (method == "panel") {
          slimm_overlay::SetPanel(args == nullptr ? slimm_overlay::Panel()
                                                  : PanelOf(*args));
          result->Success();
        } else if (method == "putImage") {
          bool held = args != nullptr &&
                      slimm_overlay::PutStampImage(TextOf(Field(*args, "key")),
                                                   BytesOf(Field(*args, "png")));
          result->Success(EncodableValue(held));
        } else if (method == "dropImage") {
          if (args != nullptr) slimm_overlay::DropStampImage(TextOf(Field(*args, "key")));
          result->Success();
        } else if (method == "appMonitor") {
          result->Success(EncodableValue(slimm_overlay::AppMonitor()));
        } else if (method == "hide") {
          slimm_overlay::Hide();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}
