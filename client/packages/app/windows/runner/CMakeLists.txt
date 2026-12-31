cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "app_identity.cpp"
  "audio_facts_channel.cpp"
  "clipboard_image_channel.cpp"
  "crash_handler.cpp"
  "global_hotkeys_channel.cpp"
  "launcher_handoff.cpp"
  "link_scheme.cpp"
  "main.cpp"
  "main_window.cpp"
  "now_playing_channel.cpp"
  "popout_window_proc.cpp"
  "screen_overlay_channel.cpp"
  "session_lock_channel.cpp"
  "single_instance.cpp"
  "taskbar_attention_channel.cpp"
  "utils.cpp"
  "web_app_channel.cpp"
  "windows_toasts_channel.cpp"
  "youtube_player_channel.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# The SMTC reader needs C++/WinRT, which throws. apply_standard_settings turns
# exceptions off and warnings into errors for the runner, so it is its own
# library with neither.
file(GLOB CPPWINRT_DIRS
  "$ENV{ProgramFiles\(x86\)}/Windows Kits/10/Include/*/cppwinrt")
list(SORT CPPWINRT_DIRS)
add_library(now_playing_smtc STATIC "now_playing_smtc.cpp")
target_compile_features(now_playing_smtc PUBLIC cxx_std_17)
target_compile_definitions(now_playing_smtc PRIVATE "NOMINMAX" "WIN32_LEAN_AND_MEAN")
target_include_directories(now_playing_smtc PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
if(CPPWINRT_DIRS)
  list(GET CPPWINRT_DIRS -1 CPPWINRT_LATEST)
  target_include_directories(now_playing_smtc PRIVATE "${CPPWINRT_LATEST}")
endif()
target_link_libraries(now_playing_smtc PUBLIC "windowsapp")

# Toast removal is C++/WinRT too, so it gets the same treatment as the SMTC reader.
add_library(toast_history_win STATIC "toast_history_win.cpp")
target_compile_features(toast_history_win PUBLIC cxx_std_17)
target_compile_definitions(toast_history_win PRIVATE "NOMINMAX" "WIN32_LEAN_AND_MEAN")
target_include_directories(toast_history_win PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
if(CPPWINRT_DIRS)
  target_include_directories(toast_history_win PRIVATE "${CPPWINRT_LATEST}")
endif()
target_link_libraries(toast_history_win PUBLIC "windowsapp")

# GDI+ headers are not clean under the runner's warnings-as-errors, so the
# overlay's drawing is its own library, like the SMTC reader above.
add_library(screen_overlay_win STATIC "screen_overlay_win.cpp" "screen_overlay_win_panel.cpp"
            "screen_overlay_win_capture.cpp" "screen_overlay_win_png.cpp"
            "screen_overlay_win_stamps.cpp" "screen_overlay_win_target.cpp"
            "screen_overlay_win_marks.cpp")
target_compile_features(screen_overlay_win PUBLIC cxx_std_17)
target_compile_definitions(screen_overlay_win PRIVATE "NOMINMAX" "UNICODE" "_UNICODE")
target_include_directories(screen_overlay_win PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(screen_overlay_win PUBLIC "gdiplus" "user32" "gdi32" "shlwapi" "dxgi" "dwmapi")

# The YouTube panel's WebView2 SDK, hash-pinned with only the static loader linked; see docs/dependencies.md.
set(WEBVIEW2_VERSION "1.0.4314.35")
set(WEBVIEW2_SHA256 "90778deb1b77e36292828b4b5833c9255c27533f40e0ddd55891ae718944edc4")
set(WEBVIEW2_DIR "${CMAKE_BINARY_DIR}/webview2-${WEBVIEW2_VERSION}")
if(NOT EXISTS "${WEBVIEW2_DIR}/build/native/include/WebView2.h")
  set(WEBVIEW2_ARCHIVE "${CMAKE_BINARY_DIR}/webview2-${WEBVIEW2_VERSION}.zip")
  file(DOWNLOAD
    "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/${WEBVIEW2_VERSION}"
    "${WEBVIEW2_ARCHIVE}"
    EXPECTED_HASH SHA256=${WEBVIEW2_SHA256}
    TLS_VERIFY ON)
  file(ARCHIVE_EXTRACT INPUT "${WEBVIEW2_ARCHIVE}" DESTINATION "${WEBVIEW2_DIR}")
endif()
if(CMAKE_SYSTEM_PROCESSOR MATCHES "ARM64|arm64|aarch64")
  set(WEBVIEW2_ARCH "arm64")
else()
  set(WEBVIEW2_ARCH "x64")
endif()
# The visual capture is C++/WinRT and throws, so it shares this library's exceptions-on build.
add_library(youtube_player_win STATIC "youtube_player_win.cpp" "youtube_player_capture.cpp")
target_compile_features(youtube_player_win PUBLIC cxx_std_17)
target_compile_definitions(youtube_player_win PRIVATE "NOMINMAX" "UNICODE" "_UNICODE")
target_include_directories(youtube_player_win PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_include_directories(youtube_player_win PRIVATE "${WEBVIEW2_DIR}/build/native/include")
if(CPPWINRT_DIRS)
  target_include_directories(youtube_player_win PRIVATE "${CPPWINRT_LATEST}")
endif()
target_link_libraries(youtube_player_win PUBLIC
  "${WEBVIEW2_DIR}/build/native/${WEBVIEW2_ARCH}/WebView2LoaderStatic.lib"
  "shlwapi" "shell32" "ole32" "advapi32" "version"
  "windowsapp" "d3d11" "dxgi" "CoreMessaging")

# A module's web app (decision 0149) is a windowed controller, so it needs none of the capture libraries; same SDK, own library for the same header reason.
add_library(web_app_win STATIC "web_app_win.cpp")
target_compile_features(web_app_win PUBLIC cxx_std_17)
target_compile_definitions(web_app_win PRIVATE "NOMINMAX" "UNICODE" "_UNICODE")
target_include_directories(web_app_win PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_include_directories(web_app_win PRIVATE "${WEBVIEW2_DIR}/build/native/include")
target_link_libraries(web_app_win PUBLIC
  "${WEBVIEW2_DIR}/build/native/${WEBVIEW2_ARCH}/WebView2LoaderStatic.lib"
  "shlwapi" "shell32" "ole32" "advapi32" "version" "user32")

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "dbghelp.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "windowscodecs.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "wtsapi32.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "ole32.lib" "gdi32.lib" "user32.lib" "propsys.lib" "shell32.lib")
target_link_libraries(${BINARY_NAME} PRIVATE now_playing_smtc)
target_link_libraries(${BINARY_NAME} PRIVATE toast_history_win)
target_link_libraries(${BINARY_NAME} PRIVATE screen_overlay_win)
target_link_libraries(${BINARY_NAME} PRIVATE youtube_player_win)
target_link_libraries(${BINARY_NAME} PRIVATE web_app_win)
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
