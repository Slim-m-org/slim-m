cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES C CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "audio_thread_priority.cc"
  "linux_call_audio_channel.cc"
  "clipboard_image_channel.cc"
  "draw_destroy_guard.cc"
  "drop_data_guard.cc"
  "linux_tray_probe_channel.cc"
  "linux_second_instance_channel.cc"
  "linux_window_mapped_channel.cc"
  "linux_window_present_channel.cc"
  "linux_window_suspended_channel.cc"
  "linux_idle_channel.cc"
  "ext-idle-notify-v1-protocol.c"
  "linux_screen_overlay_channel.cc"
  "display_watch.cc"
  "flutter_view_focus.cc"
  "gl_context_guard.cc"
  "key_order_channel.cc"
  "key_order_guard.cc"
  "plug_extents_guard.cc"
  "view_present_guard.cc"
  "screen_overlay.cc"
  "screen_overlay_panel.cc"
  "screen_overlay_png.cc"
  "screen_overlay_stamps.cc"
  "splash_chrome.cc"
  "splash_corners.cc"
  "webkit_loader.cc"
  "web_app_channel.cc"
  "youtube_player_channel.cc"
  "youtube_player_input.cc"
  "youtube_player_navigation.cc"
  "youtube_player_sandbox.cc"
  "youtube_player_texture.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK PkgConfig::PANGOCAIRO PkgConfig::WAYLAND_CLIENT PkgConfig::EPOXY)
# dlopen of the optional gtk-layer-shell (screen_overlay.cc) and WebKitGTK (webkit_loader.cc).
target_link_libraries(${BINARY_NAME} PRIVATE ${CMAKE_DL_LIBS})

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
