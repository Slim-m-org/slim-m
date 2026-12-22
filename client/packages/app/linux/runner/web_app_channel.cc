// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "web_app_channel.h"

#include <cstring>
#include <string>

#include "draw_destroy_guard.h"
#include "flutter_view_focus.h"
#include "web_app_policy.h"
#include "webkit_loader.h"

namespace {

const char* kChannelName = "top.npcserver.slimm/web_app";
const char* kPointerLockRequest = "WebKitPointerLockPermissionRequest";
// WebKitLoadEvent and WebKitHardwareAccelerationPolicy values from the 4.1 API.
constexpr int kLoadFinished = 3;
constexpr int kAccelerationAlways = 1;
const char* kMessageHandler = "slimm";
// A little over what Dart reads (an 8 MB picture in base64 and its JSON); anything longer is dropped here.
constexpr size_t kMaxPageMessage = 12 * 1024 * 1024;

struct WebApp {
  FlMethodChannel* channel = nullptr;
  GtkOverlay* overlay = nullptr;
  GtkWidget* view = nullptr;
  std::string opened;
  slimm_web_app::Placement placement;
  bool failed = false;
  bool reported_load = false;
};

// One web app view for the one window; the channel lives as long as it does.
WebApp g_app;

double Number(FlValue* map, const char* key) {
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr) return 0;
  switch (fl_value_get_type(value)) {
    case FL_VALUE_TYPE_FLOAT: return fl_value_get_float(value);
    case FL_VALUE_TYPE_INT: return static_cast<double>(fl_value_get_int(value));
    default: return 0;
  }
}

const char* String(FlValue* map, const char* key) {
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  return fl_value_get_string(value);
}

bool Bool(FlValue* map, const char* key) {
  FlValue* value = fl_value_lookup_string(map, key);
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL &&
         fl_value_get_bool(value);
}

GtkWidget* FlutterView() {
  return gtk_bin_get_child(GTK_BIN(g_app.overlay));
}

// The Dart half hears {"event": name}, the same shape the Windows runner sends.
void Send(const char* name) {
  if (g_app.channel == nullptr) return;
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "event", fl_value_new_string(name));
  fl_method_channel_invoke_method(g_app.channel, "event", args, nullptr,
                                  nullptr, nullptr);
}

gboolean OnChildPosition(GtkOverlay* overlay, GtkWidget* widget,
                         GdkRectangle* allocation, gpointer user_data) {
  if (widget != g_app.view) return FALSE;
  allocation->x = g_app.placement.x;
  allocation->y = g_app.placement.y;
  allocation->width = g_app.placement.width;
  allocation->height = g_app.placement.height;
  return TRUE;
}

slimm_youtube::PolicyFacts FactsOf(const slimm_webkit::Api* api, void* decision,
                                   int type) {
  slimm_youtube::PolicyFacts facts;
  facts.decision_type = type;
  if (type == slimm_youtube::kResponse) {
    facts.main_frame_main_resource =
        api->response_policy_decision_is_main_frame_main_resource(decision);
    facts.uri = api->uri_request_get_uri(
        api->response_policy_decision_get_request(decision));
  } else if (type == slimm_youtube::kNavigationAction ||
             type == slimm_youtube::kNewWindowAction) {
    void* action = api->policy_decision_get_navigation_action(decision);
    facts.navigation_type = api->navigation_action_get_navigation_type(action);
    facts.uri =
        api->uri_request_get_uri(api->navigation_action_get_request(action));
  }
  return facts;
}

bool MainResponseFailed(const slimm_webkit::Api* api, void* decision) {
  if (api->response_policy_decision_get_response == nullptr ||
      api->uri_response_get_status_code == nullptr) {
    return false;
  }
  return slimm_web_app::IsHttpError(api->uri_response_get_status_code(
      api->response_policy_decision_get_response(decision)));
}

gboolean OnDecidePolicy(GtkWidget* view, void* decision, int type,
                        gpointer user_data) {
  const slimm_webkit::Api* api = slimm_webkit::Load();
  const slimm_youtube::PolicyFacts facts = FactsOf(api, decision, type);
  if (type == slimm_youtube::kResponse && facts.main_frame_main_resource &&
      slimm_web_app::IsOpenedPage(g_app.opened.c_str(), facts.uri) &&
      MainResponseFailed(api, decision)) {
    g_app.failed = true;
    api->policy_decision_ignore(decision);
    Send("failed");
    return TRUE;
  }
  switch (slimm_web_app::Decide(g_app.opened.c_str(), facts)) {
    case slimm_web_app::Verdict::kWebKitDefault:
      return FALSE;
    case slimm_web_app::Verdict::kLoad:
      api->policy_decision_use(decision);
      return TRUE;
    case slimm_web_app::Verdict::kIgnore:
      api->policy_decision_ignore(decision);
      return TRUE;
  }
  return FALSE;
}

