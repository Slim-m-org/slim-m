// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "crash_handler.h"

#include <windows.h>
#include <dbghelp.h>

#include <csignal>
#include <cstdint>
#include <cstdlib>
#include <cwchar>

#include "crash_record.h"

namespace {

constexpr wchar_t kFolderName[] = L"\\slim-m";
constexpr wchar_t kRecordName[] = L"\\last-crash.txt";
constexpr wchar_t kDumpName[] = L"\\last-crash.dmp";
constexpr char kDumpLine[] = "dump=last-crash.dmp\n";
// CRT failures end the process without an exception, so they raise these; previous_crash.dart names them.
constexpr DWORD kAbortCode = 0xE0000001;
constexpr DWORD kInvalidParameterCode = 0xE0000002;
constexpr DWORD kRecordTimeoutMs = 30000;

#ifdef FLUTTER_VERSION
constexpr char kVersion[] = FLUTTER_VERSION;
#else
constexpr char kVersion[] = "unknown";
#endif

wchar_t g_folder[MAX_PATH];
wchar_t g_record_path[MAX_PATH];
wchar_t g_dump_path[MAX_PATH];
LPTOP_LEVEL_EXCEPTION_FILTER g_previous_filter = nullptr;
volatile LONG g_handling = 0;

// Static so the handler allocates nothing, even on a thread whose stack overflowed.
slimm::CrashText g_text;
wchar_t g_module_path[MAX_PATH];
char g_module_name[MAX_PATH];

// A thread made at startup records the crash, as MiniDumpWriteDump's docs advise, with a full stack of its own.
HANDLE g_crash_happened = nullptr;
HANDLE g_crash_recorded = nullptr;
bool g_recorder_ready = false;
EXCEPTION_POINTERS* g_exception = nullptr;
DWORD g_faulting_thread = 0;

bool JoinPath(wchar_t* out, const wchar_t* folder, const wchar_t* name) {
  return wcscpy_s(out, MAX_PATH, folder) == 0 &&
         wcscat_s(out, MAX_PATH, name) == 0;
}

const char* ModuleContaining(const void* address, std::uint64_t& offset) {
  HMODULE module = nullptr;
  if (!::GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            static_cast<LPCWSTR>(address), &module)) {
    return nullptr;
  }
  const DWORD length = ::GetModuleFileNameW(module, g_module_path, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return nullptr;
  const wchar_t* name = g_module_path;
  for (const wchar_t* at = g_module_path; *at != L'\0'; ++at) {
    if (*at == L'\\' || *at == L'/') name = at + 1;
  }
  if (::WideCharToMultiByte(CP_UTF8, 0, name, -1, g_module_name,
                            sizeof(g_module_name), nullptr, nullptr) == 0) {
    return nullptr;
  }
  offset = reinterpret_cast<std::uintptr_t>(address) -
           reinterpret_cast<std::uintptr_t>(module);
  return g_module_name;
}

void DescribeCrash(const EXCEPTION_RECORD& record) {
  slimm::CrashFacts facts;
  facts.code = record.ExceptionCode;
  facts.offset = reinterpret_cast<std::uintptr_t>(record.ExceptionAddress);
  facts.module = ModuleContaining(record.ExceptionAddress, facts.offset);
  facts.thread = g_faulting_thread;
  SYSTEMTIME now = {};
  ::GetSystemTime(&now);
  facts.year = now.wYear;
  facts.month = now.wMonth;
  facts.day = now.wDay;
  facts.hour = now.wHour;
  facts.minute = now.wMinute;
  facts.second = now.wSecond;
  facts.version = kVersion;
  slimm::FormatCrashRecord(facts, g_text);
}

HANDLE CreateAlways(const wchar_t* path) {
  return ::CreateFileW(path, GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                       FILE_ATTRIBUTE_NORMAL, nullptr);
}

void WriteAll(HANDLE file, const char* data, std::size_t size) {
  DWORD written = 0;
  ::WriteFile(file, data, static_cast<DWORD>(size), &written, nullptr);
}

bool WriteDump() {
  const HANDLE file = CreateAlways(g_dump_path);
  if (file == INVALID_HANDLE_VALUE) return false;
  MINIDUMP_EXCEPTION_INFORMATION exception = {};
  exception.ThreadId = g_faulting_thread;
  exception.ExceptionPointers = g_exception;
  exception.ClientPointers = FALSE;
  const auto type =
      static_cast<MINIDUMP_TYPE>(MiniDumpNormal | MiniDumpWithThreadInfo);
  const bool written =
      ::MiniDumpWriteDump(::GetCurrentProcess(), ::GetCurrentProcessId(), file,
                          type, &exception, nullptr, nullptr) != FALSE;
  ::CloseHandle(file);
  return written;
}

// The record goes first: a dump that hangs or fails must not lose it.
void RecordCrash() {
  ::CreateDirectoryW(g_folder, nullptr);
  const HANDLE record = CreateAlways(g_record_path);
  if (record == INVALID_HANDLE_VALUE) return;
  DescribeCrash(*g_exception->ExceptionRecord);
  WriteAll(record, g_text.data(), g_text.size());
  if (WriteDump()) WriteAll(record, kDumpLine, sizeof(kDumpLine) - 1);
  ::CloseHandle(record);
}

DWORD WINAPI RecordWhenAsked(LPVOID) {
  ::WaitForSingleObject(g_crash_happened, INFINITE);
  RecordCrash();
  ::SetEvent(g_crash_recorded);
  return 0;
}

LONG WINAPI OnUnhandledException(EXCEPTION_POINTERS* exception) {
  if (::InterlockedExchange(&g_handling, 1) != 0) {
    return EXCEPTION_CONTINUE_SEARCH;
  }
  g_exception = exception;
  g_faulting_thread = ::GetCurrentThreadId();
  if (g_recorder_ready) {
    ::SetEvent(g_crash_happened);
    ::WaitForSingleObject(g_crash_recorded, kRecordTimeoutMs);
  } else {
    RecordCrash();
  }
  return g_previous_filter != nullptr ? g_previous_filter(exception)
                                      : EXCEPTION_CONTINUE_SEARCH;
}

void __cdecl OnAbort(int) {
  ::RaiseException(kAbortCode, EXCEPTION_NONCONTINUABLE, 0, nullptr);
}

void __cdecl OnInvalidParameter(const wchar_t*, const wchar_t*, const wchar_t*,
                                unsigned int, std::uintptr_t) {
  ::RaiseException(kInvalidParameterCode, EXCEPTION_NONCONTINUABLE, 0, nullptr);
}

}  // namespace

void InstallCrashHandler() {
  wchar_t local_app_data[MAX_PATH];
  const DWORD length =
      ::GetEnvironmentVariableW(L"LOCALAPPDATA", local_app_data, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return;
  if (!JoinPath(g_folder, local_app_data, kFolderName) ||
      !JoinPath(g_record_path, g_folder, kRecordName) ||
      !JoinPath(g_dump_path, g_folder, kDumpName)) {
    return;
  }
  g_crash_happened = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
  g_crash_recorded = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (g_crash_happened != nullptr && g_crash_recorded != nullptr) {
    const HANDLE worker =
        ::CreateThread(nullptr, 0, RecordWhenAsked, nullptr, 0, nullptr);
    if (worker != nullptr) {
      g_recorder_ready = true;
      ::CloseHandle(worker);
    }
  }
  g_previous_filter = ::SetUnhandledExceptionFilter(OnUnhandledException);
  _set_invalid_parameter_handler(OnInvalidParameter);
  std::signal(SIGABRT, OnAbort);
}
