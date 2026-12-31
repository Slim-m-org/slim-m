// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "audio_facts_channel.h"

#include <windows.h>

#include <audioclient.h>
#include <devicetopology.h>
#include <mmdeviceapi.h>
#include <propsys.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>
#include <system_error>
#include <thread>
#include <utility>

#include "audio_facts_rules.h"
#include "utils.h"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using Result = flutter::MethodResult<EncodableValue>;

// Spelled out so no translation unit has to define INITGUID.
constexpr GUID kDeviceProperties = {
    0xa45c254e, 0xdf1c, 0x4efd, {0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0}};
constexpr PROPERTYKEY kFriendlyName = {kDeviceProperties, 14};
constexpr PROPERTYKEY kEnumeratorName = {kDeviceProperties, 24};
constexpr PROPERTYKEY kFormFactor = {
    {0x1da5d803, 0xd492, 0x4edd, {0x8c, 0x23, 0xe0, 0xc0, 0xff, 0xee, 0x7f, 0x0e}},
    0};

/// Releases a COM interface when it leaves scope.
template <typename T>
class Com {
 public:
  Com() = default;
  Com(const Com&) = delete;
  Com& operator=(const Com&) = delete;
  ~Com() {
    if (ptr_ != nullptr) ptr_->Release();
  }
  T* operator->() const { return ptr_; }
  T* get() const { return ptr_; }
  T** put() { return &ptr_; }
  void** put_void() { return reinterpret_cast<void**>(&ptr_); }

 private:
  T* ptr_ = nullptr;
};

/// Takes a string COM allocated, frees it, and answers it as UTF-8.
std::string TakeString(LPWSTR wide) {
  if (wide == nullptr) return std::string();
  std::string text = Utf8FromUtf16(wide);
  ::CoTaskMemFree(wide);
  return text;
}

std::string EndpointId(IMMDevice* device) {
  LPWSTR wide = nullptr;
  if (FAILED(device->GetId(&wide))) return std::string();
  return TakeString(wide);
}

std::string DefaultId(IMMDeviceEnumerator* enumerator, EDataFlow flow,
                      ERole role) {
  Com<IMMDevice> device;
  if (FAILED(enumerator->GetDefaultAudioEndpoint(flow, role, device.put()))) {
    return std::string();
  }
  return EndpointId(device.get());
}

std::string StringProperty(IPropertyStore* store, const PROPERTYKEY& key) {
  PROPVARIANT value;
  PropVariantInit(&value);
  std::string text;
  if (SUCCEEDED(store->GetValue(key, &value)) && value.vt == VT_LPWSTR &&
      value.pwszVal != nullptr) {
    text = Utf8FromUtf16(value.pwszVal);
  }
  PropVariantClear(&value);
  return text;
}

/// The id of the device behind the endpoint, such as the Bluetooth function it sits on.
std::string ParentDeviceId(IMMDevice* device) {
  Com<IDeviceTopology> topology;
  if (FAILED(device->Activate(__uuidof(IDeviceTopology), CLSCTX_ALL, nullptr,
                              topology.put_void()))) {
    return std::string();
  }
  Com<IConnector> connector;
  if (FAILED(topology->GetConnector(0, connector.put()))) return std::string();
  LPWSTR wide = nullptr;
  if (FAILED(connector->GetDeviceIdConnectedTo(&wide))) return std::string();
  return TakeString(wide);
}

void AddProperties(IMMDevice* device, EncodableMap* map) {
  Com<IPropertyStore> store;
  std::string endpoint_bus;
  if (SUCCEEDED(device->OpenPropertyStore(STGM_READ, store.put()))) {
    (*map)[EncodableValue("name")] =
        EncodableValue(StringProperty(store.get(), kFriendlyName));
    endpoint_bus = StringProperty(store.get(), kEnumeratorName);
    PROPVARIANT form;
    PropVariantInit(&form);
    if (SUCCEEDED(store->GetValue(kFormFactor, &form)) && form.vt == VT_UI4) {
      (*map)[EncodableValue("formFactor")] =
          EncodableValue(static_cast<int>(form.ulVal));
    }
    PropVariantClear(&form);
  }
  const std::string bus =
      slimm_audio::Enumerator(endpoint_bus, ParentDeviceId(device));
  if (!bus.empty()) (*map)[EncodableValue("enumerator")] = EncodableValue(bus);
}