// Pointer lock is the one permission a game needs; everything else is refused.
gboolean OnPermissionRequest(GtkWidget* view, void* request,
                             gpointer user_data) {
  const slimm_webkit::Api* api = slimm_webkit::Load();
  const bool lock =
      std::strcmp(G_OBJECT_TYPE_NAME(request), kPointerLockRequest) == 0;
  if (lock && api->permission_request_allow != nullptr) {
    api->permission_request_allow(request);
  } else if (api->permission_request_deny != nullptr) {
    api->permission_request_deny(request);
  }
  return TRUE;
}

gboolean OnContextMenu(GtkWidget* view, void* menu, void* event, void* hit_test,
                       gpointer user_data) {
  return TRUE;
}

void OnLoadChanged(GtkWidget* view, int load_event, gpointer user_data) {
  if (load_event != kLoadFinished || g_app.failed || g_app.reported_load) {
    return;
  }
  g_app.reported_load = true;
  Send("loaded");
}

gboolean OnLoadFailed(GtkWidget* view, int load_event, const char* failing_uri,
                      void* error, gpointer user_data) {
  if (!slimm_web_app::IsOpenedPage(g_app.opened.c_str(), failing_uri)) {
    return FALSE;
  }
  g_app.failed = true;
  Send("failed");
  return FALSE;
}

// What the page posts with window.webkit.messageHandlers.slimm.postMessage(text); Dart checks and answers it.
void OnScriptMessage(void* manager, void* result, gpointer user_data) {
  const slimm_webkit::Api* api = slimm_webkit::Load();
  if (g_app.channel == nullptr || api->javascript_result_get_js_value == nullptr ||
      api->jsc_value_to_string == nullptr) {
    return;
  }
  void* value = api->javascript_result_get_js_value(result);
  if (value == nullptr) return;
  g_autofree char* text = api->jsc_value_to_string(value);
  if (text == nullptr || std::strlen(text) > kMaxPageMessage) return;
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "event", fl_value_new_string("message"));
  fl_value_set_string_take(args, "data", fl_value_new_string(text));
  fl_method_channel_invoke_method(g_app.channel, "event", args, nullptr,
                                  nullptr, nullptr);
}

// Hands the page Dart's JSON reply as a window message event.
void Post(const char* json) {
  const slimm_webkit::Api* api = slimm_webkit::Load();
  if (g_app.view == nullptr || json == nullptr ||
      api->web_view_evaluate_javascript == nullptr) {
    return;
  }
  g_autofree char* script = g_strdup_printf(
      "window.dispatchEvent(new MessageEvent('message',{data:%s}))", json);
  api->web_view_evaluate_javascript(g_app.view, script, -1, nullptr, nullptr,
                                    nullptr, nullptr, nullptr);
}

// The page asked to be left, with window.close(); Dart decides, and closes the view with its route.
void OnClose(GtkWidget* view, gpointer user_data) { Send("left"); }

void OnWebProcessTerminated(GtkWidget* view, int reason, gpointer user_data) {
  Send("crashed");
}

// Sets a property only when this WebKit has it, so an older one still opens.
void SetIfPresent(GObject* settings, const char* name, GType type,
                  const GValue* value) {
  GParamSpec* spec =
      g_object_class_find_property(G_OBJECT_GET_CLASS(settings), name);
  if (spec == nullptr || G_PARAM_SPEC_VALUE_TYPE(spec) != type) return;
  g_object_set_property(settings, name, value);
}

void SetBool(GObject* settings, const char* name, bool on) {
  GValue value = G_VALUE_INIT;
  g_value_init(&value, G_TYPE_BOOLEAN);
  g_value_set_boolean(&value, on);
  SetIfPresent(settings, name, G_TYPE_BOOLEAN, &value);
  g_value_unset(&value);
}

void ConfigureSettings(const slimm_webkit::Api* api, GtkWidget* view) {
  GObject* settings = G_OBJECT(api->web_view_get_settings(view));
  SetBool(settings, "enable-webgl", true);
  SetBool(settings, "enable-developer-extras", false);
  SetBool(settings, "enable-media-stream", false);
  SetBool(settings, "enable-webrtc", false);
  SetBool(settings, "javascript-can-open-windows-automatically", false);
  SetBool(settings, "allow-file-access-from-file-urls", false);
  SetBool(settings, "allow-universal-access-from-file-urls", false);
  // GPU 2D canvases next to WebGL crash NVIDIA 620's EGL (divide by zero); WebGL stays on the GPU.
  SetBool(settings, "enable-2d-canvas-acceleration", false);
  GParamSpec* policy = g_object_class_find_property(
      G_OBJECT_GET_CLASS(settings), "hardware-acceleration-policy");
  if (policy == nullptr) return;
  if (G_IS_PARAM_SPEC_ENUM(policy)) {
    g_object_set(settings, "hardware-acceleration-policy", kAccelerationAlways,
                 nullptr);
  }
}

// GTK destroys the view with the main window; one whose destroy was put off goes after the next has opened.
void OnViewDestroyed(GtkWidget* view, gpointer user_data) {
  if (view == g_app.view) g_app.view = nullptr;
}

