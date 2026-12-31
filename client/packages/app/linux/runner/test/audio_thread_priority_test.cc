// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Drives the watch against a fake realtime portal on a private bus; see test_linux_runner_audio_priority.py.
#include "../audio_thread_priority.cc"

#include <sys/prctl.h>
#include <sys/syscall.h>

#include <cstdio>
#include <cstring>
#include <string>
#include <thread>

namespace {

std::atomic<int> asks{0};
std::atomic<bool> refuse{false};
std::atomic<int> refused_lines{0};
std::atomic<int> realtime_lines{0};

const char kPortalXml[] =
    "<node><interface name='org.freedesktop.portal.Realtime'>"
    "<method name='MakeThreadRealtimeWithPID'><arg type='t' direction='in'/>"
    "<arg type='t' direction='in'/><arg type='u' direction='in'/></method>"
    "</interface></node>";

// An unprivileged test cannot grant realtime, so a grant is SCHED_BATCH: it shows whether it is given back.
void on_call(GDBusConnection*, const gchar*, const gchar*, const gchar*,
             const gchar*, GVariant* parameters, GDBusMethodInvocation* call,
             gpointer) {
  guint64 process = 0, thread = 0;
  guint32 priority = 0;
  g_variant_get(parameters, "(ttu)", &process, &thread, &priority);
  asks++;
  if (refuse) {
    g_dbus_method_invocation_return_dbus_error(
        call, "org.freedesktop.DBus.Error.Failed", "Device or resource busy");
    return;
  }
  const sched_param none = {0};
  sched_setscheduler(static_cast<pid_t>(thread), SCHED_BATCH, &none);
  g_dbus_method_invocation_return_value(call, nullptr);
}

void serve_portal(const char* address, std::atomic<bool>* ready) {
  GMainContext* context = g_main_context_new();
  g_main_context_push_thread_default(context);
  GDBusConnection* bus = g_dbus_connection_new_for_address_sync(
      address,
      static_cast<GDBusConnectionFlags>(
          G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT |
          G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION),
      nullptr, nullptr, nullptr);
  g_assert_nonnull(bus);
  GDBusNodeInfo* node = g_dbus_node_info_new_for_xml(kPortalXml, nullptr);
  static const GDBusInterfaceVTable vtable = {on_call, nullptr, nullptr, {}};
  g_dbus_connection_register_object(bus, "/org/freedesktop/portal/desktop",
                                    node->interfaces[0], &vtable, nullptr,
                                    nullptr, nullptr);
  g_autoptr(GVariant) owned = g_dbus_connection_call_sync(
      bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "RequestName",
      g_variant_new("(su)", "org.freedesktop.portal.Desktop", 0u), nullptr,
      G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, nullptr);
  g_assert_nonnull(owned);
  *ready = true;
  g_main_loop_run(g_main_loop_new(context, FALSE));
}

struct AudioThread {
  std::atomic<pid_t> tid{0};
  std::atomic<bool> stop{false};
  std::thread thread{[this] {
    prctl(PR_SET_NAME, "webrtc_audio_mo");
    tid = static_cast<pid_t>(syscall(SYS_gettid));
    while (!stop) g_usleep(2000);
  }};
  AudioThread() {
    while (tid == 0) g_usleep(1000);
  }
  ~AudioThread() {
    stop = true;
    thread.join();
  }
  int policy() const { return sched_getscheduler(tid) & ~SCHED_RESET_ON_FORK; }
};

void ticks(int count) { g_usleep(count * g_tick_micros); }

void count_line(const gchar*, GLogLevelFlags, const gchar* message, gpointer) {
  if (strstr(message, "stay at ordinary")) refused_lines++;
  if (strstr(message, "run at realtime")) realtime_lines++;
}

#define EXPECT(what)                                                   \
  if (!(what)) {                                                       \
    fprintf(stderr, "line %d: %s (asks %d, lines %d/%d)\n", __LINE__, \
            #what, asks.load(), refused_lines.load(),                  \
            realtime_lines.load());                                    \
    exit(1);                                                           \
  }

void idle_asks_for_nothing() {
  AudioThread audio;
  ticks(20);
  EXPECT(asks == 0);
}

void a_call_takes_priority_and_gives_it_back() {
  AudioThread audio;
  audio_thread_priority_call(true);
  ticks(20);
  EXPECT(asks == 1);
  EXPECT(audio.policy() == SCHED_BATCH);
  audio_thread_priority_call(false);
  ticks(10);
  EXPECT(audio.policy() == SCHED_OTHER);
  EXPECT(asks == 1);
}

void a_refusal_is_asked_again_in_the_same_call() {
  AudioThread audio;
  refuse = true;
  audio_thread_priority_call(true);
  ticks(10);
  refuse = false;
  ticks(40);
  EXPECT(audio.policy() == SCHED_BATCH);
  EXPECT(refused_lines == 1);
  EXPECT(realtime_lines == 1);
}

void refusals_are_bounded_and_the_next_call_asks_again() {
  AudioThread audio;
  refuse = true;
  audio_thread_priority_call(true);
  ticks(150);
  const int first_call = asks;
  EXPECT(first_call == 1 + kRetries);
  EXPECT(refused_lines == 1);
  audio_thread_priority_call(false);
  ticks(10);
  EXPECT(asks == first_call);
  refuse = false;
  audio_thread_priority_call(true);
  ticks(20);
  EXPECT(audio.policy() == SCHED_BATCH);
}

void a_new_thread_is_asked_after_the_tries_ran_out() {
  AudioThread audio;
  refuse = true;
  audio_thread_priority_call(true);
  ticks(150);
  refuse = false;
  AudioThread later;
  ticks(20);
  EXPECT(later.policy() == SCHED_BATCH);
  EXPECT(audio.policy() == SCHED_BATCH);
}

}  // namespace

int main(int argc, char** argv) {
  g_tick_micros = 20000;
  g_log_set_default_handler(count_line, nullptr);
  GTestDBus* bus = g_test_dbus_new(G_TEST_DBUS_NONE);
  g_test_dbus_up(bus);
  const char* address = g_test_dbus_get_bus_address(bus);
  // Never the real system bus: the fallback must not reach the developer's rtkit.
  g_setenv("DBUS_SYSTEM_BUS_ADDRESS", address, TRUE);
  std::atomic<bool> ready{false};
  std::thread(serve_portal, address, &ready).detach();
  while (!ready) g_usleep(1000);

  const std::string scenario = argc > 1 ? argv[1] : "";
  if (scenario == "idle") {
    idle_asks_for_nothing();
  } else if (scenario == "call") {
    a_call_takes_priority_and_gives_it_back();
  } else if (scenario == "refused-then-allowed") {
    a_refusal_is_asked_again_in_the_same_call();
  } else if (scenario == "refused") {
    refusals_are_bounded_and_the_next_call_asks_again();
  } else if (scenario == "new-thread") {
    a_new_thread_is_asked_after_the_tries_ran_out();
  } else {
    return 2;
  }
  fflush(stderr);
  // The watch thread and the fake are still running; leave without tearing the bus down under them.
  g_test_dbus_stop(bus);
  _exit(0);
}