/// The shared mode mix format; asking for it opens no stream.
void AddFormat(IMMDevice* device, EncodableMap* map) {
  Com<IAudioClient> client;
  if (FAILED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                              client.put_void()))) {
    return;
  }
  WAVEFORMATEX* format = nullptr;
  if (FAILED(client->GetMixFormat(&format)) || format == nullptr) return;
  (*map)[EncodableValue("rate")] =
      EncodableValue(static_cast<int>(format->nSamplesPerSec));
  (*map)[EncodableValue("channels")] =
      EncodableValue(static_cast<int>(format->nChannels));
  ::CoTaskMemFree(format);
}

EncodableList Endpoints(IMMDeviceEnumerator* enumerator, EDataFlow flow,
                        ERole role) {
  EncodableList list;
  Com<IMMDeviceCollection> devices;
  UINT count = 0;
  if (FAILED(enumerator->EnumAudioEndpoints(flow, DEVICE_STATE_ACTIVE,
                                            devices.put())) ||
      FAILED(devices->GetCount(&count))) {
    return list;
  }
  const std::string default_id = DefaultId(enumerator, flow, role);
  for (UINT i = 0; i < count; ++i) {
    Com<IMMDevice> device;
    if (FAILED(devices->Item(i, device.put()))) continue;
    // The same string the call library gives the picker.
    const std::string id = EndpointId(device.get());
    if (id.empty()) continue;
    EncodableMap map;
    map[EncodableValue("id")] = EncodableValue(id);
    map[EncodableValue("default")] = EncodableValue(id == default_id);
    AddProperties(device.get(), &map);
    AddFormat(device.get(), &map);
    list.push_back(EncodableValue(std::move(map)));
  }
  return list;
}

/// Capture follows the communications default and playback the console default, as the call does.
EncodableMap ReadEndpoints() {
  EncodableMap reply;
  Com<IMMDeviceEnumerator> enumerator;
  if (FAILED(::CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                enumerator.put_void()))) {
    return reply;
  }
  reply[EncodableValue("inputs")] =
      EncodableValue(Endpoints(enumerator.get(), eCapture, eCommunications));
  reply[EncodableValue("outputs")] =
      EncodableValue(Endpoints(enumerator.get(), eRender, eConsole));
  return reply;
}

/// What the worker hands back to the platform thread, which alone may answer.
struct Completion {
  std::unique_ptr<Result> result;
  EncodableMap reply;
};

constexpr UINT kFactsReadMessage = WM_APP + 42;
constexpr wchar_t kSinkClass[] = L"SlimmAudioFactsSink";

LRESULT CALLBACK SinkProc(HWND window, UINT message, WPARAM wparam,
                          LPARAM lparam) {
  if (message == kFactsReadMessage) {
    std::unique_ptr<Completion> done(reinterpret_cast<Completion*>(lparam));
    done->result->Success(EncodableValue(std::move(done->reply)));
    return 0;
  }
  return ::DefWindowProcW(window, message, wparam, lparam);
}

HWND CreateSinkWindow() {
  WNDCLASSW cls = {};
  cls.lpfnWndProc = SinkProc;
  cls.hInstance = ::GetModuleHandleW(nullptr);
  cls.lpszClassName = kSinkClass;
  ::RegisterClassW(&cls);
  return ::CreateWindowExW(0, kSinkClass, L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
                           nullptr, cls.hInstance, nullptr);
}

/// Some audio drivers answer slowly, so the endpoints are asked off the UI thread.
void ReadOffThread(HWND sink, std::unique_ptr<Result> result) {
  if (sink == nullptr) {
    result->Success();
    return;
  }
  auto* completion = new Completion{std::move(result), {}};
  try {
    std::thread([completion, sink] {
      const bool com =
          SUCCEEDED(::CoInitializeEx(nullptr, COINIT_MULTITHREADED));
      if (com) completion->reply = ReadEndpoints();
      if (com) ::CoUninitialize();
      if (!::PostMessageW(sink, kFactsReadMessage, 0,
                          reinterpret_cast<LPARAM>(completion))) {
        delete completion;
      }
    }).detach();
  } catch (const std::system_error&) {
    completion->result->Success();
    delete completion;
  }
}

}  // namespace

void RegisterAudioFactsChannel(flutter::BinaryMessenger* messenger) {
  static std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel;
  static const HWND sink = CreateSinkWindow();
  channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "slimm/audio_facts",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<EncodableValue>& call,
         std::unique_ptr<Result> result) {
        if (call.method_name() != "read") {
          result->NotImplemented();
          return;
        }
        ReadOffThread(sink, std::move(result));
      });
}