void Close() {
  if (g_app.view == nullptr) return;
  flutter_view_focus_take_back(FlutterView(), g_app.view);
  draw_destroy_guard_destroy(g_app.view);
  g_app.view = nullptr;
  g_app.opened.clear();
}

bool Open(const char* url) {
  const slimm_webkit::Api* api = slimm_webkit::Load();
  if (api == nullptr || api->web_view_load_uri == nullptr ||
      !slimm_web_app::IsOpenableUrl(url)) {
    return false;
  }
  slimm_webkit::ConfigureContext(api);
  Close();
  g_app.opened = url;
  g_app.failed = false;
  g_app.reported_load = false;
  g_app.placement = slimm_web_app::Placement();
  // Optional: a WebKit without the manager still opens the page, which then cannot offer pictures.
  g_autoptr(GObject) manager =
      api->user_content_manager_new == nullptr
          ? nullptr
          : G_OBJECT(api->user_content_manager_new());
  if (manager != nullptr && api->register_script_message_handler != nullptr &&
      api->register_script_message_handler(manager, kMessageHandler)) {
    g_signal_connect(manager, "script-message-received::slimm",
                     G_CALLBACK(OnScriptMessage), nullptr);
  }
  GtkWidget* view = GTK_WIDGET(
      g_object_new(api->web_view_get_type(), "is-ephemeral", TRUE,
                   "user-content-manager", manager, nullptr));
  ConfigureSettings(api, view);
  g_signal_connect(view, "decide-policy", G_CALLBACK(OnDecidePolicy), nullptr);
  g_signal_connect(view, "permission-request", G_CALLBACK(OnPermissionRequest),
                   nullptr);
  g_signal_connect(view, "context-menu", G_CALLBACK(OnContextMenu), nullptr);
  g_signal_connect(view, "load-changed", G_CALLBACK(OnLoadChanged), nullptr);
  g_signal_connect(view, "load-failed", G_CALLBACK(OnLoadFailed), nullptr);
  g_signal_connect(view, "close", G_CALLBACK(OnClose), nullptr);
  g_signal_connect(view, "web-process-terminated",
                   G_CALLBACK(OnWebProcessTerminated), nullptr);
  g_signal_connect(view, "destroy", G_CALLBACK(OnViewDestroyed), nullptr);
  gtk_widget_set_can_focus(view, TRUE);
  g_app.view = view;
  // Not shown until Dart has sized it, so the page never starts in a 1x1 corner.
  gtk_overlay_add_overlay(g_app.overlay, view);
  api->web_view_load_uri(view, url);
  return true;
}

void Bounds(FlValue* args) {
  g_app.placement = slimm_web_app::PlacementFor(
      Number(args, "x"), Number(args, "y"), Number(args, "width"),
      Number(args, "height"));
  if (g_app.view != nullptr) gtk_widget_queue_resize(g_app.view);
}

void Visible(bool on) {
  if (g_app.view == nullptr) return;
  if (on) {
    gtk_widget_show(g_app.view);
  } else {
    flutter_view_focus_take_back(FlutterView(), g_app.view);
    gtk_widget_hide(g_app.view);
  }
}

void Focus() {
  if (g_app.view != nullptr && gtk_widget_get_visible(g_app.view)) {
    gtk_widget_grab_focus(g_app.view);
  }
}

void Release() {
  if (g_app.view != nullptr) {
    flutter_view_focus_take_back(FlutterView(), g_app.view);
  }
}

void HandleMethodCall(FlMethodChannel* channel, FlMethodCall* call,
                      gpointer user_data) {
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  const bool is_map =
      args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP;
  g_autoptr(FlValue) result = nullptr;
  if (g_strcmp0(method, "probe") == 0) {
    const slimm_webkit::Api* api = slimm_webkit::Load();
    result = fl_value_new_bool(api != nullptr &&
                               api->web_view_load_uri != nullptr);
  } else if (g_strcmp0(method, "open") == 0) {
    result = fl_value_new_bool(is_map && Open(String(args, "url")));
  } else if (g_strcmp0(method, "bounds") == 0 && is_map) {
    Bounds(args);
  } else if (g_strcmp0(method, "visible") == 0 && is_map) {
    Visible(Bool(args, "on"));
  } else if (g_strcmp0(method, "post") == 0 && is_map) {
    Post(String(args, "data"));
  } else if (g_strcmp0(method, "focus") == 0) {
    Focus();
  } else if (g_strcmp0(method, "release") == 0) {
    Release();
  } else if (g_strcmp0(method, "close") == 0) {
    Close();
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, result, nullptr);
}

}  // namespace

void web_app_channel_register(FlBinaryMessenger* messenger,
                              GtkOverlay* overlay) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_app.overlay = overlay;
  g_signal_connect(overlay, "get-child-position", G_CALLBACK(OnChildPosition),
                   nullptr);
  g_app.channel =
      fl_method_channel_new(messenger, kChannelName, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(g_app.channel, HandleMethodCall,
                                            nullptr, nullptr);
}
