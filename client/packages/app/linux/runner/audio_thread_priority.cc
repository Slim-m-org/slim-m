// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "audio_thread_priority.h"

#include <errno.h>
#include <gio/gio.h>
#include <sched.h>
#include <signal.h>
#include <sys/resource.h>
#include <unistd.h>

#include <atomic>
#include <cstdlib>

namespace {

// libwebrtc's device threads (names cut at 15 characters) and libpulse's loop.
const char* const kAudioThreads[] = {"webrtc_audio_mo", "threaded-ml"};

// Low among realtime threads: the sound server stays above us.
constexpr guint32 kPriority = 5;

/// CPU time a realtime thread may burn without sleeping. At the soft limit it is
/// put back to ordinary scheduling; the kernel kills the process at the hard one.
/// rtkit refuses a process whose limit is above 200 ms.
constexpr rlim_t kSoftMicros = 150000;
constexpr rlim_t kHardMicros = 200000;

constexpr int kMaxRaised = 16;
constexpr gulong kSweepEveryMicros = 3 * G_USEC_PER_SEC;
/// Sweeps in a row that may be refused: rtkit also refuses for a moment when busy.
constexpr int kMaxRefusals = 5;

std::atomic<pid_t> raised[kMaxRaised];
std::atomic<bool> gave_up{false};

bool is_realtime(pid_t tid) {
  const int policy = sched_getscheduler(tid);
  if (policy < 0) return false;
  const int plain = policy & ~SCHED_RESET_ON_FORK;
  return plain == SCHED_FIFO || plain == SCHED_RR;
}

void demote(pid_t tid) {
  const sched_param ordinary = {0};
  // rtkit sets reset-on-fork, which only a privileged caller may clear.
  sched_setscheduler(tid, SCHED_OTHER | SCHED_RESET_ON_FORK, &ordinary);
}

/// Async signal safe: only atomics and system calls. The limit counts for every
/// realtime thread of the process, and the kernel hands the signal to the one that
/// ran over it, so that one is put back too when a library raised it.
void demote_all(int) {
  const int saved_errno = errno;
  gave_up = true;
  for (auto& tid : raised) {
    if (tid > 0) demote(tid);
  }
  if (is_realtime(0)) demote(0);
  errno = saved_errno;
}

/// Repeated before each raise, as a library may have set its own limit since.
/// Children inherit it and cannot lift it, so it waits for a call.
bool limit_realtime_time() {
  rlimit limit;
  if (getrlimit(RLIMIT_RTTIME, &limit) != 0) return false;
  limit.rlim_max = MIN(limit.rlim_max, kHardMicros);
  limit.rlim_cur = MIN(limit.rlim_max, kSoftMicros);
  struct sigaction action = {};
  action.sa_handler = demote_all;
  action.sa_flags = SA_RESTART;
  return sigaction(SIGXCPU, &action, nullptr) == 0 &&
         setrlimit(RLIMIT_RTTIME, &limit) == 0;
}

bool ask(GBusType bus, const char* name, const char* path, const char* interface,
         pid_t tid, GError** error) {
  g_autoptr(GDBusConnection) connection = g_bus_get_sync(bus, nullptr, error);
  if (connection == nullptr) return false;
  // The default ends the app when the system bus goes away.
  if (bus == G_BUS_TYPE_SYSTEM) {
    g_dbus_connection_set_exit_on_close(connection, FALSE);
  }
  g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
      connection, name, path, interface, "MakeThreadRealtimeWithPID",
      g_variant_new("(ttu)", static_cast<guint64>(getpid()),
                    static_cast<guint64>(tid), kPriority),
      nullptr, G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, error);
  return reply != nullptr;
}

/// The portal reaches rtkit from inside Flatpak; the system bus is the way on a
/// desktop without the portal.
bool make_realtime(pid_t tid, GError** error) {
  if (ask(G_BUS_TYPE_SESSION, "org.freedesktop.portal.Desktop",
          "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Realtime",
          tid, nullptr)) {
    return true;
  }
  // Only the portal can tell a sandbox's thread ids from the host's.
  if (g_file_test("/.flatpak-info", G_FILE_TEST_EXISTS)) {
    g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_NOT_SUPPORTED,
                        "the realtime portal refused");
    return false;
  }
  return ask(G_BUS_TYPE_SYSTEM, "org.freedesktop.RealtimeKit1",
             "/org/freedesktop/RealtimeKit1", "org.freedesktop.RealtimeKit1",
             tid, error);
}

bool is_audio_thread(const char* id) {
  g_autofree gchar* path = g_build_filename("/proc/self/task", id, "comm", nullptr);
  g_autofree gchar* comm = nullptr;
  if (!g_file_get_contents(path, &comm, nullptr, nullptr)) return false;
  g_strchomp(comm);
  for (const char* name : kAudioThreads) {
    if (g_strcmp0(comm, name) == 0) return true;
  }
  return false;
}

/// Threads come and go with each call, so a slot of an ended one is reused. False
/// when all are taken: a thread nobody could put back must not be raised.
bool remember(pid_t tid) {
  for (auto& slot : raised) {
    if (slot == tid || slot <= 0 || !is_realtime(slot)) {
      slot = tid;
      return true;
    }
  }
  return false;
}

/// False once there is no point in looking again.
bool sweep(int* refusals) {
  g_autoptr(GDir) tasks = g_dir_open("/proc/self/task", 0, nullptr);
  if (tasks == nullptr) return false;
  while (const gchar* id = g_dir_read_name(tasks)) {
    const pid_t tid = static_cast<pid_t>(atoi(id));
    const int policy = sched_getscheduler(tid);
    if (policy < 0 || (policy & ~SCHED_RESET_ON_FORK) != SCHED_OTHER) continue;
    if (gave_up || !is_audio_thread(id)) continue;
    if (!limit_realtime_time()) return false;
    if (!remember(tid)) break;
    g_autoptr(GError) error = nullptr;
    if (make_realtime(tid, &error)) {
      *refusals = 0;
      // The limit may have been hit while the answer was on its way.
      if (gave_up) demote(tid);
      continue;
    }
    // A thread that ended meanwhile says nothing about the next call's.
    if (sched_getscheduler(tid) < 0) continue;
    if (++*refusals < kMaxRefusals) break;
    g_message("Audio threads stay at ordinary priority: %s", error->message);
    return false;
  }
  return !gave_up;
}

gpointer watch(gpointer) {
  int refusals = 0;
  while (sweep(&refusals)) g_usleep(kSweepEveryMicros);
  if (gave_up) g_message("Audio threads are back at ordinary priority");
  return nullptr;
}

}  // namespace

void audio_thread_priority_start() {
  static gsize started = 0;
  if (!g_once_init_enter(&started)) return;
  g_thread_unref(g_thread_new("audio-priority", watch, nullptr));
  g_once_init_leave(&started, 1);
}
